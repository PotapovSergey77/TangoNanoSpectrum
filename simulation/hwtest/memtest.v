`timescale 1ns/1ps
// memtest.v - for the board itself: both ports of sdram_tn20k.v in the
// patterns that matter, errors counted and sent to the USB serial port
// at 115200.  simulation/hwtest/memtest.sh builds, loads and listens.
//
// Each line: phase, then for A (the machine's port) and B (General
// Sound's) what it did - W, R, M for both mixed or - - and how many of 65536 were wrong.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
module memtest #(parameter N = 16) (
	input         CLK_27,
	output        UART_TX,
	output        O_sdram_clk, O_sdram_cke, O_sdram_cs_n, O_sdram_cas_n, O_sdram_ras_n, O_sdram_wen_n,
	output [3:0]  O_sdram_dqm,
	output [10:0] O_sdram_addr,
	output [1:0]  O_sdram_ba,
	inout  [31:0] IO_sdram_dq
);
	wire clk28, clk56, locked, clk_ref, tick;
	pll_machine pll (.clk27(CLK_27), .clk57(clk56), .clk57_sd(O_sdram_clk), .clk28(clk28), .locked(locked));
	reg [15:0] up = 0; wire ok = &up;
	always @(posedge clk28) if (!locked) up <= 0; else if (!ok) up <= up + 1'b1;
	clocks ck (.CLK(clk28), .nRESET(ok), .MREQ(1'b0), .SPEED(2'd0), .RATE128(1'b0), .CLK_REF(clk_ref), .CLKEN_SLOT_ALL(tick),
		.CLKEN_PSG(), .CLKEN_CPU(), .CLKEN_MEM(), .CLKEN_DIO(), .CLKEN_VID(), .VID_MEM_SYNC(), .CLKEN_SLOT(), .HOLD());

	reg a_oe = 0, a_we = 0; reg [24:0] a_ad = 0; reg [7:0] a_di = 0; wire [7:0] a_do; wire ready;
	reg b_req = 0, b_we = 0; reg [18:0] b_ad = 0; reg [31:0] b_di = 0; wire [31:0] b_do; wire b_done;
	assign O_sdram_cke = 1'b1;
	sdram_tn20k sdr (.sd_data(IO_sdram_dq), .sd_addr(O_sdram_addr), .sd_dqm(O_sdram_dqm), .sd_cs(O_sdram_cs_n), .sd_ba(O_sdram_ba),
		.sd_we(O_sdram_wen_n), .sd_ras(O_sdram_ras_n), .sd_cas(O_sdram_cas_n), .clk(clk56), .clkref(clk_ref), .init(~ok),
		.din(a_di), .dout(a_do), .ready(ready), .addr(a_ad), .oe(a_oe), .we(a_we), .refresh_sync(1'b0)
`ifndef ONE_PORT
		, .b_req(b_req), .b_we(b_we), .b_addr(b_ad), .b_din(b_di), .b_dout(b_do), .b_done(b_done)
`endif
		);
`ifdef ONE_PORT
	assign b_done = b_req; assign b_do = 0;
`endif

	function [21:0] fa(input [N-1:0] n); fa = {n, 6'd0} ^ {n[9:0], n[N-1:10], 6'd0} ^ {10'd0, n[11:0]} ^ {16'd0, n[N-1:N-6]}; endfunction
	function [7:0] da(input [N-1:0] n, input [7:0] g); da = n[7:0] ^ {n[8 +: 4], n[N-1 -: 4]} ^ g; endfunction
	function [31:0] db(input [N-1:0] n, input [7:0] g); db = {~n[7:0], n[7:0] ^ 8'h5a, n[N-1 -: 8], n[7:0]} ^ {4{g}}; endfunction

	// 0 idle, 1 write, 2 read, 3 reads with writes in between, the way the
	// screen and a CPU loading something from the card share the port: what
	// is read is checked, what is written goes to bank 2 or changes nothing
	reg [3:0] ph = 0; reg [1:0] ma = 1, mb = 0;
	always @(posedge clk28) case (ph)
		4'd0: {ma, mb} <= {2'd1, 2'd0};  4'd1: {ma, mb} <= {2'd2, 2'd0};
		4'd2: {ma, mb} <= {2'd0, 2'd1};  4'd3: {ma, mb} <= {2'd0, 2'd2};
		4'd4: {ma, mb} <= {2'd2, 2'd2};  4'd5: {ma, mb} <= {2'd2, 2'd1};
		4'd6: {ma, mb} <= {2'd2, 2'd2};  4'd7: {ma, mb} <= {2'd1, 2'd2};
		4'd8: {ma, mb} <= {2'd2, 2'd2};  4'd9: {ma, mb} <= {2'd1, 2'd1};
		4'd10: {ma, mb} <= {2'd3, 2'd0}; 4'd11: {ma, mb} <= {2'd3, 2'd2};
		4'd12: {ma, mb} <= {2'd3, 2'd1};
		default: {ma, mb} <= {2'd2, 2'd2};
	endcase

	// What the first port read wrong: every bit that ever was, and the
	// round'th error in full, with the word the second port had on the bus.
	reg bact = 0;
	reg [7:0] bad = 0, e_got = 0, e_want = 0; reg [N-1:0] e_n = 0; reg [31:0] e_bp = 0, b_cyc = 0, b_c0 = 0; reg e_bw = 0, b_cycw = 0, b_cw0 = 0;
	always @(posedge clk28) if (tick) begin b_c0 <= b_di; b_cw0 <= bact && b_we; b_cyc <= b_c0; b_cycw <= b_cw0; end

	reg run = 0; reg [7:0] ga = 8'h11, gb = 8'h22;
	reg [N:0] an = 0, bn = 0; reg [16:0] ea = 0, eb = 0; reg [15:0] lf = 16'h1;
	reg [1:0] cnt = 0; reg pend = 0; reg [7:0] want = 0;
	wire a_end = (ma == 0) || (an[N] && !a_oe && !a_we && !pend);
	wire b_end = (mb == 0) || (bn[N] && !bact);
	reg [3:0] rest = 0; reg send = 0; wire busy;
	reg [7:0] round = 0;
	always @(posedge clk28) begin
		lf <= {lf[14:0], lf[15] ^ lf[13] ^ lf[12] ^ lf[10]};
		cnt <= tick ? 2'd0 : cnt + 1'b1;
		send <= 0;
		// Port A, as the arbiter does it: all new on the slot's tick, the
		// byte back two clocks into the next slot.
		if (tick) begin
			pend <= a_oe; want <= da(an[N-1:0] - 1'b1, ga);
			a_oe <= 0; a_we <= 0;
			if (run && ma != 0 && !an[N] && (round[0] || lf[0])) begin
				a_ad <= {3'd0, fa(an[N-1:0])}; a_di <= da(an[N-1:0], ga);
				a_oe <= (ma == 2) || (ma == 3 && !lf[6]); a_we <= (ma == 1) || (ma == 3 && lf[6]); an <= an + 1'b1;
				if (ma == 3 && lf[6] && lf[9]) begin
					a_ad[22:21] <= 2'b10; a_di <= ~da(an[N-1:0], ga);
				end
			end
		end
		if (cnt == 2'd1 && pend) begin pend <= 0; if (a_do != want) begin ea <= ea + 1'b1; bad <= bad | (a_do ^ want);
			if (ea[7:0] == round) begin e_n <= an[N-1:0]; e_got <= a_do; e_want <= want; e_bp <= b_cyc; e_bw <= b_cycw; end end end
		// Port B, as the card does it
		if (bact && b_req == b_done) begin
			bact <= 0; if (!b_we && b_do != b_di) eb <= eb + 1'b1;
		end else if (!bact && run && mb != 0 && !bn[N] && (round[0] || lf[3])) begin
			b_ad <= {bn[N-1:0], 3'd0} ^ {3'd0, bn[N-1:0]}; b_di <= db(bn[N-1:0], gb); b_we <= (mb == 1);
			b_req <= ~b_req; bact <= 1; bn <= bn + 1'b1;
		end
		if (!run) begin
			if (ready && !busy && !send) begin
				rest <= rest + 1'b1;
				if (&rest) begin run <= 1; an <= 0; bn <= 0; ea <= 0; eb <= 0; bad <= 0; if (ma == 1) ga <= ga + 8'h35; if (mb == 1) gb <= gb + 8'h4b; end
			end
		end else if (a_end && b_end) begin run <= 0; send <= 1; rest <= 0; end
		if (send) begin if (ph == 4'd13) begin ph <= 0; round <= round + 1'b1; end else ph <= ph + 1'b1; end
	end

	// "r p A W xxxxx B R xxxxx\r\n"
	function [7:0] hx(input [3:0] x); hx = x < 10 ? 8'h30 + x : 8'h37 + x; endfunction
	function [7:0] md(input [1:0] m); md = m == 0 ? "-" : m == 1 ? "W" : m == 2 ? "R" : "M"; endfunction
	localparam L = 60; reg [8*L-1:0] line; reg [5:0] left = 0; reg [9:0] sh = 10'h3ff; reg [3:0] bits = 0; reg [7:0] div = 0;
	assign busy = (left != 0) || (bits != 0); assign UART_TX = sh[0];
	always @(posedge clk28) begin
		if (send) begin
			line <= {hx(round[7:4]), hx(round[3:0]), " ", hx(ph), " A ", md(ma), " ", hx({3'd0, ea[16]}), hx(ea[15:12]), hx(ea[11:8]), hx(ea[7:4]), hx(ea[3:0]),
			         " B ", md(mb), " ", hx(eb[15:12]), hx(eb[11:8]), hx(eb[7:4]), hx(eb[3:0]),
			         " ", hx(bad[7:4]), hx(bad[3:0]), " n", hx(e_n[N-1 -: 4]), hx(e_n[N-5 -: 4]), hx(e_n[7:4]), hx(e_n[3:0]),
			         " got ", hx(e_got[7:4]), hx(e_got[3:0]), " not ", hx(e_want[7:4]), hx(e_want[3:0]), e_bw ? " W " : " - ",
			         hx(e_bp[31:28]), hx(e_bp[27:24]), hx(e_bp[23:20]), hx(e_bp[19:16]), hx(e_bp[15:12]), hx(e_bp[11:8]), hx(e_bp[7:4]), hx(e_bp[3:0]), 8'h0a};
			left <= L;
		end else if (bits == 0) begin
			if (left != 0) begin sh <= {1'b1, line[8*L-1 -: 8], 1'b0}; line <= line << 8; left <= left - 1'b1; bits <= 10; div <= 0; end
		end else if (div == 8'd246) begin div <= 0; sh <= {1'b1, sh[9:1]}; bits <= bits - 1'b1; end
		else div <= div + 1'b1;
	end
endmodule

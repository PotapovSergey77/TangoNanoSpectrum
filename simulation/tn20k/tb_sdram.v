// sdram_tn20k.v's two ports at once, at random, against the memory model.
// The first port keeps the arbiter's habits: everything changes at the
// start of a cycle and stands for all of it.  run_sdram.sh
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
`timescale 1ns/1fs
module tb_sdram;
	localparam real P = 1000.0 / 57.0;
	reg clk = 0, sck = 0, clk28 = 0;
	initial begin #100; forever begin clk = 1; #(P/2) clk = 0; #(P/2); end end
	// The FPGA's own clock reaches its registers later than the pin: LATE
	// is how much, the same as the chip's clock coming that much earlier.
	real late = 0;
	initial begin #1 if ($value$plusargs("LATE=%f", late)) ; #(99 + P * 14 / 16 - late); forever begin sck = 1; #(P/2) sck = 0; #(P/2); end end
	initial begin #100; forever begin clk28 = 1; #P clk28 = 0; #P; end end

	// clocks.v's phase reference
	reg [1:0] cnt = 0; reg ref_ = 0;
	always @(negedge clk28) cnt <= cnt + 1;
	always @(posedge clk28) ref_ <= cnt[1];

	wire [31:0] dq; wire [10:0] a; wire [3:0] dqm; wire [1:0] ba; wire cs, we_n, ras, cas, ready;
	// A bus nobody drives keeps its last value for a while, on a board as
	// here. It is what lets data be taken a little late - until the next
	// data comes.
	reg [31:0] keep = 0;
	always @(dq) if (^dq !== 1'bx) keep = dq;
	assign (weak0, weak1) dq = keep;
	reg init = 1; reg [7:0] din = 0; wire [7:0] dout; reg [24:0] addr = 0; reg oe = 0, we = 0;
	reg b_req = 0, b_we = 0; reg [18:0] b_addr = 0; reg [31:0] b_din = 0; wire [31:0] b_dout; wire b_done;
	sdram_tn20k dut (.sd_data(dq), .sd_addr(a), .sd_dqm(dqm), .sd_ba(ba), .sd_cs(cs), .sd_we(we_n), .sd_ras(ras), .sd_cas(cas),
		.init(init), .clk(clk), .clkref(ref_), .din(din), .dout(dout), .ready(ready), .addr(addr), .oe(oe), .we(we), .refresh_sync(1'b0),
		.b_req(b_req), .b_we(b_we), .b_addr(b_addr), .b_din(b_din), .b_dout(b_dout), .b_done(b_done));
	sdram32_model ram (.dq(dq), .a(a), .dqm(dqm), .ba(ba), .cs_n(cs), .ras_n(ras), .cas_n(cas), .we_n(we_n), .cke(1'b1), .clk(sck));

	// Two drivers on the bus at one time
	integer fights = 0;
	always @(posedge clk or negedge clk) #1 if (ram.drive && dut.sd_data_drive) fights = fights + 1;

	reg [7:0] ma [0:1023]; reg [31:0] mb [0:255];   // what each port should find
	integer i, na = 0, nb = 0, ea = 0, eb = 0, load = 50, idle = 0;
	initial begin
		for (i = 0; i < 1024; i = i + 1) ma[i] = 0; for (i = 0; i < 256; i = i + 1) mb[i] = 0;
		for (i = 0; i < 2097152; i = i + 1) ram.mem[i] = 0;
		#300 init = 0;
	end
	// 1024 bytes spread over banks 0 to 2, a few rows and columns
	function [24:0] fa(input [9:0] n);
		reg [1:0] k;
		begin k = (n[9:8] == 3) ? 2'd1 : n[9:8]; fa = {2'b00, k, 6'd0, n[9:8] == 3, n[7:4], 5'd0, n[3:2], 1'b1, n[1:0]}; end
	endfunction

	// Port A: new request on the edge that ends q==7, like cur_own
	reg [9:0] an = 0, a1 = 0; reg r1 = 0, r2 = 0; reg [7:0] x1 = 0, x2 = 0;
	always @(posedge clk) if (ready && dut.q == 3'd7) begin
		// dout of the cycle just finishing arrives at the next q==0
		if (oe) begin r1 = 1; x1 = ma[an]; end else r1 = 0;
		if (we) ma[an] = din;
		an = $random; addr <= fa(an); din <= $random;
		oe <= 0; we <= 0;
		if ($unsigned($random) % 100 < load) begin if ($random & 1) we <= 1; else oe <= 1; end
	end
	always @(posedge clk) if (ready && dut.q == 3'd1 && r1) begin
		na = na + 1; r1 = 0;
		if (dout !== x1) begin ea = ea + 1; if (ea < 5) $display("A read %h for %h at %0t", dout, x1, $realtime); end
	end

	// Port B: from clk28, as general_sound.v does it
	reg [7:0] bn = 0;
	always @(posedge clk28) if (ready) begin
		if (b_req == b_done) begin
			if (nb != 0 && !b_we && idle == 0 && b_dout !== mb[bn]) begin eb = eb + 1; if (eb < 5) $display("B read %h for %h at %0t", b_dout, mb[bn], $realtime); end
			if (idle == 0) idle = $unsigned($random) % 6;
			else begin
				idle = idle - 1;
				if (idle == 0) begin
					if (b_we && nb != 0) ;
					bn = $random; b_addr <= {6'd0, bn[7:4], 1'b1, 4'd0, bn[3:0]};
					b_we <= $random; b_din <= $random; b_req <= ~b_req; nb = nb + 1;
				end
			end
		end
	end
	always @(posedge clk28) if (b_req != b_done && b_we) mb[bn] = b_din;

	initial begin
		wait (ready);
		for (load = 0; load <= 100; load = load + 25) #300000 $display("load %0d%%: A %0d reads, %0d wrong; B %0d accesses, %0d wrong; refreshes %0d, model errors %0d, bus fights %0d",
			load, na, ea, nb, eb, ram.refreshes, ram.errors, fights);
		$finish;
	end
endmodule

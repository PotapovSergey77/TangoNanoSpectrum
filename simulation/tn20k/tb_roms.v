// flash_rom.v and sdram_tn20k.v as tn20k_spectrum.v joins them, and the
// whole of both ROM images through them.  run_roms.sh
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
`timescale 1ns/1fs
module tb_roms;
	localparam real P = 1000.0 / 57.0;
	reg clk = 0, sck = 0, clk28 = 0;
	initial begin #100; forever begin clk = 1; #(P/2) clk = 0; #(P/2); end end
	initial begin #(100 + P * 14 / 16 - 4); forever begin sck = 1; #(P/2) sck = 0; #(P/2); end end
	initial begin #100; forever begin clk28 = 1; #P clk28 = 0; #P; end end
	reg init = 1; initial #300 init = 0;
	wire clkref, tick, tick_all; reg skip = 0;
	clocks ck (.CLK(clk28), .nRESET(~init), .MREQ(1'b0), .SPEED(2'd0), .RATE128(1'b0), .CLK_REF(clkref), .CLKEN_SLOT_ALL(tick_all),
		.CLKEN_PSG(), .CLKEN_CPU(), .CLKEN_MEM(), .CLKEN_DIO(), .CLKEN_VID(), .VID_MEM_SYNC(), .CLKEN_SLOT(tick), .HOLD());
	always @(posedge clk28) if (tick_all) skip <= ~tick;

	wire [31:0] dq; wire [10:0] a; wire [3:0] dqm; wire [1:0] ba; wire cs, we_n, ras, cas, ready;
	reg [31:0] keep = 0; always @(dq) if (^dq !== 1'bx) keep = dq;
	assign (weak0, weak1) dq = keep;
	wire mreq, mdone, gdone, gok, rreq, rdone, rok; wire [12:0] ma; wire [31:0] md; wire [19:0] ra; wire [7:0] rd;
	reg wr = 0; reg [19:0] ah = 0; reg [7:0] dh = 0;
	always @(posedge clk28) if (tick) begin wr <= rreq; if (rreq) begin ah <= ra; dh <= rd; end end
	sdram_tn20k sdr (.sd_data(dq), .sd_addr(a), .sd_dqm(dqm), .sd_ba(ba), .sd_cs(cs), .sd_we(we_n), .sd_ras(ras), .sd_cas(cas),
		.init(init), .clk(clk), .clkref(clkref), .din(dh), .dout(), .ready(ready), .addr({5'b00001, ah}), .oe(1'b0), .we(wr & ~skip), .refresh_sync(1'b0),
		.b_req(mreq), .b_we(1'b1), .b_addr({6'd0, ma}), .b_din(md), .b_dout(), .b_done(mdone));
	sdram32_model ram (.dq(dq), .a(a), .dqm(dqm), .ba(ba), .cs_n(cs), .ras_n(ras), .cas_n(cas), .we_n(we_n), .cke(1'b1), .clk(sck));
	wire fcs, fsck, fsi, fso;
	flash_model flash (.cs(fcs), .sck(fsck), .si(fsi), .so(fso));
	flash_rom dut (.clk(clk28), .go(ready), .f_cs(fcs), .f_sck(fsck), .f_si(fsi), .f_so(fso), .m_req(mreq), .m_addr(ma), .m_dout(md),
		.done(gdone), .ok(gok), .rom_go(1'b1), .rom_req(rreq), .rom_ack(tick), .rom_addr(ra), .rom_dout(rd), .rom_done(rdone), .rom_ok(rok));

	// where a byte of the second image should be, as a byte address
	function integer place(input integer i, input integer copy);
		place = 'h100000 + ((i >= 'hc000 && i < 'he000) ? (copy ? 'he6000 : 'hc0000) + i - 'hc000 : i);
	endfunction
	integer k, j;
	integer i, bg = 0, br = 0, hurt = -1; reg [1023:0] name;
	initial begin
		for (i = 0; i < 2097152; i = i + 1) ram.mem[i] = 32'hdeadbeef;
		if ($value$plusargs("ROMS=%s", name)) $readmemh(name, flash.mem);
		if ($value$plusargs("HURT=%d", hurt)) flash.mem[hurt] = flash.mem[hurt] ^ 8'h10;
		wait (rdone); #1000;
		for (i = 0; i < 32768; i = i + 1) if (ram.mem[21'h180000 + i / 4][8 * (i % 4) +: 8] !== flash.mem[i + 4]) bg = bg + 1;
		for (k = 0; k < 2; k = k + 1) for (i = 0; i < 196608; i = i + 1) begin
			j = place(i, k);
			if (ram.mem[j / 4][8 * (j % 4) +: 8] !== flash.mem[65540 + i]) br = br + 1;
		end
		$display("%0.1f ms: General Sound whole %b, %0d bytes wrong; machines whole %b, %0d bytes wrong; %0d writes, model errors %0d, flash errors %0d",
			$realtime / 1e6, gok, bg, rok, br, ram.writes, ram.errors, flash.bad);
		$finish;
	end
endmodule

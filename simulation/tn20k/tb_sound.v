// Everything a program can do to sound_ports.v with OUT, and what comes out:
// which port reaches which side, who is kept out while TR-DOS is paged, the
// SAA1099's switch and its pitch. And MIDI through the AY's port A.
`timescale 1ns/1ps
module tb_sound;
	reg clk = 0;
	always #17.544 clk = ~clk;         // 28.5MHz
	reg reset_n = 0, trdos = 0, wr = 0;
	reg [15:0] a = 0;
	reg [7:0] d = 0;
	wire psg = a[0] & a[15] & ~a[1] & (a[7:0] != 8'hdd);
	wire aywr = wr & psg;
	wire signed [16:0] l, r;
	sound_ports dut (.clk(clk), .reset_n(reset_n), .io_wr(wr & ~trdos), .a(a[8:0]),
		.din(d), .ay_sel(aywr & a[14]), .left(l), .right(r));

	reg [1:0] div = 0;
	always @(posedge clk) div <= div + 1;
	wire [7:0] ioa;
	wire ioa_in;
	YM2149 ay (.I_DA(d), .O_DA(), .O_DA_OE_L(), .I_A9_L(1'b0), .I_A8(1'b1),
		.I_BDIR(aywr), .I_BC2(1'b1), .I_BC1(psg & a[14]), .I_SEL_L(1'b1),
		.O_AUDIO(), .VOL_ADDR(), .VOL_DATA(10'd0), .I_IOA(8'd0), .O_IOA(ioa),
		.O_IOA_OE_L(ioa_in), .I_IOB(8'd0), .O_IOB(), .O_IOB_OE_L(),
		.ENA(div == 0), .RESET_L(reset_n), .CLK(clk));
	wire midi = ioa_in | ioa[2];

	integer bad = 0, n = 0;
	task ok(input c, input [8*40-1:0] what);
		begin n = n + 1; if (!c) begin bad = bad + 1; $display("WRONG: %0s (l=%0d r=%0d)", what, l, r); end end
	endtask
	task out(input [15:0] p, input [7:0] v);
		begin @(posedge clk); #1 a = p; d = v; wr = 1; repeat (24) @(posedge clk); #1 wr = 0; repeat (12) @(posedge clk); end
	endtask
	task rst;
		begin reset_n = 0; repeat (10) @(posedge clk); reset_n = 1; repeat (10) @(posedge clk); end
	endtask
	task saa(input [7:0] g, input [7:0] v); begin out(16'h01ff, g); out(16'h00ff, v); end endtask
	// edges of the left side in n clocks
	integer k, e; reg was;
	task edges(input integer len);
		begin e = 0; was = l > 400; for (k = 0; k < len; k = k + 1) begin @(posedge clk); if ((l > 400) != was) begin was = ~was; e = e + 1; end end end
	endtask

	// What the ROM's PLAY does: $FE or $FA into register 14, a bit at a time
	reg [7:0] rx; integer b;
	task midi_byte(input [7:0] v);
		begin
			out(16'hbffd, 8'hfa); ok(midi == 0, "MIDI start");
			for (b = 0; b < 8; b = b + 1) begin out(16'hbffd, v[b] ? 8'hfe : 8'hfa); rx[b] = midi; end
			out(16'hbffd, 8'hfe); ok(midi == 1, "MIDI stop"); ok(rx == v, "MIDI byte");
		end
	endtask

	initial begin
		rst;
		ok(l == 0 && r == 0, "silent after reset");
		out(16'h00fb, 8'hff); ok(l > 7500 && r > 7500, "Covox FB");        rst;
		out(16'hfffb, 8'h00); ok(l < -7500 && r < -7500, "Covox, any A15-A8"); rst;
		out(16'hdddd, 8'hff); ok(l > 7500 && r > 7500, "Covox DD");        rst;
		out(16'h00df, 8'hff); ok(l > 7500 && r > 7500, "SpecDrum DF");     rst;
		out(16'h000f, 8'hff); ok(l > 3500 && r > -50 && r < 50, "SounDrive 0F left");  rst;
		out(16'h001f, 8'hff); ok(l > 3500 && r > -50 && r < 50, "SounDrive 1F left");  rst;
		out(16'h003f, 8'hff); ok(l > 3500 && r > -50 && r < 50, "Profi 3F left");      rst;
		out(16'h004f, 8'hff); ok(r > 3500 && l > -50 && l < 50, "SounDrive 4F right"); rst;
		out(16'h005f, 8'hff); ok(r > 3500 && l > -50 && l < 50, "SounDrive 5F right"); rst;
		out(16'h00fe, 8'hff); out(16'h7ffd, 8'h10); out(16'h00b3, 8'hff); out(16'h00bb, 8'hff);
		out(16'h0057, 8'hff); out(16'h0077, 8'hff); out(16'h00e3, 8'hff); out(16'h00eb, 8'hff);
		out(16'h007f, 8'hff); ok(l >= -2 && l <= 2 && r >= -2 && r <= 2, "other people's ports");
		trdos = 1;
		out(16'h001f, 8'hff); out(16'h005f, 8'hff); out(16'h003f, 8'hff);
		ok(l >= -2 && l <= 2 && r >= -2 && r <= 2, "TR-DOS keeps its ports");
		trdos = 0;

		// 8MHz/256: A = 440Hz is octave 3, 511 - 15625*8/440 = 227
		saa(8'h00, 8'hff); saa(8'h08, 8'd227); saa(8'h10, 8'h03); saa(8'h14, 8'h01);
		edges(200000); ok(e == 0, "SAA silent until enabled");
		saa(8'h1c, 8'h01);
		edges(570000); ok(e >= 17 && e <= 18, "SAA 440Hz");
		out(16'hfffd, 8'hff); edges(200000); ok(e <= 1, "SAA stopped by FF");
		out(16'hfffd, 8'hf7); edges(570000); ok(e >= 17 && e <= 18, "SAA started by F7");
		trdos = 1; saa(8'h1c, 8'h00); trdos = 0;
		edges(570000); ok(e >= 17 && e <= 18, "TR-DOS keeps FF");
		rst; edges(200000); ok(e == 0, "SAA silent after reset");

		// The Covox's last byte fades to nothing
		out(16'h00fb, 8'h00); k = l; repeat (3000000) @(posedge clk);
		ok(k < -7500 && l > -2500 && l < 0, "rest level taken out");

		rst;
		ok(midi == 1, "MIDI idle after reset");
		out(16'hfffd, 8'h07); out(16'hbffd, 8'hff); out(16'hfffd, 8'h0e); out(16'hbffd, 8'hfe);
		ok(midi == 1, "MIDI idle");
		midi_byte(8'h90); midi_byte(8'h3c); midi_byte(8'h7f);
		$display("%0d checks, %0d wrong", n, bad);
		$finish;
	end
endmodule

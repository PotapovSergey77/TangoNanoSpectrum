// sound_ports.v
//
// The sound devices that are nothing but ports: Covox, SounDrive and the
// SAA1099, see saa1099.v. Write only, all of them.
//
//   $FB         Covox, the Pentagon's
//   $DD         Covox, the Scorpion's
//   $DF         SpecDrum, the same thing elsewhere
//   $0F $1F     SounDrive, left
//   $4F $5F     SounDrive, right
//   $3F         Profi's Covox: left here, its right is $5F
//   $FF $1FF    SAA1099, data and register number
//
// $1F, $3F, $5F, $DF and $FF are the Beta Disk's as well. It is the machine
// that keeps them apart, here as in the original: the Beta's ports exist
// only while TR-DOS is paged, and these only while it is not. A program in
// RAM has TR-DOS paged out by its first fetch, so it reaches the sound and
// TR-DOS itself reaches the disk.
//
// The SAA's clock is switched as on the ZXM-SoundCard and ZX-MultiSound:
// $Fx into $FFFD, bit 3 low to run and high to stop. Programs for cards
// without the switch know nothing of it, so selecting one of the chip's
// registers starts it too.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)

module sound_ports (
	input             clk,        // 28.5MHz
	input             reset_n,
	input             io_wr,      // an IO write, TR-DOS not paged
	input      [8:0]  a,
	input      [7:0]  din,
	input             ay_sel,     // a write to $FFFD
	output reg signed [16:0] left  = 17'sd0,   // no constant part
	output reg signed [16:0] right = 17'sd0
);
	// ---- four DACs, two to a side; a mono one goes into all four
	reg  [7:0] dac_a = 8'h80, dac_b = 8'h80, dac_c = 8'h80, dac_d = 8'h80;
	wire       mono = (a[7:0] == 8'hfb) || (a[7:0] == 8'hdd) || (a[7:0] == 8'hdf);
	always @(posedge clk or negedge reset_n)
		if (!reset_n) begin
			dac_a <= 8'h80; dac_b <= 8'h80;
			dac_c <= 8'h80; dac_d <= 8'h80;
		end else if (io_wr) begin
			if (mono || a[7:0] == 8'h0f || a[7:0] == 8'h3f) dac_a <= din;
			if (mono || a[7:0] == 8'h1f)                    dac_b <= din;
			if (mono || a[7:0] == 8'h4f)                    dac_c <= din;
			if (mono || a[7:0] == 8'h5f)                    dac_d <= din;
		end

	// ---- SAA1099
	wire       saa_wr = io_wr && (a[7:0] == 8'hff);
	reg        saa_run = 1'b0;
	always @(posedge clk or negedge reset_n)
		if (!reset_n)                          saa_run <= 1'b0;
		else if (ay_sel && din[7:4] == 4'hf)   saa_run <= ~din[3];
		else if (saa_wr && a[8] && din <= 8'h1c) saa_run <= 1'b1;
	wire [11:0] saa_l, saa_r;
	saa1099 saa (
		.clk(clk), .reset_n(reset_n), .run(saa_run),
		.wr(saa_wr), .a0(a[8]), .din(din),
		.left(saa_l), .right(saa_r));

	// ---- together, each as loud as an AY with the same chord: a DAC step
	// is 31, and an SAA one is 5 5/8.
	function [15:0] pair(input [7:0] x, input [7:0] y);
		pair = ({8'd0, x} + {8'd0, y}) * 16'd31;
	endfunction
	function [15:0] saa_lev(input [11:0] x);
		saa_lev = {2'b00, x, 2'b00} + {4'd0, x} + {5'd0, x[11:1]} + {7'd0, x[11:3]};
	endfunction
	reg  [15:0] sum_l = 16'd7936, sum_r = 16'd7936;
	always @(posedge clk) begin
		sum_l <= pair(dac_a, dac_b) + saa_lev(saa_l);
		sum_r <= pair(dac_c, dac_d) + saa_lev(saa_r);
	end

	// Where it rests is anybody's guess - a Covox is left at whatever
	// byte came last, and the SAA only ever goes up from zero. Followed
	// slowly, 70ms, and taken out.
	reg  [8:0]  tick = 9'd0;
	reg  [27:0] dc_l = {16'd7936, 12'd0}, dc_r = {16'd7936, 12'd0};
	always @(posedge clk) begin
		tick <= tick + 9'd1;
		if (tick == 9'd0) begin
			dc_l <= dc_l + {12'd0, sum_l} - {12'd0, dc_l[27:12]};
			dc_r <= dc_r + {12'd0, sum_r} - {12'd0, dc_r[27:12]};
		end
		left  <= $signed({1'b0, sum_l}) - $signed({1'b0, dc_l[27:12]});
		right <= $signed({1'b0, sum_r}) - $signed({1'b0, dc_r[27:12]});
	end
endmodule

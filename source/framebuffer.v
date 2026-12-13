// framebuffer.v
//
// One frame of the Spectrum's raster in block RAM: 352 x 288, four bits
// a pixel. Written in the machine's clock domain, read in HDMI's.
//
// The machine's raster is not an HDMI raster - 448 or 456 pixels to a
// line, 311 to 320 lines - and the counters that make it must not be
// touched, since contention, interrupt and border all hang off them. So
// the finished picture is taken here, after everything, and HDMI reads
// it back on its own timing.
//
// The four bits are {bright, G, R, B}. Bright black is never drawn, so
// that code carries the on-screen line instead.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)

module framebuffer (
	// machine side
	input             clk,
	input             ce,        // video.v's 14MHz enable
	input      [9:0]  hcnt,      // video.v's counters, two counts a pixel
	input      [9:0]  vcnt,      // and two a line
	input      [9:0]  hlast,
	input      [8:0]  vlast,
	input             pentagon,
	input             osd,
	input      [3:0]  r, g, b,
	output reg        row4 = 1'b0,   // toggles as row 4 starts being written

	// HDMI side
	input             rclk,
	input      [16:0] raddr,
	output reg [3:0]  rdata
);
	localparam W = 352, H = 288;

	// Where the paper reaches the output, counted in pixels from
	// hcnt = 0. The Sinclair machines delay it nine pixels in video.v to
	// meet their border; Pentagon does not.
	wire [8:0] paper  = pentagon ? 9'd4 : 9'd13;
	wire [8:0] x      = hcnt[9:1];
	// 48 pixels of border ahead of it, so capture begins in the tail of
	// the line before.
	wire [8:0] xstart = hlast[9:1] + 9'd1 + paper - 9'd48;
	wire [8:0] line   = vcnt[9:1];
	wire [8:0] nline  = (line == vlast) ? 9'd0 : line + 9'd1;

	reg        frame  = 1'b0;
	reg [8:0]  left   = 9'd0;        // pixels still to take on this row
	reg [16:0] waddr  = 17'd0;
	reg        we     = 1'b0;
	reg [3:0]  wdata  = 4'd0;

	wire first = (nline == vlast - 9'd47);   // 48 lines of border above
	wire past  = (nline == 9'd240);          // 192 of paper, 48 below
	wire start = (x == xstart);
	wire live  = first | (frame & ~past);

	wire       lit   = r[3] | g[3] | b[3];
	wire [3:0] pixel = osd ? 4'b1000
	                       : {lit & (r[0] | g[0] | b[0]), g[3], r[3], b[3]};

	always @(posedge clk) begin
		we <= 1'b0;
		if (we) waddr <= waddr + 17'd1;
		// hcnt[0] clear is the second half of a pixel as far as the
		// registered colour outputs go: they have settled.
		if (ce && hcnt[0] == 1'b0) begin
			wdata <= pixel;
			if (start) begin
				frame <= live;
				left  <= live ? W - 1 : 9'd0;
				we    <= live;
				if (first) waddr <= 17'd0;
				if (nline == vlast - 9'd43) row4 <= ~row4;
			end else if (left != 9'd0) begin
				left <= left - 9'd1;
				we   <= 1'b1;
			end
		end
	end

	reg [3:0] mem [0:W*H-1];
	always @(posedge clk) if (we) mem[waddr] <= wdata;
	always @(posedge rclk) rdata <= mem[raddr];
endmodule

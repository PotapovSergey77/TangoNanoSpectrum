// lcd_out.v against a panel that checks everything: the clock's edges,
// the timings, and each pixel of each frame against what the geometry
// says, worked out here a second time in real numbers. The machine keeps
// writing meanwhile, a different random picture every frame, so a frame
// put together from two is an error too.  run_lcd.sh
//
//   +LINES=<n>  machine lines a frame   +LINE=<us>  length of one
//   +ZOOM=0/1
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
`timescale 1ns/1fs
module tb_lcd;
	reg clk = 0; always #(500.0/27.0) clk = ~clk;
	reg resetn = 0; initial begin
		// Started near the end of a frame it is in step from the first. From
		// elsewhere it takes some ten frames, each 25 lines short.
		#1000 resetn = 1; #1 dut.v = 280;
	end
	real lines = 312, line = 64.0; integer zoom = 1, i;
	initial begin
		i = $value$plusargs("LINES=%f", lines); i = $value$plusargs("LINE=%f", line);
		i = $value$plusargs("ZOOM=%d", zoom);
	end

	function [3:0] pic(input integer r, input integer x, input integer k);
		reg [31:0] t;
		begin
			t = (r * 32'd73856093) ^ (x * 32'd19349663) ^ (k * 32'd83492791);
			t = (t ^ (t >> 13)) * 32'd1274126177;
			pic = t[19:16];
		end
	endfunction

	reg [3:0] mem [0:352*288-1];
	wire [16:0] fa; reg [3:0] fd; reg row4 = 0;
	always @(posedge clk) fd <= mem[fa];
	integer wr, wx, wk = 0; real t0;
	initial begin
		for (wr = 0; wr < 352*288; wr = wr + 1) mem[wr] = 0;
		#5000 t0 = $realtime;
		forever begin
			for (wr = 0; wr < 288; wr = wr + 1) begin
				#(t0 + wr * line * 1000 - $realtime);
				if (wr == 4) row4 = ~row4;
				// in eighths, spread along the line
				for (wx = 0; wx < 352; wx = wx + 1) begin
					mem[wr * 352 + wx] = pic(wr, wx, wk);
					if (wx % 44 == 43) #(line * 90);
				end
			end
			wk = wk + 1; t0 = t0 + lines * line * 1000;
		end
	end

	wire pc, hs, vs, de; wire [4:0] r, b; wire [5:0] g;
	lcd_out dut (.clk(clk), .resetn(resetn), .zoom(zoom[0]), .row4(row4), .fb_addr(fa), .fb_data(fd),
		.lcd_clk(pc), .lcd_hs(hs), .lcd_vs(vs), .lcd_de(de), .lcd_r(r), .lcd_g(g), .lcd_b(b));

	integer bad = 0, badpix = 0, pix = 0;
	task err(input [60*8:1] what); begin bad = bad + 1; if (bad < 12) $display("[%0.3f ms] %0s", $realtime / 1e6, what); end endtask

	// Nothing moves near an edge of the panel's clock
	wire [18:0] bus = {hs, vs, de, r, g, b};
	real t_bus = 0, t_edge = 0, t_rise = 0;
	always @(bus) begin t_bus = $realtime; if (resetn && $realtime > 3000 && $realtime - t_edge < 30) err("hold"); end
	always @(pc) begin t_edge = $realtime; if ($realtime > 3000 && $realtime - t_bus < 30) err("setup"); end

	// What the picture should be: the share of the output pixel that each
	// source pixel covers, summed as light.
	real level [0:3];
	initial begin level[0] = 0; level[1] = 1; level[2] = 2; level[3] = 3; end
	function integer src(input real p, input integer max);
		src = (p < 0) ? 0 : (p > max) ? max : $rtoi(p);
	endfunction
	function [5:0] amp(input [3:0] p, input integer ch);   // 2 g, 1 r, 0 b
		amp = (p == 8) ? (ch == 2 ? 1 : 0) : !p[ch] ? 0 : p[3] ? 3 : 2;
	endfunction
	function real want(input integer x, input integer y, input integer k, input integer ch);
		real x0, x1, y0, y1, s, fx, fy; integer ix, iy;
		begin
			if (zoom == 0) want = amp(pic(y + 8, src(x - 64, 351), k), ch);
			else begin
				x0 = x * 0.75 - 4; y0 = y * 0.75 + 42; s = 0;
				for (ix = 0; ix < 2; ix = ix + 1) for (iy = 0; iy < 2; iy = iy + 1) begin
					x1 = $floor(x0) + ix; y1 = $floor(y0) + iy;
					fx = (x0 + 0.75 < x1 + 1 ? x0 + 0.75 : x1 + 1) - (x0 > x1 ? x0 : x1);
					fy = (y0 + 0.75 < y1 + 1 ? y0 + 0.75 : y1 + 1) - (y0 > y1 ? y0 : y1);
					if (fx > 0 && fy > 0) s = s + fx * fy * amp(pic(src(y1, 287), src(x1, 351), k), ch);
				end
				want = s / 0.5625;
			end
		end
	endfunction
	function integer code(input real s); code = $rtoi(63.0 * ((s <= 0.0001) ? 0.0 : $pow(s / 3.0, 1 / 2.2)) + 0.5); endfunction

	integer x = 0, y = 0, hcount = 0, ln = 0, frames = 0, k = -1, since_hs = 0, hw = 0, lines_seen = 0, er, eg, eb, minl = 9999, maxl = 0, v0 = 0;
	reg hs1 = 1, vs1 = 1, de1 = 0;
	always @(posedge pc) begin
		hs1 <= hs; vs1 <= vs; de1 <= de; since_hs = since_hs + 1;
		if (hs1 && !hs) begin
			if (frames > 1 && since_hs != 576) err("line is not 576 clocks");
			since_hs = 0; ln = ln + 1;
		end
		if (!hs1 && hs && frames > 1 && since_hs != 41) err("hsync is not 41");
		if (de && !de1) begin
			if (frames > 1 && since_hs != 43) err("picture does not start 43 after hsync");
			if (y == 0 && frames > 1 && ln != 12) err("picture does not start 12 lines after vsync");
			if (y == 0) k = wk;       // the frame being written now is the one to show
			x = 0;
		end
		if (de) begin
			if (frames > 1) begin
				pix = pix + 1;
				er = code(want(x, y, k, 1)); eg = code(want(x, y, k, 2)); eb = code(want(x, y, k, 0));
				if (g !== eg[5:0] || r !== er[5:1] || b !== eb[5:1]) begin
					badpix = badpix + 1;
					if (badpix < 6) $display("pixel %0d,%0d of frame %0d: %0d %0d %0d, expected %0d %0d %0d", x, y, k, r, g, b, er / 2, eg, eb / 2);
				end
			end
			x = x + 1;
		end
		if (!de && de1) begin if (frames > 1 && x != 480) err("line of picture is not 480"); y = y + 1; end
		if (vs1 && !vs) begin
			if (frames > 1) begin if (y != 272) err("not 272 lines of picture"); if (ln < minl) minl = ln; if (ln > maxl) maxl = ln; end
			frames = frames + 1; y = 0; ln = 0;
			if (frames == 4) begin
				$display("%0d pixels, %0d wrong; %0d to %0d lines a frame; %0d timing errors", pix, badpix, minl, maxl, bad);
				$finish;
			end
		end
	end
endmodule

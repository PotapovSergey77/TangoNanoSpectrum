// lcd_out.v
//
// The framebuffer on the 4.3" 480 x 272 panel of the board's LCD
// connector, in place of hdmi_out.v: the two share eight pins, so it is
// one or the other - see LCD in tn20k_spectrum.v.
//
// zoom = 1: every three pixels become four, both ways. 341 x 256 of
// picture, and the border to the edges. An output pixel covers three
// quarters of one of ours, so half of them lie across two, and get of
// each what they cover - as light, not as numbers, or thin lines would
// come out too dark.
// zoom = 0: pixel for pixel, the picture smaller and the border wider.
//
// Where the panel is wider than what the framebuffer has, the outermost
// pixel of the border goes on to the edge.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)

module lcd_out (
	input             clk,         // 27MHz, three to a pixel
	input             resetn,
	input             zoom,
	input             row4,        // framebuffer.v, machine domain

	output reg [16:0] fb_addr,
	input      [3:0]  fb_data,

	output reg        lcd_clk = 1'b0,
	output reg        lcd_hs  = 1'b1,
	output reg        lcd_vs  = 1'b1,
	output reg        lcd_de  = 1'b0,
	output reg [4:0]  lcd_r   = 5'd0,
	output reg [5:0]  lcd_g   = 6'd0,
	output reg [4:0]  lcd_b   = 5'd0
);
	// 576 pixels of 9MHz are 64us, the machine's own line, so the panel's
	// frame follows the machine's: 312 lines for a 48K, 320 for Pentagon,
	// 312 or 313 for the others. The panel wants 288 or so and takes more.
	localparam H_SYNC = 41, H_ON = 43, H_OFF = H_ON + 480, H_TOT = 576;
	localparam V_SYNC = 10, V_ON = 12, V_OFF = V_ON + 272;

	// The frame starts this many lines after row 4 of a new one begins
	// to be written. Zoomed, the first line shown needs rows 38 and 39,
	// and by then the writing is at 46. It gains on the reading from
	// there, and the last line is read before the next frame's writing
	// is ten rows down: they never cross. tb_lcd.v watches that.
	localparam DELAY = 30;

	reg [2:0] row4_s = 3'd0;
	reg [1:0] zoom_s = 2'b00;
	reg       z      = 1'b0;         // changes between frames only
	reg [4:0] wait_n = 5'd0;
	reg       due    = 1'b0;
	reg [1:0] c = 2'd0;              // thirds of a pixel
	reg [9:0] h = 10'd0;
	reg [8:0] v = 9'd0;

	wire h_end = (c == 2'd2) && (h == H_TOT - 1);
	// 400 is for a machine whose frame never comes.
	wire v_end = h_end && ((v >= V_OFF + 2 && due) || v == 9'd400);

	always @(posedge clk or negedge resetn) begin
		if (!resetn) begin
			row4_s <= 3'd0;
			wait_n <= 5'd0;
			due    <= 1'b0;
			c      <= 2'd0;
			h      <= 10'd0;
			v      <= 9'd0;
		end else begin
			row4_s <= {row4_s[1:0], row4};
			c <= (c == 2'd2) ? 2'd0 : c + 2'd1;
			if (c == 2'd2) h <= (h == H_TOT - 1) ? 10'd0 : h + 10'd1;
			if (h_end)     v <= v_end ? 9'd0 : v + 9'd1;

			if (row4_s[2] != row4_s[1]) wait_n <= DELAY;
			else if (h_end && wait_n != 5'd0) wait_n <= wait_n - 5'd1;
			if (h_end && wait_n == 5'd1) due <= 1'b1;
			else if (v_end)              due <= 1'b0;
		end
	end

	always @(posedge clk) begin
		zoom_s <= {zoom_s[0], zoom};
		if (v_end) z <= zoom_s[1];
	end

	// Both ways the same: a step to the next source pixel on three
	// outputs of four, and the weight, in thirds, of that one against the
	// one before it.
	//
	//   output   0   1   2   3
	//   source   0  0,1 1,2  2
	//   weight   3   2   1   3
	function [1:0] weight(input [1:0] p);
		weight = (p == 2'd1) ? 2'd2 : (p == 2'd2) ? 2'd1 : 2'd3;
	endfunction

	// Rows. The centre of the paper, row 144, four lines below the centre
	// of the panel: its frame hides some of the top and none of the bottom.
	wire v_act = (v >= V_ON) && (v < V_OFF);
	reg  [16:0] row = 17'd0;
	reg  [1:0]  yp  = 2'd0;
	always @(posedge clk)
		if (h_end) begin
			if (!v_act) begin
				row <= z ? 17'd39 * 17'd352 : 17'd4 * 17'd352;
				yp  <= 2'd0;
			end else begin
				yp <= yp + 2'd1;
				if (!z || yp != 2'd2) row <= row + 17'd352;
			end
		end
	wire [1:0] wy = z ? weight(yp) : 2'd3;

	// Columns, started two pixels ahead for the way through the memory.
	// Column 176 goes to the centre: the first is 176 - 180 zoomed and
	// 176 - 240 not.
	localparam PRE = 3;
	wire pre = (h == H_ON - PRE);
	reg  signed [9:0] col = 10'sd0;
	reg  [1:0] xp = 2'd0;
	always @(posedge clk)
		if (c == 2'd2) begin
			if (pre) begin
				col <= z ? -10'sd4 : -10'sd64;
				xp  <= 2'd0;
			end else begin
				xp <= xp + 2'd1;
				if (!z || xp != 2'd2) col <= col + 10'sd1;
			end
		end
	wire [8:0] cx = (col < 0) ? 9'd0 : (col > 10'sd351) ? 9'd351 : col[8:0];

	// Two reads a pixel: the row and the one above.
	//
	//   c == 0   address of this column, this row
	//   c == 1   address of this column, row above    (memory reads first)
	//   c == 2                                        first in fb_data
	//   c == 0                                        second
	reg [3:0] lo = 4'd0;                 // this row, this column
	reg [3:0] q00 = 4'd0, q01 = 4'd0;    // row above: last column, this
	reg [3:0] q10 = 4'd0, q11 = 4'd0;    // this row:  last column, this
	reg [1:0] wx = 2'd3;
	always @(posedge clk) begin
		if (c == 2'd0) fb_addr <= row + {8'd0, cx};
		if (c == 2'd1) fb_addr <= fb_addr - 17'd352;
		if (c == 2'd2) lo <= fb_data;
		if (c == 2'd0) begin
			q00 <= q01;  q01 <= fb_data;
			q10 <= q11;  q11 <= lo;
			// xp has moved on by one since those were asked for
			wx  <= z ? weight(xp - 2'd1) : 2'd3;
		end
	end

	// Light: bright is 3, normal 2, so normal is 83% of full by numbers,
	// about what the HDMI side has. The on-screen line's colour is green
	// at 1. Ninths by position, so the sum goes to 27.
	function [1:0] lit(input [3:0] p, input on);
		lit = (p == 4'b1000) ? 2'd0 : !on ? 2'd0 : p[3] ? 2'd3 : 2'd2;
	endfunction
	function [4:0] mix(input [1:0] a, b, cc, d, input [1:0] x, y);
		reg [3:0] t, u;
		begin
			t = a  * (2'd3 - x) + b * x;
			u = cc * (2'd3 - x) + d * x;
			mix = t * (2'd3 - y) + u * y;
		end
	endfunction
	// 63 * (s / 27) ^ (1 / 2.2)
	function [5:0] code(input [4:0] s);
		case (s)
			5'd0:  code = 6'd0;   5'd1:  code = 6'd14;  5'd2:  code = 6'd19;  5'd3:  code = 6'd23;
			5'd4:  code = 6'd26;  5'd5:  code = 6'd29;  5'd6:  code = 6'd32;  5'd7:  code = 6'd34;
			5'd8:  code = 6'd36;  5'd9:  code = 6'd38;  5'd10: code = 6'd40;  5'd11: code = 6'd42;
			5'd12: code = 6'd44;  5'd13: code = 6'd45;  5'd14: code = 6'd47;  5'd15: code = 6'd48;
			5'd16: code = 6'd50;  5'd17: code = 6'd51;  5'd18: code = 6'd52;  5'd19: code = 6'd54;
			5'd20: code = 6'd55;  5'd21: code = 6'd56;  5'd22: code = 6'd57;  5'd23: code = 6'd59;
			5'd24: code = 6'd60;  5'd25: code = 6'd61;  5'd26: code = 6'd62;  default: code = 6'd63;
		endcase
	endfunction
	function [1:0] grn(input [3:0] p);
		grn = (p == 4'b1000) ? 2'd1 : lit(p, p[2]);
	endfunction

	reg [4:0] sr = 5'd0, sg = 5'd0, sb = 5'd0;
	always @(posedge clk)
		if (c == 2'd1) begin
			sr <= mix(lit(q00, q00[1]), lit(q01, q01[1]), lit(q10, q10[1]), lit(q11, q11[1]), wx, wy);
			sg <= mix(grn(q00), grn(q01), grn(q10), grn(q11), wx, wy);
			sb <= mix(lit(q00, q00[0]), lit(q01, q01[0]), lit(q10, q10[0]), lit(q11, q11[0]), wx, wy);
		end

	// To the pins: everything moves on one clock, the panel's clock rises
	// on the next and falls on the one after. Whichever edge the panel
	// takes, what it takes stands still 37ns either side.
	wire [5:0] cr = code(sr), cb = code(sb);
	wire       de = (h >= H_ON - 1) && (h < H_OFF - 1) && v_act;
	always @(posedge clk) begin
		lcd_clk <= (c == 2'd0);
		if (c == 2'd2) begin
			lcd_hs <= !((h == H_TOT - 1) || (h < H_SYNC - 1));
			lcd_vs <= !(v < V_SYNC);
			lcd_de <= de;
			lcd_r  <= de ? cr[5:1]  : 5'd0;
			lcd_g  <= de ? code(sg) : 6'd0;
			lcd_b  <= de ? cb[5:1]  : 5'd0;
		end
	end
endmodule

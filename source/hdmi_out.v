// hdmi_out.v
//
// 720 x 576 progressive out of the framebuffer, every Spectrum pixel
// doubled both ways, with the sound in the blanking (hdmi_audio.v).
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)

module hdmi_out (
	input             clk_pix,     // 27MHz
	input             clk_ser,     // 135MHz, same PLL
	input             resetn,

	// 0: the standard 625 lines, 50.00Hz. Every sink takes it, but no
	//    machine here runs at exactly that, so now and then - about once
	//    a second on Pentagon - the picture tears.
	// 1: the frame follows the machine's own. The line stays 32us, half
	//    the machine's, so only the number of lines changes: 624 for a
	//    48K, 640 for Pentagon, 624 or 625 for the 128K and +3. Nothing
	//    tears, if the sink accepts it.
	input             genlock,
	input             row4,        // framebuffer.v, machine domain

	output     [16:0] fb_addr,
	input      [3:0]  fb_data,

	output            snd_req,     // hdmi_audio.v, hdmi_sampler
	input      [15:0] snd_l, snd_r,

	output            tmds_clk_p, tmds_clk_n,
	output     [2:0]  tmds_d_p, tmds_d_n
);
	// CEA-861 576p50
	localparam H_ACT = 720, H_FP = 12, H_SYNC = 64, H_TOT = 864;
	localparam V_ACT = 576, V_FP = 5,  V_SYNC = 5,  V_TOT = 625;
	// 704 of picture centred in 720
	localparam X0 = 8, X1 = X0 + 704;

	reg [2:0] row4_s = 3'd0;
	reg [1:0] gl_s   = 2'd0;
	reg       due    = 1'b0;     // row 4 of a new frame is in the buffer
	reg [9:0] h = 10'd0, v = 10'd0;

	wire h_end = (h == H_TOT - 1);
	// Reading starts up to four rows behind the writing and both move at
	// the same rate, so neither ever passes the other. The 720 is only
	// for a machine whose frame never comes. Decided ahead of the line's
	// end, because the preamble to the picture starts ten clocks before
	// it and has to know.
	reg  v_end = 1'b0;
	always @(posedge clk_pix)
		if (h == H_TOT - 20)
			v_end <= gl_s[1] ? ((v >= V_ACT + V_FP + V_SYNC + 10 && due) || v == 720)
			                 : (v >= V_TOT - 1);

	always @(posedge clk_pix or negedge resetn) begin
		if (!resetn) begin
			row4_s <= 3'd0;
			gl_s   <= 2'd0;
			due    <= 1'b0;
			h      <= 10'd0;
			v      <= 10'd0;
		end else begin
			row4_s <= {row4_s[1:0], row4};
			gl_s   <= {gl_s[0], genlock};
			h      <= h_end ? 10'd0 : h + 10'd1;
			if (h_end) v <= v_end ? 10'd0 : v + 10'd1;
			if (row4_s[2] != row4_s[1]) due <= 1'b1;
			else if (h_end && v_end)    due <= 1'b0;
		end
	end

	// Address of the row being shown, stepped after its second line.
	reg [16:0] row = 17'd0;
	always @(posedge clk_pix)
		if (h_end) begin
			if (v_end)                      row <= 17'd0;
			else if (v < V_ACT && v[0])     row <= row + 17'd352;
		end

	wire [9:0] hx = h - X0;
	reg [16:0] addr;
	always @(posedge clk_pix) addr <= row + {8'd0, hx[9:1]};
	assign fb_addr = addr;

	// What HDMI has in the 144 clocks between two lines of picture:
	//   12  control
	//    8  control, announcing packets
	//    2  guard
	//   64  two packets
	//    2  guard
	//   46  control
	//    8  control, announcing picture  \ only if a line of picture
	//    2  guard                        / follows
	localparam I0 = H_ACT + 22, I1 = I0 + 64;
	wire isl     = (h >= I0) && (h < I1);
	wire isl_grd = (h >= I0 - 2 && h < I0) || (h >= I1 && h < I1 + 2);
	wire isl_pre = (h >= I0 - 10) && (h < I0 - 2);
	wire pic_nxt = v_end || (v < V_ACT - 1);
	wire vid_grd = pic_nxt && (h >= H_TOT - 2);
	wire vid_pre = pic_nxt && (h >= H_TOT - 10) && (h < H_TOT - 2);

	wire       hdr;
	wire [3:0] even, odd;
	hdmi_packets pk (
		.clk(clk_pix),
		.resetn(resetn),
		.req(snd_req),
		.pcm_l(snd_l),
		.pcm_r(snd_r),
		.load0(h == I0 - 1),
		.load1(h == I0 + 31),
		.vid_info(v == V_ACT + 1),
		.aud_info(v == V_ACT + 2),
		.hdr(hdr),
		.even(even),
		.odd(odd)
	);

	// All of it delayed to meet the colour.
	reg [14:0] x1 = 15'd0, x2 = 15'd0, x3 = 15'd0;
	always @(posedge clk_pix) begin
		x1 <= {isl_pre, vid_pre, vid_grd, isl_grd, isl, h != I0, hdr, even, odd};
		x2 <= x1;
		x3 <= x2;
	end
	wire       ipre, vpre, vgrd, igrd, ipkt, nfst, hbit;
	wire [3:0] ev, od;
	assign {ipre, vpre, vgrd, igrd, ipkt, nfst, hbit, ev, od} = x3;

	// Two clocks from h to fb_data, and a third to the colour.
	reg [2:0] de_d, pic_d, hs_d, vs_d;
	always @(posedge clk_pix) begin
		de_d  <= {de_d[1:0],  (h < H_ACT) && (v < V_ACT)};
		pic_d <= {pic_d[1:0], (h >= X0) && (h < X1) && (v < V_ACT)};
		hs_d  <= {hs_d[1:0],  (h >= H_ACT + H_FP) && (h < H_ACT + H_FP + H_SYNC)};
		vs_d  <= {vs_d[1:0],  (v >= V_ACT + V_FP) && (v < V_ACT + V_FP + V_SYNC)};
	end

	// 16 to 235: what a sink takes an HDMI picture of this size to use.
	localparam BLACK = 8'd16;
	wire [7:0] level = fb_data[3] ? 8'd235 : 8'd201;
	reg  [7:0] r, g, b;
	always @(posedge clk_pix) begin
		if (!pic_d[1])
			{r, g, b} <= {BLACK, BLACK, BLACK};
		else if (fb_data == 4'b1000)      // the on-screen line
			{r, g, b} <= {BLACK, 8'd126, BLACK};
		else begin
			g <= fb_data[2] ? level : BLACK;
			r <= fb_data[1] ? level : BLACK;
			b <= fb_data[0] ? level : BLACK;
		end
	end

	// Both syncs are active low in this mode. Inside the packets they
	// travel as the low two bits of channel 0.
	wire [1:0] sync = {~vs_d[2], ~hs_d[2]};
	wire [9:0] t0, t1, t2;
	tmds_encoder #(.VGUARD(10'b1011001100)) e0 (
		.clk(clk_pix), .resetn(resetn), .de(de_d[2]), .vg(vgrd),
		.ig(1'b0), .is(ipkt | igrd),
		.n(igrd ? {2'b11, sync} : {nfst, hbit, sync}), .c(sync), .d(b), .q(t0));
	tmds_encoder #(.VGUARD(10'b0100110011)) e1 (
		.clk(clk_pix), .resetn(resetn), .de(de_d[2]), .vg(vgrd),
		.ig(igrd), .is(ipkt), .n(ev), .c({1'b0, ipre | vpre}), .d(g), .q(t1));
	tmds_encoder #(.VGUARD(10'b1011001100)) e2 (
		.clk(clk_pix), .resetn(resetn), .de(de_d[2]), .vg(vgrd),
		.ig(igrd), .is(ipkt), .n(od), .c({1'b0, ipre}), .d(r), .q(t2));

	wire [2:0] sd;
	wire       sc;
	tmds_ser s0 (.pclk(clk_pix), .fclk(clk_ser), .resetn(resetn), .d(t0), .q(sd[0]));
	tmds_ser s1 (.pclk(clk_pix), .fclk(clk_ser), .resetn(resetn), .d(t1), .q(sd[1]));
	tmds_ser s2 (.pclk(clk_pix), .fclk(clk_ser), .resetn(resetn), .d(t2), .q(sd[2]));
	tmds_ser s3 (.pclk(clk_pix), .fclk(clk_ser), .resetn(resetn), .d(10'b0000011111), .q(sc));

	TLVDS_OBUF o0 (.I(sd[0]), .O(tmds_d_p[0]), .OB(tmds_d_n[0]));
	TLVDS_OBUF o1 (.I(sd[1]), .O(tmds_d_p[1]), .OB(tmds_d_n[1]));
	TLVDS_OBUF o2 (.I(sd[2]), .O(tmds_d_p[2]), .OB(tmds_d_n[2]));
	TLVDS_OBUF oc (.I(sc),    .O(tmds_clk_p),  .OB(tmds_clk_n));
endmodule

// Ten bits out, bit 0 first.
module tmds_ser (
	input       pclk, fclk, resetn,
	input [9:0] d,
	output      q
);
	OSER10 ser (
		.D0(d[0]), .D1(d[1]), .D2(d[2]), .D3(d[3]), .D4(d[4]),
		.D5(d[5]), .D6(d[6]), .D7(d[7]), .D8(d[8]), .D9(d[9]),
		.PCLK(pclk), .FCLK(fclk), .RESET(~resetn), .Q(q)
	);
endmodule

// The encoder, in two stages: picture, else guard bands and packets,
// else control.
module tmds_encoder #(
	parameter [9:0] VGUARD = 10'b0
) (
	input            clk, resetn,
	input            de,         // picture
	input            vg,         // guard before the picture
	input            ig,         // guard around packets
	input            is,         // packet, four bits in n
	input      [3:0] n,
	input      [1:0] c,
	input      [7:0] d,
	output reg [9:0] q
);
	function [3:0] ones(input [7:0] x);
		ones = x[0] + x[1] + x[2] + x[3] + x[4] + x[5] + x[6] + x[7];
	endfunction

	wire use_xnor = (ones(d) > 4) || (ones(d) == 4 && d[0] == 1'b0);
	wire [8:0] m;
	assign m[0] = d[0];
	genvar i;
	generate for (i = 1; i < 8; i = i + 1) begin : chain
		assign m[i] = m[i-1] ^ d[i] ^ use_xnor;
	end endgenerate
	assign m[8] = ~use_xnor;

	reg [8:0] qm;
	reg       de1;
	reg [1:0] c1;
	reg       vg1, ig1, is1;
	reg [3:0] n1;
	always @(posedge clk) begin
		vg1 <= vg;
		ig1 <= ig;
		is1 <= is;
		n1  <= n;
		qm  <= m;
		de1 <= de;
		c1  <= c;
	end

	// ones minus zeros in the eight data bits, -8..8
	wire signed [5:0] diff = $signed({1'b0, ones(qm[7:0]), 1'b0}) - 6'sd8;
	reg  signed [5:0] disp;

	always @(posedge clk or negedge resetn) begin
		if (!resetn) begin
			q    <= 10'b1101010100;
			disp <= 6'sd0;
		end else if (!de1) begin
			disp <= 6'sd0;
			if (vg1)      q <= VGUARD;
			else if (ig1) q <= 10'b0100110011;
			else if (is1) case (n1)
				4'h0: q <= 10'b1010011100;
				4'h1: q <= 10'b1001100011;
				4'h2: q <= 10'b1011100100;
				4'h3: q <= 10'b1011100010;
				4'h4: q <= 10'b0101110001;
				4'h5: q <= 10'b0100011110;
				4'h6: q <= 10'b0110001110;
				4'h7: q <= 10'b0100111100;
				4'h8: q <= 10'b1011001100;
				4'h9: q <= 10'b0100111001;
				4'ha: q <= 10'b0110011100;
				4'hb: q <= 10'b1011000110;
				4'hc: q <= 10'b1010001110;
				4'hd: q <= 10'b1001110001;
				4'he: q <= 10'b0101100011;
				4'hf: q <= 10'b1011000011;
			endcase
			else case (c1)
				2'b00: q <= 10'b1101010100;
				2'b01: q <= 10'b0010101011;
				2'b10: q <= 10'b0101010100;
				2'b11: q <= 10'b1010101011;
			endcase
		end else if (disp == 0 || diff == 0) begin
			q    <= {~qm[8], qm[8], qm[8] ? qm[7:0] : ~qm[7:0]};
			disp <= qm[8] ? disp + diff : disp - diff;
		end else if ((disp > 0) == (diff > 0)) begin
			q    <= {1'b1, qm[8], ~qm[7:0]};
			disp <= disp - diff + (qm[8] ? 6'sd2 : 6'sd0);
		end else begin
			q    <= {1'b0, qm[8], qm[7:0]};
			disp <= disp + diff - (qm[8] ? 6'sd0 : 6'sd2);
		end
	end
endmodule

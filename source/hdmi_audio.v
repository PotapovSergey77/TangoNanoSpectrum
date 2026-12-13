// hdmi_audio.v
//
// Sound and the rest of what HDMI carries between the lines: two packets
// in every horizontal blanking, 64 clocks of it.
//
//   first   the sound samples that have come since the last line - one
//           or two, 48000 a second against 31250 lines
//   second  clock regeneration every 48 samples, the two InfoFrames once
//           a frame, otherwise nothing
//
// The sample clock is 27MHz * 2 / 1125, 48kHz exactly, so N and CTS are
// constants and the sink's clock can never drift from ours.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)

// One sample on request, in the machine's clock domain.
//
// Averaged over 512 clocks rather than picked off at one instant: the
// beeper is a square wave with edges anywhere, and sampling it raw folds
// its harmonics back into hearing. The sample period is about 594
// clocks, so the result stands still for 80 of them before the next
// request - and the request is also when the other side takes it.
module hdmi_sampler (
	input                    clk,      // 28.5MHz
	input                    resetn,
	input             [8:0]  mono,     // AY and beeper, unsigned
	input      signed [14:0] gs_l, gs_r,
	input                    req,      // toggles at 48kHz, other domain
	output reg signed [15:0] pcm_l,
	output reg signed [15:0] pcm_r
);
	reg [2:0]  req_s = 3'd0;
	reg [9:0]  n     = 10'h3ff;        // bit 9: done
	reg [17:0] acc   = 18'd0;
	reg signed [23:0] acc_l = 24'sd0, acc_r = 24'sd0;

	// The AY and beeper sit well off zero at rest, and how far depends on
	// what is playing. Follow it slowly - about 85ms - and take it out.
	reg  [26:0] dc  = 27'd0;
	wire [14:0] avg = acc[17:3];
	wire        go  = req_s[2] ^ req_s[1];

	// General Sound on top, half as loud at its loudest as the rest can
	// be. Together they can pass full scale; then it clips, not wraps.
	wire signed [17:0] ac   = $signed({3'b000, avg}) - $signed({3'b000, dc[26:12]});
	wire signed [17:0] mixl = ac + $signed(acc_l[23:9]);
	wire signed [17:0] mixr = ac + $signed(acc_r[23:9]);
	function signed [15:0] sat(input signed [17:0] x);
		sat = (x >  18'sd32767) ? 16'sh7fff :
		      (x < -18'sd32768) ? 16'sh8000 : x[15:0];
	endfunction

	always @(posedge clk or negedge resetn) begin
		if (!resetn) begin
			req_s <= 3'd0;
			n     <= 10'h3ff;
			acc   <= 18'd0;
			acc_l <= 24'sd0;
			acc_r <= 24'sd0;
			dc    <= 27'd0;
			pcm_l <= 16'sd0;
			pcm_r <= 16'sd0;
		end else begin
			req_s <= {req_s[1:0], req};
			if (go) begin
				n     <= 10'd0;
				acc   <= 18'd0;
				acc_l <= 24'sd0;
				acc_r <= 24'sd0;
			end else if (!n[9]) begin
				n     <= n + 10'd1;
				acc   <= acc + {9'd0, mono};
				acc_l <= acc_l + gs_l;
				acc_r <= acc_r + gs_r;
			end else if (!n[0]) begin
				n     <= 10'h3ff;
				pcm_l <= sat(mixl);
				pcm_r <= sat(mixr);
				dc    <= dc + {12'd0, avg} - {12'd0, dc[26:12]};
			end
		end
	end
endmodule

// The packets, one bit of header and two of each subpacket a clock.
module hdmi_packets (
	input                    clk,      // 27MHz
	input                    resetn,

	output reg               req,      // to hdmi_sampler
	input             [15:0] pcm_l, pcm_r,

	input                    load0,    // the clock before the first packet
	input                    load1,    // and before the second, 32 later
	input                    vid_info, // this line's second packet is the
	input                    aud_info, // video or the sound InfoFrame

	output                   hdr,
	output            [3:0]  even,     // subpackets 3..0
	output            [3:0]  odd
);
	// ---- samples, up to two a line
	reg  [10:0] frac = 11'd0;
	wire        tick = (frac >= 11'd1123);
	reg  [1:0]  have = 2'd0;
	reg  [31:0] s0 = 32'd0, s1 = 32'd0;   // right, left
	reg  [5:0]  acr_n   = 6'd0;
	reg         acr_due = 1'b1;
	wire        acr_go  = load1 && acr_due && !vid_info && !aud_info;

	always @(posedge clk or negedge resetn) begin
		if (!resetn) begin
			req     <= 1'b0;
			frac    <= 11'd0;
			have    <= 2'd0;
			s0      <= 32'd0;
			s1      <= 32'd0;
			acr_n   <= 6'd0;
			acr_due <= 1'b1;
		end else begin
			frac <= tick ? frac - 11'd1123 : frac + 11'd2;
			if (acr_go) acr_due <= 1'b0;
			if (load0)  have    <= 2'd0;
			if (tick) begin
				req <= ~req;
				if (load0 || have == 2'd0) begin
					s0   <= {pcm_r, pcm_l};
					have <= 2'd1;
				end else begin
					s1   <= {pcm_r, pcm_l};
					have <= 2'd2;
				end
				acr_n <= (acr_n == 6'd47) ? 6'd0 : acr_n + 6'd1;
				if (acr_n == 6'd47) acr_due <= 1'b1;
			end
		end
	end

	// ---- IEC 60958 frames. Channel status: consumer, PCM, copying
	// allowed, left or right, 48kHz, 16 bits.
	reg  [7:0] fr = 8'd0;              // of 192
	wire [7:0] fr1 = (fr == 8'd191) ? 8'd0 : fr + 8'd1;
	wire [7:0] fr2 = (fr1 == 8'd191) ? 8'd0 : fr1 + 8'd1;
	always @(posedge clk or negedge resetn)
		if (!resetn)                     fr <= 8'd0;
		else if (load0 && have == 2'd1)  fr <= fr1;
		else if (load0 && have == 2'd2)  fr <= fr2;

	function [55:0] sub_pcm(input [31:0] s, input [7:0] f);
		reg c, l, r;
		begin
			c = (f == 8'd2) || (f == 8'd25) || (f == 8'd33);
			l = c || (f == 8'd20);
			r = c || (f == 8'd21);
			sub_pcm = {^{r, s[31:16]}, r, 2'b00, ^{l, s[15:0]}, l, 2'b00,
			           s[31:16], 8'h00, s[15:0], 8'h00};
		end
	endfunction

	// ---- fixed contents. First byte in the low bits.
	localparam [19:0] N = 20'd6144, CTS = 20'd27000;
	localparam [55:0] ACR = {N[7:0], N[15:8], 4'd0, N[19:16],
	                         CTS[7:0], CTS[15:8], 4'd0, CTS[19:16], 8'h00};

	// RGB, 4:3, underscanned - every pixel to be shown - and mode 17,
	// 720x576p50. Range left at the default, which for this mode is 16
	// to 235, and hdmi_out.v keeps to it.
	localparam [23:0] AVI_H = 24'h0D0282;
	localparam [7:0]  AVI1 = 8'h12, AVI2 = 8'h18, AVI3 = 8'h00, AVI4 = 8'd17;
	localparam [7:0]  AVI0 = 8'h00 - (8'h0D + 8'h02 + 8'h82 + AVI1 + AVI2 + AVI3 + AVI4);
	localparam [55:0] AVI  = {16'h0000, AVI4, AVI3, AVI2, AVI1, AVI0};

	// Two channels, the rest as the samples themselves say.
	localparam [23:0] AUD_H = 24'h0A0184;
	localparam [7:0]  AUD1 = 8'h01;
	localparam [7:0]  AUD0 = 8'h00 - (8'h0A + 8'h01 + 8'h84 + AUD1);
	localparam [55:0] AUD  = {40'd0, AUD1, AUD0};

	// ---- out they go, the check byte worked out on the way
	function [7:0] bch(input [7:0] e, input d);
		bch = {1'b0, e[7:1]} ^ ((e[0] ^ d) ? 8'h83 : 8'h00);
	endfunction

	reg [4:0]  t = 5'd0;
	reg [23:0] h  = 24'd0;
	reg [55:0] p0 = 56'd0, p1 = 56'd0;
	reg [7:0]  eh = 8'd0, e0 = 8'd0, e1 = 8'd0;
	reg        all = 1'b0;             // all four subpackets are alike

	wire hdr_data = (t < 5'd24);
	wire sub_data = (t < 5'd28);
	wire [1:0] b0 = sub_data ? p0[1:0] : e0[1:0];
	wire [1:0] b1 = sub_data ? p1[1:0] : e1[1:0];
	assign hdr  = hdr_data ? h[0] : eh[0];
	assign even = {{2{all & b0[0]}}, all ? b0[0] : b1[0], b0[0]};
	assign odd  = {{2{all & b0[1]}}, all ? b0[1] : b1[1], b0[1]};

	always @(posedge clk) begin
		if (load0 || load1) begin
			t   <= 5'd0;
			h   <= 24'd0;
			p0  <= 56'd0;
			p1  <= 56'd0;
			eh  <= 8'd0;
			e0  <= 8'd0;
			e1  <= 8'd0;
			all <= 1'b0;
			if (load0) begin
				if (have != 2'd0) begin
					h  <= {2'b00, have[1] && fr1 == 8'd0, fr == 8'd0, 4'd0,
					       6'd0, have[1], 1'b1, 8'h02};
					p0 <= sub_pcm(s0, fr);
					if (have[1]) p1 <= sub_pcm(s1, fr1);
				end
			end else if (vid_info) begin
				h  <= AVI_H;
				p0 <= AVI;
			end else if (aud_info) begin
				h  <= AUD_H;
				p0 <= AUD;
			end else if (acr_due) begin
				h   <= 24'h000001;
				p0  <= ACR;
				all <= 1'b1;
			end
		end else begin
			t  <= t + 5'd1;
			h  <= {1'b0, h[23:1]};
			p0 <= {2'b00, p0[55:2]};
			p1 <= {2'b00, p1[55:2]};
			eh <= hdr_data ? bch(eh, h[0]) : {1'b0, eh[7:1]};
			e0 <= sub_data ? bch(bch(e0, p0[0]), p0[1]) : {2'b00, e0[7:2]};
			e1 <= sub_data ? bch(bch(e1, p1[0]), p1[1]) : {2'b00, e1[7:2]};
		end
	end
endmodule

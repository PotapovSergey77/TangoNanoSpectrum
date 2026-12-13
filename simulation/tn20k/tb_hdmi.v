// hdmi_out.v and hdmi_audio.v alone: a tone in, the stream through
// hdmi_sink.v, samples and packets to files. A few seconds a frame where
// the whole machine takes minutes.  run_hdmi.sh runs it.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
`timescale 1ns/1fs

module tb_hdmi;
	reg clk27 = 0, clk28 = 0, rst = 0, row4 = 0;
	always #(500.0/27.0) clk27 = ~clk27;
	always #(500.0/28.5) clk28 = ~clk28;
	initial #200 rst = 1;

	integer ms = 100, gl = 0, i;
	// 1kHz, 400 steps high in the middle of 0..511
	reg [8:0] mono = 9'd255;
	always #1000 mono <= 255.0 + 200.0 * $sin(6.283185307 * $realtime / 1.0e6);
	always #(20.48e6) row4 = ~row4;    // Pentagon's frame

	wire req; wire [15:0] pl, pr; wire [16:0] fa;
	hdmi_sampler smp (.clk(clk28), .resetn(rst), .mono(mono), .gs_l(15'sd0), .gs_r(15'sd0),
		.req(req), .pcm_l(pl), .pcm_r(pr));
	reg [3:0] fd; always @(posedge clk27) fd <= fa[3:0];
	hdmi_out dut (.clk_pix(clk27), .clk_ser(1'b0), .resetn(rst), .genlock(gl[0]), .row4(row4),
		.fb_addr(fa), .fb_data(fd), .snd_req(req), .snd_l(pl), .snd_r(pr),
		.tmds_clk_p(), .tmds_clk_n(), .tmds_d_p(), .tmds_d_n());

	wire de, hs, vs; wire [23:0] rgb;
	hdmi_sink sink (.clk(clk27), .t0(dut.t0), .t1(dut.t1), .t2(dut.t2), .de(de), .hs(hs), .vs(vs), .rgb(rgb));

	// The frame as the sink sees it
	integer x = 0, hl = 0, lines = 0, act = 0, w = 0, hb = 0, vb = 0, s0 = 0; reg h1 = 1, v1 = 1;
	always @(posedge clk27) if (sink.started) begin
		h1 <= hs; v1 <= vs; x = x + 1;
		if (de) w = w + 1;
		if (!hs) hl = hl + 1;
		if (h1 && !hs) begin
			if (lines > 0 && x != 864) hb = hb + 1;
			x = 0; lines = lines + 1;
			if (w != 0) begin act = act + 1; if (w != 720) vb = vb + 1; end
			w = 0;
		end
		if (!h1 && hs) begin if (hl != 64) hb = hb + 1; hl = 0; end
		if (v1 && !vs) begin
			$display("%7.3f ms: %0d lines, %0d of picture, %0d samples", $realtime / 1e6, lines, act, sink.samples - s0);
			lines = 0; act = 0; s0 = sink.samples;
		end
	end

	initial begin
		i = $value$plusargs("MS=%d", ms);
		i = $value$plusargs("GENLOCK=%d", gl);
		sink.pkt_f = $fopen("build/sim/packets.txt", "w");
		sink.pcm_f = $fopen("build/sim/pcm.txt", "w");
		#(ms * 1.0e6);
		$display("packets %0d: null %0d, ACR %0d (N %0d, CTS %0d), AVI %0d, audio info %0d, samples %0d",
			sink.packets, sink.nulls, sink.acrs, sink.n_val, sink.cts_val, sink.avis, sink.auds, sink.samples);
		$display("channel status L %h R %h", sink.csl[39:0], sink.csr[39:0]);
		$display("longest control %0d, hsync faults %0d, width faults %0d, ERRORS %0d", sink.longest, hb, vb, sink.errors);
		$finish;
	end
endmodule

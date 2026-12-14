// ts_fm.v
//
// The FM of Turbo Sound FM: what two YM2203s have besides their AYs, which
// are YM2149/ here as before. Three channels of four operators each.
//
// Both chips are one core with six channels, jt12 set up as it is for a
// YM2612 and clocked twice as fast; a channel then runs at exactly the rate
// it has in a YM2203. What the two do not share is spelled out in
// jt12_mmr.v. Only the first chip has its timers.
//
// The registers are the AY's two ports, numbers above $0F. Programs wait for
// the chip they write to, but two chips need no waiting between them and one
// core does, so writes queue here and go in at its own pace.
//
//   $FFFD  $Fx   bit 0 chip, 1: 0 to read its status at $FFFD, 2: 0 FM on
//          else  register number
//   $BFFD        data
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)

module ts_fm (
	input             clk,        // 28.5MHz
	input             reset_n,
	input             sel_wr,     // high for the whole of a write to $FFFD
	input             dat_wr,     //                              and $BFFD
	input      [7:0]  din,
	output            stat_rd,    // $FFFD reads the status
	output     [7:0]  stat,
	output reg signed [15:0] snd = 16'sd0
);
	reg        chip = 1'b0, nstat = 1'b1, off = 1'b1;
	reg  [7:0] num = 8'd0;
	reg        sel_d = 1'b0, dat_d = 1'b0;
	reg  [5:0] wp = 6'd0, rp = 6'd0;
	(* ram_style = "block", no_rw_check *)
	reg [16:0] q [0:63];
	reg [16:0] h = 17'd0;

	// What is worth queueing: key on and the mode register from either,
	// timers from the first, operators and channels. Not the prescaler.
	wire       fm_reg = (num >= 8'h30 && num < 8'hb4) || num == 8'h27 || num == 8'h28
	                 || (!chip && (num == 8'h24 || num == 8'h25 || num == 8'h26));
	wire       put = dat_wr & ~dat_d & fm_reg & (wp + 6'd1 != rp);

	// The core's own reset has to last more than one turn of it
	reg  [12:0] rst_cnt = 13'd0;
	wire        rst = ~rst_cnt[12];
	always @(posedge clk or negedge reset_n)
		if (!reset_n) rst_cnt <= 13'd0;
		else if (rst) rst_cnt <= rst_cnt + 13'd1;

	always @(posedge clk or negedge reset_n)
		if (!reset_n) begin
			chip <= 1'b0; nstat <= 1'b1; off <= 1'b1;
			num  <= 8'd0;
			sel_d <= 1'b0; dat_d <= 1'b0;
			wp   <= 6'd0;
		end else begin
			sel_d <= sel_wr;
			dat_d <= dat_wr;
			if (sel_wr && !sel_d) begin
				if (din[7:4] == 4'hf) {off, nstat, chip} <= din[2:0];
				else                  num <= din;
			end
			if (put) wp <= wp + 6'd1;
		end
	always @(posedge clk) if (put) q[wp] <= {chip, num, din};

	// 7MHz: 14 enables in every 57 clocks
	reg  [5:0] acc = 6'd0;
	reg        ce  = 1'b0;
	always @(posedge clk) begin
		ce  <= (acc >= 6'd43);
		acc <= (acc >= 6'd43) ? acc - 6'd43 : acc + 6'd14;
	end

	// Register number, data, and then one turn of the core, 144 enables,
	// and something over for it to have been taken in.
	reg  [1:0] st   = 2'd0;
	reg  [7:0] gap  = 8'd0;
	reg        wr   = 1'b0;
	reg  [1:0] ca   = 2'd0;
	reg  [7:0] cd   = 8'd0;
	// How many of each chip's are still in the queue, for its busy flag
	reg  [5:0] left0 = 6'd0, left1 = 6'd0;
	wire       take = (st == 2'd0) && (wp != rp) && !rst && (gap == 8'd0);
	always @(posedge clk or negedge reset_n)
		if (!reset_n) begin
			st <= 2'd0; gap <= 8'd0; wr <= 1'b0; rp <= 6'd0;
			left0 <= 6'd0; left1 <= 6'd0;
		end else begin
			wr <= 1'b0;
			if (ce && gap != 8'd0) gap <= gap - 8'd1;
			case (st)
				2'd0: if (take) begin
					st <= 2'd1;
					rp <= rp + 6'd1;
				end
				2'd1: begin            // h is valid
					wr <= 1'b1;
					// Key on has one register in the core, with the part in bit 2
					ca <= {h[16] & (h[15:8] != 8'h28), 1'b0};
					cd <= h[15:8];
					st <= 2'd2;
				end
				2'd2: begin
					wr  <= 1'b1;
					ca[0] <= 1'b1;
					cd  <= (h[15:8] == 8'h28) ? {h[7:4], 1'b0, h[16], h[1:0]} : h[7:0];
					gap <= 8'd160;
					st  <= 2'd3;
				end
				2'd3: if (gap == 8'd1 && ce) begin
					st <= 2'd0;
					if (h[16]) left1 <= left1 - 6'd1 + (put &  chip);
					else       left0 <= left0 - 6'd1 + (put & ~chip);
				end
			endcase
			if (put && !(st == 2'd3 && gap == 8'd1 && ce && h[16] == chip)) begin
				if (chip) left1 <= left1 + 6'd1;
				else      left0 <= left0 + 6'd1;
			end
		end
	always @(posedge clk) if (take) h <= q[rp];

	wire [7:0] core_q;
	wire signed [15:0] core_snd;
	jt12_top #(.use_lfo(0), .use_ssg(0), .num_ch(6), .use_pcm(0), .use_adpcm(0), .mask_div(1)) core (
		.rst(rst), .clk(clk), .cen(ce),
		.din(cd), .addr(ca), .cs_n(1'b0), .wr_n(~wr),
		.dout(core_q), .irq_n(),
		.en_hifi_pcm(1'b0), .ch_enable(6'd0), .debug_bus(8'd0), .debug_view(),
		.adpcma_addr(), .adpcma_bank(), .adpcma_roe_n(), .adpcma_data(8'd0),
		.adpcmb_addr(), .adpcmb_roe_n(), .adpcmb_data(8'd0),
		.IOA_in(8'd0), .IOB_in(8'd0), .IOA_out(), .IOB_out(), .IOA_oe(), .IOB_oe(),
		.psg_A(), .psg_B(), .psg_C(), .psg_snd(),
		.adpcmA_l(), .adpcmA_r(), .adpcmB_l(), .adpcmB_r(),
		.fm_snd_left(core_snd), .fm_snd_right(), .snd_left(), .snd_right(), .snd_sample());

	assign stat_rd = ~nstat;
	assign stat    = chip ? {left1 != 6'd0, 7'd0}
	                      : {left0 != 6'd0, 5'd0, core_q[1:0]};

	// 5/32: a chord on one chip is then as loud as the same on an AY
	always @(posedge clk)
		snd <= off ? 16'sd0 : (core_snd >>> 3) + (core_snd >>> 5);
endmodule

// midi_voices.v
//
// The part of the MIDI synthesizer that has to be quick: 32 voices, each a
// sample played at any speed, looped or not, with a resonant low-pass filter
// and a volume for each ear. 31987 samples a second, 891 clocks each.
//
// What a voice plays is in eight words the firmware writes:
//
//   0  bit 31 playing, 30 looped, 29 changed for every new note;
//      21:0 the first sample, all addresses in 16-bit words of the flash
//   1  loop start        2  loop end, or the end
//   3  speed, 16 bits after the point
//   4  volume, right and left, 14 bits in each half. Approached, not jumped
//      to: a sixteenth of the way each sample
//   5  filter, 15:0 2sin(pi f/fs) with 16 bits after the point, 30:16 1/Q
//      with 14, bit 31 no filter
//
// Samples come a block of 16 at a time into 32 words for each voice. A block
// takes 5.4us and the next may not be wanted for a dozen samples, so voices
// wait for the flash when they must, and a few finished samples are kept
// ready to cover it.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)

module midi_voices (
	input             clk,
	input             reset_n,

	input             p_we,       // a word of a voice
	input      [7:0]  p_addr,     // voice, word
	input      [31:0] p_data,
	output reg [31:0] ended = 32'd0,   // played to its end, not looped

	output reg        f_req  = 1'b0,   // a block, please; until f_ack
	output reg [21:0] f_addr = 22'd0,
	input             f_ack,
	input             f_valid,
	input      [15:0] f_data,

	output reg signed [15:0] left  = 16'sd0,
	output reg signed [15:0] right = 16'sd0
);
	// ---- what the firmware wrote
	reg  [31:0] par [0:255];
	reg  [31:0] pq = 32'd0;
	reg  [4:0]  v  = 5'd0;
	reg  [2:0]  pw = 3'd0;
	always @(posedge clk) begin
		if (p_we) par[p_addr] <= p_data;
		pq <= par[{v, pw}];
	end

	// ---- where each voice has got to, and which blocks it holds
	(* ram_style = "block", no_rw_check *)
	reg  [75:0] was [0:31];       // two blocks, valid and number, even and odd;
	reg  [75:0] wq = 76'd0;       // sample, 16 bits after the point
	reg  [31:0] gen = 32'd0;
	reg  [15:0] buff [0:1023];
	reg  [15:0] bq = 16'd0;
	reg  [4:0]  ba = 5'd0;
	reg  [3:0]  fill = 4'd0;
	always @(posedge clk) begin
		if (f_valid) buff[{v, f_addr[4], fill}] <= f_data;
		bq <= buff[{v, ba}];
	end

	// ---- front: find the two samples a voice stands between
	localparam IDLE = 4'd0, HEAD = 4'd1, W1 = 4'd2, W2 = 4'd3, W3 = 4'd4, LOOK0 = 4'd5,
	           LOOK1 = 4'd6, GET0 = 4'd7, GET1 = 4'd8, HAND = 4'd9, WRAP = 4'd10, SAVE = 4'd11,
	           FETCH = 4'd12, FETCHED = 4'd13, NEXT = 4'd14;
	reg  [3:0]  st = IDLE, back = IDLE;
	reg         loop = 1'b0, fresh = 1'b0, wrapped = 1'b0;
	reg  [37:0] pos = 38'd0;
	reg  [21:0] ls = 22'd0, le = 22'd0;
	reg  [20:0] inc = 21'd0;
	reg  [18:0] t0 = 19'd0, t1 = 19'd0;
	reg  [15:0] s0 = 16'd0;
	wire [21:0] here = pos[37:16];
	wire [21:0] then = here + 22'd1;
	wire [21:0] seek = (st == LOOK1) ? then : here;
	wire        have = (seek[4] ? t1 : t0) == {1'b1, seek[21:4]};
	// A round that comes after a sample went out late steps twice as far,
	// so the music keeps the time and the pitch it should have
	reg         dbl = 1'b0;
	wire [37:0] far  = pos + (dbl ? {16'd0, inc, 1'b0} : {17'd0, inc});
	wire        past = (pos[37:16] >= le);
	wire        dsp_ready;
	reg         dsp_go = 1'b0;
	reg  [4:0]  dv = 5'd0;
	reg         dfresh = 1'b0;
	reg  signed [15:0] d0 = 16'sd0, d1 = 16'sd0;
	reg  [15:0] dfrac = 16'd0;
	reg  [31:0] dvol = 32'd0, dflt = 32'd0;
	reg  [31:0] vol = 32'd0;
	reg         round_done = 1'b0;
	wire        room;             // for another finished sample

	always @(posedge clk or negedge reset_n)
		if (!reset_n) begin
			st <= IDLE; v <= 5'd0; pw <= 3'd0; gen <= 32'd0; ended <= 32'd0;
			f_req <= 1'b0; dsp_go <= 1'b0; round_done <= 1'b0; fill <= 4'd0;
		end else begin
			dsp_go     <= 1'b0;
			round_done <= 1'b0;
			case (st)
				IDLE: if (room) begin
					pw <= 3'd1;                // word 0 is on its way
					st <= HEAD;
				end
				HEAD: begin                   // pq = word 0
					loop  <= pq[30];
					fresh <= (pq[29] != gen[v]);
					{t1, t0, pos} <= wq;
					if (pq[29] != gen[v]) begin
						pos <= {pq[21:0], 16'd0};
						t0  <= 19'd0;
						t1  <= 19'd0;
					end
					pw <= 3'd2;
					if (!pq[31]) begin
						st <= NEXT;
						pw <= 3'd0;
					end else begin
						st       <= W1;
						gen[v]   <= pq[29];
						if (pq[29] != gen[v]) ended[v] <= 1'b0;
					end
				end
				W1: begin ls <= pq[21:0]; pw <= 3'd3; st <= W2; end
				W2: begin le <= pq[21:0]; pw <= 3'd4; st <= W3; end
				W3: begin inc <= pq[20:0]; pw <= 3'd5; st <= ended[v] ? NEXT : LOOK0; if (ended[v]) pw <= 3'd0; end
				LOOK0: begin
					vol <= (pw == 3'd5) ? pq : vol;
					pw  <= 3'd6;
					ba  <= here[4:0];
					if (pw == 3'd5) dflt <= dflt;
					if (have) st <= LOOK1;
					else begin back <= LOOK0; st <= FETCH; f_addr <= {seek[21:4], 4'd0}; f_req <= 1'b1; end
				end
				LOOK1: begin
					ba  <= then[4:0];
					if (have) st <= GET0;
					else begin back <= LOOK0; st <= FETCH; f_addr <= {seek[21:4], 4'd0}; f_req <= 1'b1; end
				end
				GET0: begin s0 <= bq; pw <= 3'd5; st <= GET1; end
				GET1: st <= HAND;              // bq = the second one now; stays
				HAND: if (dsp_ready && !dsp_go) begin
					dsp_go <= 1'b1;            // pq = word 5
					dv     <= v;
					dfresh <= fresh;
					d0     <= s0;
					d1     <= bq;
					dfrac  <= pos[15:0];
					dvol   <= vol;
					dflt   <= pq;
					pos    <= far;
					st     <= WRAP;
				end
				WRAP: begin
					if (past && loop) pos[37:16] <= pos[37:16] - le + ls;
					else if (past)    ended[v] <= 1'b1;
					st <= SAVE;
				end
				SAVE: begin pw <= 3'd0; st <= NEXT; end
				FETCH: if (f_ack) begin f_req <= 1'b0; fill <= 4'd0; st <= FETCHED; end
				FETCHED: if (f_valid) begin
					fill <= fill + 4'd1;
					if (fill == 4'd15) begin
						if (f_addr[4]) t1 <= {1'b1, f_addr[21:4]};
						else           t0 <= {1'b1, f_addr[21:4]};
						st <= back;
					end
				end
				NEXT: begin
					v  <= v + 5'd1;
					pw <= 3'd0;
					if (v == 5'd31) round_done <= 1'b1;
					st <= (v == 5'd31) ? 4'd15 : IDLE;
				end
				default: if (dsp_ready && !dsp_go) st <= IDLE;   // the last one's sound is in
			endcase
		end
	always @(posedge clk) begin
		if (st == SAVE) was[v] <= {t1, t0, pos};
		wq <= was[v];
	end

	// ---- back: one multiplier, interpolation, filter, volumes.
	//   s     = d0 + (d1 - d0) * frac
	//   low  += f * band
	//   high  = s - low - q * band
	//   band += f * high
	(* ram_style = "block", no_rw_check *)
	reg  [35:0] fst [0:63];       // low and volume left; band and volume right
	reg  [35:0] fq = 36'd0;
	reg  [5:0]  fa = 6'd0;
	reg         fw = 1'b0;
	reg  [5:0]  fwa = 6'd0;
	reg  [35:0] fwd = 36'd0;
	always @(posedge clk) begin
		if (fw) fst[fwa] <= fwd;
		fq <= fst[fa];
	end
	function signed [21:0] sat22(input signed [23:0] x);
		sat22 = (x >  24'sd2097151) ? 22'sh1fffff :
		        (x < -24'sd2097152) ? 22'sh200000 : x[21:0];
	endfunction
	function [13:0] near(input [13:0] now, input [13:0] want);
		reg signed [14:0] far_, step;
		begin
			far_ = $signed({1'b0, want}) - $signed({1'b0, now});
			step = (far_ + (far_[14] ? 15'sd0 : 15'sd15)) >>> 4;
			near = now + step[13:0];
		end
	endfunction

	reg  [4:0]  dc = 5'd31;
	assign dsp_ready = (dc == 5'd31);
	reg  signed [17:0] ma = 18'sd0, mb = 18'sd0;
	reg  signed [35:0] mp = 36'sd0;
	always @(posedge clk) mp <= ma * mb;
	reg  signed [21:0] low = 22'sd0, band = 22'sd0;   // samples, 4 bits after the point
	reg  signed [21:0] s = 22'sd0;
	reg  signed [23:0] high = 24'sd0;
	reg  [13:0] vl = 14'd0, vr = 14'd0;
	reg  signed [21:0] al = 22'sd0, ar = 22'sd0;
	wire        flat = dflt[31];
	wire signed [21:0] mp22 = mp[33:12];               // 18.0 * 0.16, to 4 after the point
	wire signed [21:0] hsat = sat22(high);
	wire signed [21:0] out  = flat ? s : low;
	always @(posedge clk or negedge reset_n)
		if (!reset_n) dc <= 5'd31;
		else if (dsp_go) dc <= 5'd0;
		else if (dc != 5'd31) dc <= (dc == 5'd16) ? 5'd31 : dc + 5'd1;
	always @(posedge clk) begin
		fw <= 1'b0;
		if (dsp_go) fa <= {dv, 1'b0};
		case (dc)
			5'd0: begin
				fa <= {dv, 1'b1};
				// 17 bits of difference, 17 of fraction
				ma <= $signed({d1[15], d1[15], d1}) - $signed({d0[15], d0[15], d0});
				mb <= {2'b00, dfrac};
			end
			5'd1: begin
				low <= dfresh ? 22'sd0 : fq[21:0];
				vl  <= dfresh ? 14'd0  : fq[35:22];
			end
			5'd2: begin
				s    <= $signed({{2{d0[15]}}, d0, 4'd0}) + $signed(mp[33:12]);
				band <= dfresh ? 22'sd0 : fq[21:0];
				vr   <= dfresh ? 14'd0  : fq[35:22];
			end
			5'd3: begin ma <= band[21:4]; mb <= {2'b00, dflt[15:0]}; end   // f
			5'd4: mb <= {3'b000, dflt[30:16]};                             // q, 14 after the point
			5'd5: low <= sat22({{2{low[21]}}, low} + {{2{mp22[21]}}, mp22});
			5'd6: high <= {{2{s[21]}}, s} - {{2{low[21]}}, low} - {{2{mp[31]}}, mp[31:10]};
			5'd7: begin
				ma <= hsat[21:4];
				mb <= {2'b00, dflt[15:0]};
				vl <= near(vl, dvol[13:0]);
				vr <= near(vr, dvol[29:16]);
			end
			5'd8: begin ma <= out[21:4]; mb <= {4'd0, vl}; end
			5'd9: begin
				band <= sat22({{2{band[21]}}, band} + {{2{mp22[21]}}, mp22});
				mb   <= {4'd0, vr};
			end
			5'd10: begin
				al  <= al + $signed({{4{mp[31]}}, mp[31:14]});
				fw  <= 1'b1;
				fwa <= {dv, 1'b0};
				fwd <= {vl, flat ? s : low};
			end
			5'd11: begin
				ar  <= ar + $signed({{4{mp[31]}}, mp[31:14]});
				fw  <= 1'b1;
				fwa <= {dv, 1'b1};
				fwd <= {vr, flat ? 22'sd0 : band};
			end
			default: ;
		endcase
		if (st == 4'd15 && dsp_ready && !dsp_go) begin
			al <= 22'sd0;
			ar <= 22'sd0;
		end
	end

	// ---- finished samples, up to eight, out at a steady rate. When none
	// is ready the last one is said again, and that is owed: a later round
	// makes up for it, see dbl. Without that the music was slowed down,
	// pitch and tempo both, whenever the voices were waiting on the flash.
	reg  [31:0] q [0:15];
	reg  [3:0]  qw = 4'd0, qr = 4'd0;
	reg  [3:0]  owe = 4'd0;
	wire        commit = (st == 4'd15 && dsp_ready && !dsp_go);
	wire        miss   = (tick == 10'd0 && qw == qr);
	reg  [9:0]  tick = 10'd0;
	assign room = (v != 5'd0) || (qw - qr < 4'd8);
	function signed [15:0] sat16(input signed [21:0] x);
		sat16 = (x >  22'sd32767) ? 16'sh7fff :
		        (x < -22'sd32768) ? 16'sh8000 : x[15:0];
	endfunction
	always @(posedge clk or negedge reset_n)
		if (!reset_n) begin
			qw <= 4'd0; qr <= 4'd0; tick <= 10'd0;
			left <= 16'sd0; right <= 16'sd0;
			owe <= 4'd0; dbl <= 1'b0;
		end else begin
			if (commit) begin
				qw  <= qw + 4'd1;
				dbl <= (owe != 4'd0);
			end
			owe <= owe + {3'd0, miss && owe != 4'd15} - {3'd0, commit && owe != 4'd0};
			tick <= (tick == 10'd890) ? 10'd0 : tick + 10'd1;
			if (tick == 10'd0 && qw != qr) begin
				{right, left} <= q[qr];
				qr <= qr + 4'd1;
			end
		end
	always @(posedge clk)
		if (commit) q[qw] <= {sat16(ar), sat16(al)};
endmodule

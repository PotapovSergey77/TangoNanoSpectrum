// saa1099.v
//
// Philips SAA1099: six tone channels with a volume for each ear, two noise
// generators and two envelopes. Written from the data sheet; where that is
// silent, as the emulators SAASound and MAME have it.
//
// The register file is write only. a0 is the Spectrum's A8: 1 latches the
// register number, 0 writes the register.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)

module saa1099 (
	input             clk,        // 28.5MHz
	input             reset_n,
	input             run,        // 0: the chip's clock is stopped
	input             wr,         // high for the whole of a write to it
	input             a0,
	input      [7:0]  din,
	output reg [11:0] left  = 12'd0,    // unsigned, 2880 at the most
	output reg [11:0] right = 12'd0
);
	// ---- registers
	reg  [4:0] addr = 5'd0;
	reg  [7:0] vol  [0:5];
	reg  [7:0] freq [0:5];
	reg  [2:0] oct  [0:5];
	reg  [5:0] tone_en = 6'd0, noise_en = 6'd0;
	reg  [1:0] nclk [0:1];
	reg  [7:0] env  [0:1];
	reg        on = 1'b0, halt = 1'b0;

	// Writes once each, as they begin. The envelopes want to know of them:
	// the register number going in is their external clock.
	reg        wr_d = 1'b0;
	reg  [1:0] env_sel = 2'b00, env_new = 2'b00;
	wire       go = wr & ~wr_d;
	integer i;
	always @(posedge clk or negedge reset_n)
		if (!reset_n) begin
			addr <= 5'd0;
			for (i = 0; i < 6; i = i + 1) begin
				vol[i]  <= 8'd0;
				freq[i] <= 8'd0;
				oct[i]  <= 3'd0;
			end
			nclk[0] <= 2'd0; nclk[1] <= 2'd0;
			env[0]  <= 8'd0; env[1]  <= 8'd0;
			tone_en <= 6'd0; noise_en <= 6'd0;
			on      <= 1'b0; halt     <= 1'b0;
			wr_d    <= 1'b0;
			env_sel <= 2'b00; env_new <= 2'b00;
		end else begin
			wr_d    <= wr;
			env_sel <= 2'b00;
			env_new <= 2'b00;
			if (go && a0) begin
				addr       <= din[4:0];
				env_sel[0] <= (din[4:0] == 5'h18);
				env_sel[1] <= (din[4:0] == 5'h19);
			end
			if (go && !a0) case (addr)
				5'h00, 5'h01, 5'h02, 5'h03, 5'h04, 5'h05: vol[addr[2:0]]  <= din;
				5'h08, 5'h09, 5'h0a, 5'h0b, 5'h0c, 5'h0d: freq[addr[2:0]] <= din;
				5'h10: begin oct[0] <= din[2:0]; oct[1] <= din[6:4]; end
				5'h11: begin oct[2] <= din[2:0]; oct[3] <= din[6:4]; end
				5'h12: begin oct[4] <= din[2:0]; oct[5] <= din[6:4]; end
				5'h14: tone_en  <= din[5:0];
				5'h15: noise_en <= din[5:0];
				5'h16: begin nclk[0] <= din[1:0]; nclk[1] <= din[5:4]; end
				5'h18: begin env[0] <= din; env_new[0] <= 1'b1; end
				5'h19: begin env[1] <= din; env_new[1] <= 1'b1; end
				5'h1c: {halt, on} <= din[1:0];
				default: ;
			endcase
		end

	// ---- 8MHz: 16 enables in every 57 clocks, and a count of them
	reg  [5:0] acc = 6'd0;
	reg        ce  = 1'b0;
	reg  [9:0] div = 10'd0;
	always @(posedge clk) begin
		ce  <= run && (acc >= 6'd41);
		acc <= (acc >= 6'd41) ? acc - 6'd41 : acc + 6'd16;
		if (ce) div <= div + 10'd1;
	end
	// Carries out of the low bits: step[n] comes every 2^(n+1) of 8MHz
	wire [9:0] step;
	genvar g;
	generate
		for (g = 0; g < 10; g = g + 1) begin : carries
			assign step[g] = ce & (&div[g:0]);
		end
	endgenerate

	// ---- tones. Half a period is 511-freq steps of 2^(8-oct) clocks.
	reg  [8:0] cnt [0:5];
	reg  [5:0] tone = 6'd0;
	reg  [5:0] half = 6'd0;            // half a period has ended
	integer t;
	always @(posedge clk)
		for (t = 0; t < 6; t = t + 1) begin
			half[t] <= 1'b0;
			if (!reset_n || halt) begin
				cnt[t]  <= 9'd510 - {1'b0, freq[t]};
				tone[t] <= 1'b0;
			end else if (step[3'd7 - oct[t]]) begin
				if (cnt[t] == 9'd0) begin
					cnt[t]  <= 9'd510 - {1'b0, freq[t]};
					tone[t] <= ~tone[t];
					half[t] <= 1'b1;
				end else
					cnt[t]  <= cnt[t] - 9'd1;
			end
		end

	// ---- noise: 31.25, 15.6 or 7.8kHz, or with tone 0 or 3
	reg [17:0] rnd0 = 18'd0, rnd1 = 18'd0;
	wire nstep0 = (nclk[0] == 2'd3) ? half[0] : step[4'd7 + nclk[0]];
	wire nstep1 = (nclk[1] == 2'd3) ? half[3] : step[4'd7 + nclk[1]];
	always @(posedge clk) if (!halt) begin
		if (nstep0) rnd0 <= {rnd0[16:0], ~(rnd0[17] ^ rnd0[10])};
		if (nstep1) rnd1 <= {rnd1[16:0], ~(rnd1[17] ^ rnd1[10])};
	end

	// ---- envelopes, on channels 2 and 5
	wire [3:0] el0, er0, el1, er1;
	saa1099_env e0 (.clk(clk), .off(!reset_n | halt | ~env[0][7]), .d(env[0]),
		.fresh(env_new[0]), .tick_int(half[1]), .tick_ext(env_sel[0]), .l(el0), .r(er0));
	saa1099_env e1 (.clk(clk), .off(!reset_n | halt | ~env[1][7]), .d(env[1]),
		.fresh(env_new[1]), .tick_int(half[4]), .tick_ext(env_sel[1]), .l(el1), .r(er1));

	// ---- mixer: the channels in turn through one pair of multipliers.
	// A channel is at nothing, half or full. Tone and noise together give
	// half where both are high. An envelope turns the three round, which
	// is also what lets one be heard with neither tone nor noise.
	reg  [2:0] ch = 3'd0;
	wire       noise = (ch >= 3'd3) ? rnd1[17] : rnd0[17];
	wire       enved = (ch == 3'd2) ? env[0][7] : (ch == 3'd5) ? env[1][7] : 1'b0;
	reg  [1:0] lev;
	always @* begin
		case ({noise_en[ch], tone_en[ch]})
			2'b00: lev = 2'd0;
			2'b01: lev = {tone[ch], 1'b0};
			2'b10: lev = {noise, 1'b0};
			2'b11: lev = tone[ch] ? (noise ? 2'd1 : 2'd2) : 2'd0;
		endcase
		if (enved) lev = 2'd2 - lev;
	end

	reg  [3:0] vl = 4'd0, vr = 4'd0;
	reg  [4:0] ml = 5'd0, mr = 5'd0;
	reg  [1:0] lv = 2'd0;
	reg        first = 1'b0, first2 = 1'b0;
	reg  [9:0] pl = 10'd0, pr = 10'd0;
	reg [11:0] sl = 12'd0, sr = 12'd0;
	wire [8:0] xl = vl * ml;
	wire [8:0] xr = vr * mr;
	always @(posedge clk) begin
		ch    <= (ch == 3'd5) ? 3'd0 : ch + 3'd1;
		first <= (ch == 3'd0);
		lv    <= lev;
		vl    <= {vol[ch][3:1], vol[ch][0] & ~enved};
		vr    <= {vol[ch][7:5], vol[ch][4] & ~enved};
		ml    <= !enved ? 5'd16 : {1'b0, ch[0] ? el1 : el0};
		mr    <= !enved ? 5'd16 : {1'b0, ch[0] ? er1 : er0};

		first2 <= first;
		pl     <= lv[1] ? {xl, 1'b0} : lv[0] ? {1'b0, xl} : 10'd0;
		pr     <= lv[1] ? {xr, 1'b0} : lv[0] ? {1'b0, xr} : 10'd0;

		sl <= first2 ? {2'b00, pl} : sl + pl;
		sr <= first2 ? {2'b00, pr} : sr + pr;
		if (first2) begin
			left  <= on ? sl : 12'd0;
			right <= on ? sr : 12'd0;
		end
	end
endmodule

// One envelope. What bits 5, 3-1 and 0 say is taken up only where the
// figure running now comes to its end; bits 7 and 4 act at once.
module saa1099_env (
	input            clk,
	input            off,
	input      [7:0] d,
	input            fresh,           // d has been written
	input            tick_int, tick_ext,
	output     [3:0] l, r
);
	reg  [2:0] shape = 3'd0;
	reg        turn  = 1'b0;          // right is left upside down
	reg        ext   = 1'b0;
	reg        wait_new = 1'b0;
	reg        fall  = 1'b0;          // second half of a triangle
	reg        done  = 1'b0;          // a single figure is over
	reg  [3:0] pos   = 4'd0;

	wire       coarse = d[4];         // 3 bits instead of 4
	wire       last   = (pos[3:1] == 3'd7) && (pos[0] || coarse);
	wire       mount    = (shape[2:1] == 2'b10);
	wire       tick   = ext ? tick_ext : tick_int;
	always @(posedge clk)
		if (off) begin
			{ext, shape, turn} <= {d[5], d[3:1], d[0]};
			wait_new <= 1'b0;
			fall     <= 1'b0;
			done     <= 1'b0;
			pos      <= 4'd0;
		end else begin
			if (fresh) wait_new <= 1'b1;
			if (tick) begin
				if (!last && !done)
					pos <= pos + (coarse ? 4'd2 : 4'd1);
				else if (mount && !fall && !done) begin
					fall <= 1'b1;
					pos  <= 4'd0;
				end else if (wait_new) begin
					{ext, shape, turn} <= {d[5], d[3:1], d[0]};
					wait_new <= fresh;
					fall     <= 1'b0;
					done     <= 1'b0;
					pos      <= 4'd0;
				end else if (shape[0]) begin
					fall <= 1'b0;
					pos  <= 4'd0;
				end else
					done <= 1'b1;
			end
		end

	//  0 nothing  1 full    2 decay, once     3 decay
	//             4 triangle, once   5 triangle   6 attack, once   7 attack
	reg [3:0] v;
	always @* begin
		case (shape)
			3'd0:       v = 4'd0;
			3'd1:       v = 4'd15;
			3'd2, 3'd3: v = ~pos;
			3'd4, 3'd5: v = fall ? ~pos : pos;
			default:    v = pos;
		endcase
		if (done) v = 4'd0;
	end
	wire [3:0] top = {3'b111, ~coarse};
	assign l = v & top;
	assign r = turn ? top - l : l;
endmodule

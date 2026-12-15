// midi_synth.v
//
// General MIDI with no chip outside: what would go down the 128's MIDI
// line is listened to here, and played with the instruments of a SoundFont
// kept in the board's flash, see tools/midibank.py. A small RISC-V does the
// thinking, firmware.c, and midi_voices.v makes the sound.
//
//   $000000  8K of memory, the program at the bottom
//   $400000  the ports, as firmware.c names them
//   $600000  the voices' words
//   $800000  the flash, all of it, to read; the processor waits
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)

module midi_synth #(
	parameter FIRMWARE = "source/midi/firmware.hex"
) (
	input             clk,        // 28.5MHz
	input             reset_n,    // and the flash is ours
	input             rx,         // 31250 baud, resting high

	output            f_cs,
	output            f_sck,
	output     [1:0]  f_o,        // SO, SI
	output            f_oe_si,
	output            f_oe_so,
	input      [1:0]  f_i,

	output reg        say = 1'b1, // a line for the firmware to report on
	output signed [15:0] left,
	output signed [15:0] right
);
	// ---- the line: 912 clocks a bit, looked at in the middle
	reg  [2:0]  rs = 3'b111;
	reg  [9:0]  bt = 10'd0;
	reg  [3:0]  bn = 4'd0;        // 0 waiting, 10 to 1 bits to go
	reg  [7:0]  bs = 8'd0;
	reg         hi = 1'b0;        // been high since, so low is a start
	reg  [7:0]  rq [0:63];
	reg  [5:0]  rw = 6'd0, rr = 6'd0;
	reg         got = 1'b0;
	wire        rx_take;
	always @(posedge clk or negedge reset_n)
		if (!reset_n) begin
			rs <= 3'b111; bt <= 10'd0; bn <= 4'd0; hi <= 1'b0;
			rw <= 6'd0; rr <= 6'd0; got <= 1'b0;
		end else begin
			rs  <= {rs[1:0], rx};
			got <= 1'b0;
			if (bn == 4'd0) begin
				bt <= 10'd455;
				hi <= rs[2];
				if (hi && !rs[2]) bn <= 4'd10;
			end else if (bt != 10'd0) bt <= bt - 10'd1;
			else begin
				bt <= 10'd911;
				bn <= bn - 4'd1;
				if (bn == 4'd10) begin if (rs[2]) bn <= 4'd0; end     // not a start
				else if (bn != 4'd1) bs <= {rs[2], bs[7:1]};
				else begin got <= rs[2]; hi <= rs[2]; end             // the stop bit
			end
			if (got) rw <= rw + 6'd1;
			if (rx_take && rr != rw) rr <= rr + 6'd1;
		end
	// Read straight from the queue, in the same clock as the count it goes
	// with. A copy a clock late once said a byte had come while still
	// showing an old one, and the new byte was lost: about one in fifty.
	always @(posedge clk) if (got) rq[rw] <= bs;

	// ---- 4ms
	reg  [16:0] tc = 17'd0;
	reg  [7:0]  ticks = 8'd0;
	always @(posedge clk) begin
		tc <= (tc == 17'd113999) ? 17'd0 : tc + 17'd1;
		if (tc == 17'd0) ticks <= ticks + 8'd1;
	end

	// ---- processor
	wire [31:0] ca, cw;
	wire [3:0]  cm;
	wire        crd;
	reg  [31:0] cr;
	reg         cbusy = 1'b0;
	FemtoRV32 #(.RESET_ADDR(32'd0), .ADDR_WIDTH(24)) cpu (
		.clk(clk), .reset(reset_n),
		.mem_addr(ca), .mem_wdata(cw), .mem_wmask(cm),
		.mem_rdata(cr), .mem_rstrb(crd), .mem_rbusy(cbusy), .mem_wbusy(1'b0));

	reg  [31:0] ram [0:2047];
	initial $readmemh(FIRMWARE, ram);
	wire        in_ram = (ca[23:22] == 2'b00);
	wire        in_io  = (ca[23:21] == 3'b010);
	wire        in_vox = (ca[23:21] == 3'b011);
	reg  [31:0] mq = 32'd0;
	always @(posedge clk) begin
		if (cm[0] && in_ram) ram[ca[12:2]][7:0]   <= cw[7:0];
		if (cm[1] && in_ram) ram[ca[12:2]][15:8]  <= cw[15:8];
		if (cm[2] && in_ram) ram[ca[12:2]][23:16] <= cw[23:16];
		if (cm[3] && in_ram) ram[ca[12:2]][31:24] <= cw[31:24];
		if (crd) mq <= ram[ca[12:2]];
	end

	reg  signed [17:0] fa = 18'sd0, fb = 18'sd0;
	wire signed [35:0] fp = fa * fb;
	always @(posedge clk) begin
		if (in_io && cm[0] && ca[4:2] == 3'd2) fa <= cw[17:0];
		if (in_io && cm[0] && ca[4:2] == 3'd3) fb <= cw[17:0];
	end
	reg         late = 1'b0;
	always @(posedge clk) if (in_io && cm[0] && ca[4:2] == 3'd5) late <= cw[0];
	always @(posedge clk) if (in_io && cm[0] && ca[4:2] == 3'd6) say <= cw[0];
	assign rx_take = in_io && cm[0] && (ca[4:2] == 3'd0);

	wire [31:0] ended;
	reg  [31:0] io = 32'd0, fw = 32'd0;
	reg  [1:0]  from = 2'd0;
	always @(posedge clk) if (crd) begin
		from <= ca[23] ? 2'd2 : ca[22] ? 2'd1 : 2'd0;
		case (ca[4:2])
			3'd0:    io <= {23'd0, rr != rw, rq[rr]};
			3'd1:    io <= {24'd0, ticks};
			3'd2:    io <= fp[31:0];
			3'd3:    io <= {{12{fp[35]}}, fp[35:16]};
			default: io <= ended;
		endcase
	end
	always @* case (from)
		2'd0:    cr = mq;
		2'd1:    cr = io;
		default: cr = fw;
	endcase

	// ---- the flash: the processor's two words first, then a voice's 16
	wire        v_req, v_ack, d_busy, d_valid;
	wire [21:0] v_addr;
	wire [15:0] d_data;
	reg         want = 1'b0, mine = 1'b0, half = 1'b0;
	reg  [20:0] c_at = 21'd0;
	wire        go    = !d_busy && (want || v_req);
	assign v_ack = !d_busy && !want && v_req;
	always @(posedge clk or negedge reset_n)
		if (!reset_n) begin
			want <= 1'b0; mine <= 1'b0; half <= 1'b0; cbusy <= 1'b0;
		end else begin
			if (crd && ca[23]) begin
				cbusy <= 1'b1;
				want  <= 1'b1;
				c_at  <= ca[22:2];
				half  <= 1'b0;
			end
			if (go) mine <= want;
			if (go && want) want <= 1'b0;   // not one that comes this very clock
			if (d_valid && mine) begin
				half <= 1'b1;
				if (half) begin fw[31:16] <= d_data; cbusy <= 1'b0; end
				else      fw[15:0] <= d_data;
			end
		end
	flash_dual flash (
		.clk(clk), .reset_n(reset_n), .late(late), .go(go),
		.addr(want ? {c_at, 1'b0} : v_addr), .len(want ? 5'd2 : 5'd16),
		.busy(d_busy), .valid(d_valid), .data(d_data),
		.f_cs(f_cs), .f_sck(f_sck), .f_o(f_o),
		.f_oe_si(f_oe_si), .f_oe_so(f_oe_so), .f_i(f_i));

	midi_voices voices (
		.clk(clk), .reset_n(reset_n),
		.p_we(in_vox && cm != 4'd0), .p_addr(ca[9:2]), .p_data(cw), .ended(ended),
		.f_req(v_req), .f_addr(v_addr), .f_ack(v_ack),
		.f_valid(d_valid && !mine), .f_data(d_data),
		.left(left), .right(right));
endmodule

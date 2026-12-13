// audio_i2s.v
//
// Mono sound to the board's I2S DAC and speaker amplifier.
//
// Sixteen bit clocks to a channel, WS moving together with the top bit,
// low for left - the framing Sipeed's own example for this board uses.
// Data changes on the falling edge, half a clock clear of the edge the
// DAC samples on.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)

module audio_i2s #(
	parameter [7:0] VOLUME = 8'd102   // of 128: 80%, loud enough for the speaker
) (
	input            clk,        // 28.5MHz
	input            resetn,
	input      [8:0] mono,       // unsigned
	input signed [14:0] gs_l, gs_r,   // General Sound
	output reg       bck,        // 1.58MHz
	output reg       ws,         // 49.5kHz
	output reg       din
);
	reg [4:0] div = 5'd0;
	reg [4:0] bitn = 5'd0;
	wire fall  = (div == 5'd17);
	wire frame = fall && (bitn == 5'd31);

	// Averaged over the whole sample period rather than picked off at
	// one instant: the beeper is a square wave with edges anywhere, and
	// sampling it raw folds its harmonics back into hearing.
	reg  [18:0] acc = 19'd0;
	wire [13:0] avg = acc[18:5];

	// The mix sits well off zero at rest, and how far depends on what is
	// playing. Follow it slowly - about 80ms - and take it out.
	reg  [25:0] dc = 26'd0;
	// In the same proportion as HDMI has them: this average is 18 a step
	// of mono where that one is 64, and these are two channels in one.
	// The sum must be signed all through: a concatenation in it is not,
	// and then >>> brings in zeros and every negative sample lands 8192 up.
	wire signed [15:0] both = gs_l + gs_r;
	wire signed [15:0] gs  = both >>> 3;
	wire signed [15:0] pcm = gs + $signed({2'b00, avg}) - $signed({2'b00, dc[25:12]});

	// The level is set a clock after the mix is taken, long before the
	// first bit of it goes out.
	reg  signed [15:0] mix = 16'd0;
	reg                scale = 1'b0;
	wire signed [24:0] scaled = mix * $signed({1'b0, VOLUME});

	reg  [15:0] held = 16'd0, sh = 16'd0;

	always @(posedge clk or negedge resetn) begin
		if (!resetn) begin
			div <= 5'd0; bitn <= 5'd0; acc <= 19'd0; dc <= 26'd0;
			held <= 16'd0; sh <= 16'd0; mix <= 16'd0; scale <= 1'b0;
			bck <= 1'b0; ws <= 1'b0; din <= 1'b0;
		end else begin
			div <= fall ? 5'd0 : div + 5'd1;
			if (div == 5'd8) bck <= 1'b1;
			if (fall) begin
				bck  <= 1'b0;
				bitn <= bitn + 5'd1;
				ws   <= bitn[4];
				if (bitn[3:0] == 4'd0) begin
					din <= held[15];
					sh  <= {held[14:0], 1'b0};
				end else begin
					din <= sh[15];
					sh  <= {sh[14:0], 1'b0};
				end
			end
			scale <= frame;
			if (scale) held <= scaled[22:7];
			if (frame) begin
				mix  <= pcm;
				dc   <= dc + {12'd0, avg} - {12'd0, dc[25:12]};
				acc  <= {10'd0, mono};
			end else
				acc  <= acc + {10'd0, mono};
		end
	end
endmodule

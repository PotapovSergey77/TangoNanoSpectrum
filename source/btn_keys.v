// The board's two buttons as keys, to get about with before there is a
// keyboard: build.sh --keys
//
//   S1              cursor down, for as long as it is held
//   S2, a tap       ENTER, given as the button comes up
//   S2, for 1s      NMI
//   both            reset
//
// Whatever a press has done already, letting go of it does nothing more:
// "used" stands until both buttons are up.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
module btn_keys (
	input      clk,
	input      tick,            // one clock every 4.6ms
	input      s1, s2,          // debounced
	output     down, enter,
	output reg nmi = 1'b0,
	output reg reset = 1'b0
);
	parameter HOLD = 217;       // ticks, 1s
	parameter TAP  = 22;        // ticks, 0.1s: a few of the ROM's scans
	reg       used  = 1'b0;
	reg [7:0] held  = 8'd0;
	reg [4:0] enter_t = 5'd0;
	always @(posedge clk) if (tick) begin
		if (enter_t != 5'd0) enter_t <= enter_t - 5'd1;
		if (s1 & s2) begin
			used  <= 1'b1;
			nmi   <= 1'b0;
			reset <= 1'b1;
		end else begin
			reset <= 1'b0;
			if (s2) begin
				if (!used) begin
					held <= held + 8'd1;
					if (held == HOLD) begin used <= 1'b1; nmi <= 1'b1; end
				end
			end else begin
				nmi  <= 1'b0;
				held <= 8'd0;
				if (held != 8'd0 && !used) enter_t <= TAP;
				if (!s1) used <= 1'b0;
			end
		end
	end
	assign down  = s1 & ~s2 & ~used;
	assign enter = enter_t != 5'd0;
endmodule

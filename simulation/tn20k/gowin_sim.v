// Behavioural stand-ins for the Gowin primitives the design instantiates
// by name. Ideal clocks: no jitter, no insertion delay.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
`timescale 1ns/1fs

module rPLL (
	input CLKIN, CLKFB, RESET, RESET_P,
	input [5:0] FBDSEL, IDSEL, ODSEL,
	input [3:0] PSDA, DUTYDA, FDLY,
	output reg CLKOUT = 0, CLKOUTP = 0, CLKOUTD = 0,
	output CLKOUTD3,
	output reg LOCK = 0
);
	parameter FCLKIN = "27", DEVICE = "", DYN_DA_EN = "false";
	parameter IDIV_SEL = 0, FBDIV_SEL = 0, ODIV_SEL = 8, DYN_SDIV_SEL = 2;
	parameter PSDA_SEL = "0000", DUTYDA_SEL = "1000";
	localparam real PERIOD = 1000.0 / 27.0 * (IDIV_SEL + 1) / (FBDIV_SEL + 1);
	integer ph, n = 0;
	initial begin
		ph = (PSDA_SEL[24] ? 8 : 0) + (PSDA_SEL[16] ? 4 : 0)
		   + (PSDA_SEL[8] ? 2 : 0) + (PSDA_SEL[0] ? 1 : 0);
		if (1000.0 / 27.0 * (IDIV_SEL + 1) > 333.4) $fatal(1, "PFD below 3MHz");
		#500 LOCK = 1;
	end
	// Edges come from a count, so that the two PLLs do not drift apart
	// through rounding over a run of tens of milliseconds.
	initial forever begin
		#(PERIOD / 2) CLKOUT = 1;
		n = n + 1;
		if (n % DYN_SDIV_SEL == 0) CLKOUTD = 1;
		else if (n % DYN_SDIV_SEL == DYN_SDIV_SEL / 2) CLKOUTD = 0;
		#(PERIOD / 2) CLKOUT = 0;
	end
	initial begin
		#(PERIOD / 2);
		#(PERIOD * ph / 16);
		forever begin
			CLKOUTP = 1; #(PERIOD / 2);
			CLKOUTP = 0; #(PERIOD / 2);
		end
	end
endmodule

module CLKDIV (input HCLKIN, RESETN, CALIB, output reg CLKOUT = 0);
	parameter DIV_MODE = "5";
	integer n = 0;
	always @(HCLKIN) begin            // both edges: five of each a period
		n = (n == 4) ? 0 : n + 1;
		if (n == 0) CLKOUT = ~CLKOUT;
	end
endmodule

module OSER10 (
	input D0, D1, D2, D3, D4, D5, D6, D7, D8, D9, PCLK, FCLK, RESET,
	output reg Q
);
	parameter GSREN = "false", LSREN = "true";
	reg [9:0] next = 0, sh = 0;
	integer n = 0;
	always @(posedge PCLK) next <= {D9, D8, D7, D6, D5, D4, D3, D2, D1, D0};
	always @(FCLK) begin
		if (n == 9) begin n = 0; sh = next; end
		else begin n = n + 1; sh = sh >> 1; end
		Q = sh[0];
	end
endmodule

module TLVDS_OBUF (input I, output O, OB);
	assign O = I, OB = ~I;
endmodule

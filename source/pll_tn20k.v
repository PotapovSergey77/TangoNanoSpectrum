// pll_tn20k.v
//
// The two rPLLs of the GW2AR-18, both fed by the board's 27MHz crystal.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)

// The machine: 27 * 19 / 9 = 57MHz.
//
//   clk57    57MHz,   SDRAM controller
//   clk57_sd 57MHz,   315 degrees - 2.2ns early - to the SDRAM's clock pin
//   clk28    28.5MHz, everything else
//
// The machines want 56MHz and 56.75MHz, and neither can be had: 56/27
// needs a 1MHz phase detector where the part's floor is 3, and there are
// only two PLLs, so no cascade. 57 is the nearest thing above both, and
// the surplus is dropped exactly - see RATE128 in clocks.v.
module pll_machine (
	input  clk27,
	output clk57,
	output clk57_sd,
	output clk28,
	output locked
);
	rPLL #(
		.FCLKIN("27"),
		.DEVICE("GW2AR-18C"),
		.IDIV_SEL(8),        // PFD 3MHz
		.FBDIV_SEL(18),      // 57MHz
		.ODIV_SEL(16),       // VCO 912MHz
		.PSDA_SEL("1110"),   // 14 * 22.5 = 315 degrees
		.DUTYDA_SEL("1000"),
		.DYN_DA_EN("false"),
		.DYN_SDIV_SEL(2)     // 28.5MHz
	) pll (
		.CLKIN(clk27),
		.CLKOUT(clk57),
		.CLKOUTP(clk57_sd),
		.CLKOUTD(clk28),
		.CLKOUTD3(),
		.LOCK(locked),
		.CLKFB(1'b0), .RESET(1'b0), .RESET_P(1'b0),
		.FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0),
		.PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0)
	);
endmodule

// HDMI: 135MHz for the serialisers, 27MHz for the pixels.
module pll_hdmi (
	input  clk27,
	output clk135,
	output clk_pix,
	output locked
);
	rPLL #(
		.FCLKIN("27"),
		.DEVICE("GW2AR-18C"),
		.IDIV_SEL(0),
		.FBDIV_SEL(4),       // 135MHz
		.ODIV_SEL(4)         // VCO 540MHz
	) pll (
		.CLKIN(clk27),
		.CLKOUT(clk135),
		.CLKOUTP(), .CLKOUTD(), .CLKOUTD3(),
		.LOCK(locked),
		.CLKFB(1'b0), .RESET(1'b0), .RESET_P(1'b0),
		.FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0),
		.PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0)
	);
	CLKDIV #(.DIV_MODE("5")) div (
		.HCLKIN(clk135),
		.RESETN(locked),
		.CALIB(1'b0),
		.CLKOUT(clk_pix)
	);
endmodule

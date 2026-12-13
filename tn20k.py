# nextpnr reads this before packing: what each clock has to reach.
ctx.addClock("CLK_27", 27.0)
ctx.addClock("clk28", 28.5)
ctx.addClock("clk56", 57.0)
ctx.addClock("clk_pix", 27.0)
if "clk_ser" in [n for n, _ in ctx.nets]:   # HDMI only
    ctx.addClock("clk_ser", 135.0)

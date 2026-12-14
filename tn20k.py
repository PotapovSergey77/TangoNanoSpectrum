# nextpnr reads this before packing: what each clock has to reach. Found by
# what drives it, for Yosys may give the net any of its names; and one that
# is not found stops the build, as it would go unchecked.
found = {}

def clock(what, cell, port, mhz):
    if port in [p for p, _ in cell.ports] and cell.ports[port].net is not None:
        net = cell.ports[port].net.name
        ctx.addClock(net, mhz)
        found[what] = net

for _, cell in ctx.cells:
    if cell.type == "rPLL":
        machine = "CLKOUTD" in [p for p, _ in cell.ports] and cell.ports["CLKOUTD"].net is not None
        if machine:                 # pll_machine in source/pll_tn20k.v
            clock("28.5MHz", cell, "CLKOUTD", 28.5)
            clock("57MHz", cell, "CLKOUT", 57.0)
            clock("crystal", cell, "CLKIN", 27.0)   # the LCD's pixels
        else:                       # pll_hdmi
            clock("serialisers", cell, "CLKOUT", 135.0)
    elif cell.type == "CLKDIV":
        clock("pixels", cell, "CLKOUT", 27.0)
found.setdefault("pixels", found.get("crystal"))
ctx.addClock("usb.SCK", 40.0)       # the BL616 sends 27 at the most
print("clocks:", found)
for what in ("28.5MHz", "57MHz", "pixels"):
    if not found.get(what):
        raise SystemExit("ERROR: the %s clock is not to be found" % what)

# Yosys can make a plain output of a pin that goes both ways, without a word
for pin in ("FLASH_SI", "FLASH_SO"):
    if not [1 for _, c in ctx.cells if c.type == "IOBUF" and "IO" in [p for p, _ in c.ports]
            and c.ports["IO"].net is not None and pin in str(c.ports["IO"].net.name)]:
        raise SystemExit("ERROR: %s does not go both ways" % pin)

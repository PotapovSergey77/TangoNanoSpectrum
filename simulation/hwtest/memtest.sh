#!/bin/sh
# The SDRAM test on the board itself: build, load into the FPGA (the
# flash is not touched), listen on the board's serial port.
#   simulation/hwtest/memtest.sh [seconds]      PORT=COM7  SEED=1  DEFS=
set -e
cd "$(dirname "$0")/../.."
OSS=${OSS_CAD_SUITE:-/c/Users/dev/tools/oss-cad-suite}
export PATH="$OSS/bin:$OSS/lib:$PATH"
B=build/hwtest; mkdir -p $B
yosys -q -l $B/yosys.log -p "
	read_verilog -sv $DEFS simulation/hwtest/memtest.v source/pll_tn20k.v source/clocks.v source/sdram_tn20k.v
	synth_gowin -family gw2a -top memtest -json $B/mt.json" > /dev/null
cat > $B/mt.py <<'P'
for name, net in ctx.nets:
    if net.driver.cell is not None and net.driver.cell.type == "rPLL":
        ctx.addClock(name, 57.0 if net.driver.port != "CLKOUTD" else 28.5)
P
nextpnr-himbaechel --json $B/mt.json --write $B/mt_pnr.json \
	--device GW2AR-LV18QN88C8/I7 --vopt family=GW2A-18C \
	--vopt cst=simulation/hwtest/memtest.cst --pre-pack $B/mt.py --seed ${SEED:-1} > $B/nextpnr.log 2>&1 ||
	{ tail -5 $B/nextpnr.log; exit 1; }
grep "Max frequency" $B/nextpnr.log | tail -3
gowin_pack -d GW2A-18C -o $B/mt.fs $B/mt_pnr.json
openFPGALoader -b tangnano20k $B/mt.fs > $B/load.log 2>&1 || { tail -5 $B/load.log; exit 1; }
powershell.exe -NoProfile -Command "
\$p = New-Object System.IO.Ports.SerialPort '${PORT:-COM7}',115200,'None',8,'One'
\$p.Open(); \$t = [Diagnostics.Stopwatch]::StartNew()
while (\$t.Elapsed.TotalSeconds -lt ${1:-10}) { Start-Sleep -Milliseconds 200; [Console]::Write(\$p.ReadExisting()) }
\$p.Close()"

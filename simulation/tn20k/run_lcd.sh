#!/bin/sh
# The panel's output, for each machine's frame, zoomed and not:
#   simulation/tn20k/run_lcd.sh
set -e
cd "$(dirname "$0")/../.."
OSS=${OSS_CAD_SUITE:-/c/Users/dev/tools/oss-cad-suite}
export PATH="$OSS/bin:$OSS/lib:$PATH"
mkdir -p build/sim
iverilog -g2012 -o build/sim/lcd.vvp -s tb_lcd simulation/tn20k/tb_lcd.v source/lcd_out.v
for z in 1 0; do
	for m in "48K 312 64" "Pentagon 320 64" "128K 311 64.282"; do
		set -- $m
		printf '%-9s zoom %s: ' "$1" $z
		vvp -n build/sim/lcd.vvp +ZOOM=$z +LINES=$2 +LINE=$3 | grep -v finish
	done
done

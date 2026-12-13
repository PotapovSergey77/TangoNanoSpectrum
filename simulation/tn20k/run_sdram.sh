#!/bin/sh
# Both ports of the SDRAM controller at once, with the FPGA's clock from
# 2ns early to 8ns late: simulation/tn20k/run_sdram.sh
set -e
cd "$(dirname "$0")/../.."
OSS=${OSS_CAD_SUITE:-/c/Users/dev/tools/oss-cad-suite}
export PATH="$OSS/bin:$OSS/lib:$PATH"
mkdir -p build/sim
iverilog -g2012 -o build/sim/sdram.vvp -s tb_sdram simulation/tn20k/tb_sdram.v \
	simulation/tn20k/sdram32_model.v ${SDRAM_V:-source/sdram_tn20k.v}
for l in ${LATE:--2 -1 0 1 2 3 4 5 6 7 8}; do
	printf '%3s ns: ' "$l"; vvp -n build/sim/sdram.vvp +LATE=$l | grep 'load 100%'
done

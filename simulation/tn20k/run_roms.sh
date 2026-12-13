#!/bin/sh
# Both ROM images out of the flash into SDRAM, whole, and then each with
# a bit wrong:  simulation/tn20k/run_roms.sh
set -e
cd "$(dirname "$0")/../.."
OSS=${OSS_CAD_SUITE:-/c/Users/dev/tools/oss-cad-suite}
export PATH="$OSS/bin:$OSS/lib:$PATH"
mkdir -p build/sim
python tools/romimage.py build/sim/roms.bin
python -c "
import sys
open(sys.argv[2], 'w').writelines('%02x\n' % b for b in open(sys.argv[1], 'rb').read())" build/sim/roms.bin build/sim/roms.mem
iverilog -g2012 -o build/sim/roms.vvp -s tb_roms simulation/tn20k/tb_roms.v simulation/tn20k/flash_model.v \
	simulation/tn20k/sdram32_model.v source/sdram_tn20k.v source/clocks.v source/flash_rom.v
for h in "" +HURT=1000 +HURT=200000; do
	printf '%-13s' "$h"; vvp -n build/sim/roms.vvp +ROMS=build/sim/roms.mem $h
done

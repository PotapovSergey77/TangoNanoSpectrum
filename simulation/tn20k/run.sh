#!/bin/sh
# Build the bench and run it: simulation/tn20k/run.sh [+plusargs]
set -e
cd "$(dirname "$0")/../.."
OSS=${OSS_CAD_SUITE:-/c/Users/dev/tools/oss-cad-suite}
export PATH="$OSS/bin:$OSS/lib:$PATH"
out=build/sim
mkdir -p $out
tools/pasmo.exe --bin simulation/tn20k/test.asm $out/test.bin
python - $out/test.bin $out/test.mem <<'P'
import sys
d = open(sys.argv[1], "rb").read().ljust(16384, b"\0")
open(sys.argv[2], "w").writelines("%02x\n" % b for b in d)
P
python tools/romimage.py $out/roms.bin
python - $out/roms.bin $out/roms.mem <<'P'
import sys
open(sys.argv[2], "w").writelines("%02x\n" % b for b in open(sys.argv[1], "rb").read())
P
iverilog -g2012 -gno-strict-declaration ${LCD:+-DLCD} -Isource -o $out/tb.vvp -s tb_tn20k $(ls simulation/tn20k/*.v | grep -v "tb_hdmi\|tb_sdram\|tb_roms\|tb_lcd\|tb_keys\|tb_btn\|tb_sound") \
	simulation/modelsim/sd_model.v source/*.v source/T80/*.v source/YM2149/*.v source/jt12/*.v source/midi/*.v
vvp -n $out/tb.vvp "$@"

#!/bin/sh
# The USB keyboard, from the BL616's SPI to the Spectrum's matrix:
#   simulation/tn20k/run_keys.sh
set -e
cd "$(dirname "$0")/../.."
OSS=${OSS_CAD_SUITE:-/c/Users/dev/tools/oss-cad-suite}
export PATH="$OSS/bin:$OSS/lib:$PATH"
mkdir -p build/sim
iverilog -g2012 -o build/sim/keys.vvp -s tb_keys simulation/tn20k/tb_keys.v \
	simulation/tn20k/companion_model.v source/usb_keys.v source/keyboard.v
vvp -n build/sim/keys.vvp "$@"
iverilog -g2012 -o build/sim/btn.vvp -s tb_btn simulation/tn20k/tb_btn.v source/btn_keys.v
vvp -n build/sim/btn.vvp

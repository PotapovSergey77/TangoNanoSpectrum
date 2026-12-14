#!/bin/sh
# Covox, SounDrive, SAA1099 and MIDI from the ports' side:
#   simulation/tn20k/run_sound.sh
set -e
cd "$(dirname "$0")/../.."
OSS=${OSS_CAD_SUITE:-/c/Users/dev/tools/oss-cad-suite}
export PATH="$OSS/bin:$OSS/lib:$PATH"
mkdir -p build/sim
iverilog -g2012 -o build/sim/sound.vvp -s tb_sound simulation/tn20k/tb_sound.v \
	source/sound_ports.v source/saa1099.v source/YM2149/YM2149_volmix.v
vvp -n build/sim/sound.vvp "$@"

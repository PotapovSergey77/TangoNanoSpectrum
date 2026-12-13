#!/bin/sh
# The HDMI stream with sound, alone: simulation/tn20k/run_hdmi.sh [+MS=n] [+GENLOCK=1]
set -e
cd "$(dirname "$0")/../.."
OSS=${OSS_CAD_SUITE:-/c/Users/dev/tools/oss-cad-suite}
export PATH="$OSS/bin:$OSS/lib:$PATH"
mkdir -p build/sim
iverilog -g2012 -o build/sim/hdmi.vvp -s tb_hdmi simulation/tn20k/tb_hdmi.v \
	simulation/tn20k/hdmi_sink.v simulation/tn20k/gowin_sim.v source/hdmi_out.v source/hdmi_audio.v
vvp -n build/sim/hdmi.vvp "$@"

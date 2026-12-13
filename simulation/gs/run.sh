#!/bin/sh
# simulation/gs/run.sh [file.mod out.wav seconds] - the card alone, with its
# own firmware. Verilator and a C++ compiler. PAGES=4 fits less memory,
# and starts sooner: the firmware tests all of it. CLOCK=24 is 12MHz, 32 is 16.
set -e
cd "$(dirname "$0")/../.."
OSS=${OSS_CAD_SUITE:-/c/Users/dev/tools/oss-cad-suite}
CXXBIN=${CXXBIN:-/c/msys64/ucrt64/bin}
mkdir -p build/gs
python tools/romimage.py build/gs/gs.bin
export VERILATOR_ROOT=$(cygpath -m "$OSS" 2>/dev/null || echo "$OSS")/share/verilator
PATH="$OSS/bin:$OSS/lib:$PATH" verilator_bin --cc --Mdir build/gs --top-module gs_top -GPAGES=${PAGES:-16} -GCLOCK=${CLOCK:-32} -O3 \
	--x-initial fast -Wno-fatal -Wno-lint simulation/gs/gs_top.v source/general_sound.v \
	source/flash_rom.v source/T80/*.v
VR=$VERILATOR_ROOT
export PATH="$CXXBIN:$PATH"
g++ -O3 -march=native -std=c++17 -Ibuild/gs -I"$VR/include" -I"$VR/include/vltstd" -o build/gs/gs.exe \
	simulation/gs/tb_gs.cpp build/gs/Vgs_top*.cpp "$VR/include/verilated.cpp" \
	"$VR/include/verilated_threads.cpp" -lpthread
build/gs/gs.exe build/gs/gs.bin "$@"

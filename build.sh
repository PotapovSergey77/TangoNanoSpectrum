#!/bin/sh
# Build for the Tang Nano 20K with the open toolchain, and load it.
#
#   ./build.sh            build and check timing, nothing more
#   ./build.sh --load     then load into the FPGA; gone at power-off
#   ./build.sh --flash    then write the board's flash
#   ./build.sh --lcd [--load|--flash]   the same for the 4.3" panel on the
#                         LCD connector instead of HDMI. Never with both
#                         cables in: they share pins.
#   ./build.sh [--lcd] --keys [...]     S1 is cursor down and S2 ENTER, for
#                         want of a keyboard: see source/btn_keys.v
#   ./build.sh --roms     no build: the ROMs into the flash, at $100000,
#                         where no bitstream reaches. Once.
#   ./build.sh --midi FILE.sf2          no build: the instruments for MIDI out
#                         of a SoundFont into the flash, at $150000. Once.
#
# A build that misses timing is never loaded.
#
# OSS_CAD_SUITE says where the tools are.
set -e
cd "$(dirname "$0")"
OSS=${OSS_CAD_SUITE:-/c/Users/dev/tools/oss-cad-suite}
export PATH="$OSS/bin:$OSS/lib:$PATH"
SEED=${SEED:-1}
OUT=hdmi; DEF=; KEYS=
if [ "$1" = --lcd ]; then OUT=lcd; DEF=-DLCD; shift; fi
if [ "$1" = --keys ]; then KEYS=-keys; DEF="$DEF -DBTN_KEYS"; shift; fi
case "$1" in ''|--load|--flash|--roms|--midi) ;; *) echo "usage: $0 [--lcd] [--keys] [--load|--flash] | --roms | --midi FILE.sf2"; exit 1;; esac
mkdir -p build release
if [ "$1" = --roms ]; then
	python tools/romimage.py build/roms.bin
	exec openFPGALoader -b tangnano20k -f --verify -o 0x100000 build/roms.bin
fi

if [ "$1" = --midi ]; then
	python tools/midibank.py "$2" build/midibank.bin
	exec openFPGALoader -b tangnano20k -f --verify -o 0x150000 build/midibank.bin
fi

# Two at once would mix their files, and an LCD build could come out with
# HDMI's pins.
mkdir build/busy 2>/dev/null || { echo "Another build is running. If none is, remove build/busy."; exit 1; }
trap 'rmdir build/busy' EXIT
trap 'exit 1' INT TERM

# -nowidelut: the wide multiplexers save delay this clock does not need and
# cost a sixth of the logic. For the same reason the mapping into LUTs is
# done here and not by synth_gowin: -a is for area, and it can have it.
src=$(echo source/*.v source/T80/*.v source/YM2149/*.v source/midi/*.v)
yosys -q -l build/yosys.log -p "
	read_verilog -sv -defer $(echo source/jt12/*.v)
	read_verilog -sv $DEF -Isource $src
	synth_gowin -family gw2a -nowidelut -top tn20k_spectrum -run begin:map_luts
	read_verilog -icells -lib -specify -DTIMING=1 +/abc9_model.v
	abc9 -maxlut 4 -W 500 -script +&scorr;&sweep;&dc2;&dch,-f;&if,-a,-K,4;&mfs;&ps,-l
	clean
	synth_gowin -family gw2a -nowidelut -top tn20k_spectrum -run map_cells: -json build/tn20k.json
	tee -o build/stat.txt stat" > /dev/null 2>&1 ||
	{ echo "SYNTHESIS FAILED"; grep -E "ERROR" build/yosys.log; exit 1; }

cat tn20k.cst tn20k_$OUT.cst > build/pins.cst

# tn20k.py gives each clock its own frequency. Without it everything is
# held to one figure, and one that suits the slowest hides the fastest.
nextpnr-himbaechel --json build/tn20k.json --write build/tn20k_pnr.json \
	--device GW2AR-LV18QN88C8/I7 --vopt family=GW2A-18C \
	--vopt cst=build/pins.cst --pre-pack tn20k.py --seed "$SEED" \
	--timing-allow-fail --detailed-timing-report --report build/report.json > build/nextpnr.log 2>&1 ||
	{ echo "PLACE AND ROUTE FAILED"; grep -E "ERROR" build/nextpnr.log; exit 1; }

gowin_pack -d GW2A-18C --mspi_as_gpio -o build/tn20k.fs build/tn20k_pnr.json > build/pack.log 2>&1 ||
	{ echo "PACK FAILED"; tail -5 build/pack.log; exit 1; }

python - <<'P' || { echo "TIMING NOT MET - not loading."; exit 2; }
import json, sys
r = json.load(open("build/report.json"))
bad = False
for n, f in r["fmax"].items():
    ok = f["achieved"] >= f["constraint"]
    bad |= not ok
    print(f"  {n:20s} {f['achieved']:7.1f} MHz, needs {f['constraint']:6.1f}  {'' if ok else 'FAILED'}")
for n, u in r["utilization"].items():
    if n in ("LUT4", "DFF", "BSRAM", "rPLL") and u["available"]:
        print(f"  {n:20s} {u['used']} of {u['available']}")
sys.exit(bad)
P

# Dated and stamped with the commit, so a board in hand can be traced
# back to a tree.
hash=$(git rev-parse --short=4 HEAD 2>/dev/null || echo 0000)
[ -z "$(git status --porcelain -- source tn20k*.cst tn20k.py build.sh 2>/dev/null)" ] || hash="$hash-dirty"
name="release/tn20k-$OUT$KEYS-$(date +%Y%m%d)-$hash.fs"
cp build/tn20k.fs "$name"
echo "release: $name"

case "$1" in
	--load)  openFPGALoader -b tangnano20k "$name" ;;
	--flash) openFPGALoader -b tangnano20k -f "$name" ;;
esac

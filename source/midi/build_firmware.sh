#!/bin/sh
# The MIDI synthesizer's program: firmware.c into firmware.hex, which is what
# the bitstream takes. Needed only after a change; any riscv gcc will do.
#
#   GCC=path/to/riscv-none-elf-gcc sh source/midi/build_firmware.sh
#
# Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
set -e
cd "$(dirname "$0")"
GCC=${GCC:-riscv-none-elf-gcc}
$GCC -march=rv32i -mabi=ilp32 -Os -ffreestanding -nostdlib -fno-builtin -Wall -Wextra \
	-fno-tree-loop-distribute-patterns \
	-Wl,-T,link.ld,--build-id=none,--no-warn-rwx-segments -o firmware.elf crt.s firmware.c
"${GCC%gcc}size" firmware.elf
"${GCC%gcc}objcopy" -O binary firmware.elf firmware.bin
python -c "
import struct
d = open('firmware.bin', 'rb').read(); d += bytes(-len(d) % 4)
assert len(d) <= 8192
w = struct.unpack('<%dI' % (len(d) // 4), d)
open('firmware.hex', 'w', newline='\n').write(''.join('%08x\n' % x for x in w + (0,) * (2048 - len(w))))"
rm firmware.elf firmware.bin

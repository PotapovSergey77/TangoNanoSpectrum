#!/usr/bin/env python3
"""The ROMs flash_rom.v reads at power-up, as one file for $100000.

    tools/romimage.py build/roms.bin

General Sound's at the start, all the machine's at +$10000. The 128K's,
Pentagon's and +2A/+3's are the files of the SD card, the ones romload
puts into the same places.
"""
import sys


def image(magic, body):
    return magic + body + (sum(body) & 0xffff).to_bytes(2, "little")


def rom(name, size):
    d = open(name, "rb").read()
    if len(d) != size:
        sys.exit("%s: expected %d bytes, got %d" % (name, size, len(d)))
    return d


gs = image(b"GS01", rom("rom/gs105b.rom", 0x8000))
# The places are flash_rom.v's: $0, $8000, $C000, $10000, $20000.
zx = image(b"ZX01", (rom("sdcard/128.rom", 0x8000)
                     + rom("rom/48.rom", 0x4000)
                     + rom("rom/esxmmc.rom", 0x2000)).ljust(0x10000, b"\xff")
           + rom("sdcard/pentagon.rom", 0x10000)
           + rom("sdcard/plus3.rom", 0x10000))
open(sys.argv[1], "wb").write(gs.ljust(0x10000, b"\xff") + zx)

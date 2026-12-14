#!/usr/bin/env python3
"""FPGA Companion v1.4.37 for the BL616, with F12 let through to the core.

    tools/companion_f12.py fpga_companion_nano20k_v3923.bin out.bin

The Companion keeps one key for its menu, F12 unless config.ini on the SD
card names another. Here it cannot read the card, so the built-in choice
is changed: $45 to $FF, a usage code no keyboard sends. It stands four
times, twice each in kbd_parse and kbd_release_all of its hid.c.

The image needs no new checksum: its header tells the boot ROM to ignore
both CRC and hash, and the hash field holds $DEADBEEF.
"""
import hashlib
import sys

SIZE, SHA256 = 650224, "85a7b4423df639ef9b097a7a0e3028e46368f0e5992c86949846b9a1d1785921"
# where, and the register the "li" loads: a2 the default, s4 and s1 the
# one put in when the configured value is zero
PLACES = ((0x43500, 12), (0x43526, 20), (0x43982, 12), (0x4399a, 9))


def li(reg, value):
    return (value << 20 | reg << 7 | 0x13).to_bytes(4, "little")


if len(sys.argv) != 3:
    sys.exit(__doc__)
d = bytearray(open(sys.argv[1], "rb").read())
if len(d) != SIZE or hashlib.sha256(d).hexdigest() != SHA256:
    sys.exit("%s is not fpga_companion_nano20k_v3923.bin of v1.4.37" % sys.argv[1])
for at, reg in PLACES:
    assert d[at:at + 4] == li(reg, 0x45)
    d[at:at + 4] = li(reg, 0xFF)
open(sys.argv[2], "wb").write(d)

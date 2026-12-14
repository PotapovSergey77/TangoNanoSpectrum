#!/usr/bin/env python3
"""A SoundFont for the flash, as source/midi/ plays it.

    tools/midibank.py TimGM6mb.sf2 build/midibank.bin

All that takes thought is done here: the presets are flattened into zones,
each with everything a note needs, in the units the firmware counts in. Goes
to $150000, clear of the ROMs, and has 6848K.

    +0     "SFB1"
    +4     samples in the bank, for a check of nothing in particular
    +16    256 entries of two 16-bit words, first zone and how many: 128
           instruments, then the drum kit for each of 128 programs
    +$410  the zones, 64 bytes each, struct zone in source/midi/firmware.c
    then   the samples, 16 bits, with the silence the SoundFont has after each
"""
import math
import struct
import sys

BASE = 0x150000
ROOM = 0x800000 - BASE
FS = 28500000 / 891         # what midi_synth.v plays at
TICK = 0.004                # the firmware's, for the envelopes

d = open(sys.argv[1], "rb").read()
chunks = {}


def walk(a, b):
    while a < b - 7:
        name, n = d[a:a + 4], struct.unpack_from("<I", d, a + 4)[0]
        if name in (b"RIFF", b"LIST"):
            walk(a + 12, a + 8 + n)
        else:
            chunks[name.decode()] = d[a + 8:a + 8 + n]
        a += 8 + n + (n & 1)


walk(0, len(d))


def table(name, fmt):
    c = chunks[name]
    return list(struct.iter_unpack(fmt, c[:len(c) // struct.calcsize(fmt) * struct.calcsize(fmt)]))


shdr = table("shdr", "<20sIIIIIBbHH")
phdr, pbag, pgen = table("phdr", "<20sHHHIII"), table("pbag", "<HH"), table("pgen", "<Hh")
inst, ibag, igen = table("inst", "<20sH"), table("ibag", "<HH"), table("igen", "<Hh")

# Generators, by their numbers in the SoundFont specification
MODLFO_PITCH, VIBLFO_PITCH, MODENV_PITCH, FC, Q = 5, 6, 7, 8, 9
MODENV_FC, PAN = 11, 17
MODLFO_DELAY, MODLFO_FREQ, VIBLFO_DELAY, VIBLFO_FREQ = 21, 22, 23, 24
ME_DELAY, ME_ATTACK, ME_HOLD, ME_DECAY, ME_SUSTAIN, ME_RELEASE = 25, 26, 27, 28, 29, 30
VE_DELAY, VE_ATTACK, VE_HOLD, VE_DECAY, VE_SUSTAIN, VE_RELEASE = 33, 34, 35, 36, 37, 38
INSTRUMENT, KEYS, VELS, ATTEN, COARSE, FINE, SAMPLE, MODES, SCALE, EXCLUSIVE, ROOT = \
    41, 43, 44, 48, 51, 52, 53, 54, 56, 57, 58
DEFAULT = {FC: 13500, SCALE: 100, ROOT: -1}
for g in (MODLFO_DELAY, VIBLFO_DELAY, ME_DELAY, ME_ATTACK, ME_HOLD, ME_DECAY, ME_RELEASE,
          VE_DELAY, VE_ATTACK, VE_HOLD, VE_DECAY, VE_RELEASE):
    DEFAULT[g] = -12000
# A preset says nothing about these, only the instrument
ABSOLUTE = (0, 1, 2, 3, 4, 12, 45, 50, SAMPLE, MODES, EXCLUSIVE, ROOT, KEYS, VELS, 46, 47)


def zones(gens, bags, first, last, term):
    common = {}
    for b in range(first, last):
        z = dict(gens[bags[b][0]:bags[b + 1][0]])
        if term in z:
            yield {**common, **z}
        elif b == first:
            common = z


def span(z, g):
    v = z.get(g, 0x7f00) & 0xffff
    return v & 255, v >> 8


def secs(tc):
    return 0.0 if tc <= -12000 else 2 ** (tc / 1200)


def ticks(tc):
    return min(65535, round(secs(tc) / TICK))


def rate(full, tc):
    """Step a tick to cross the whole of full in this time."""
    return max(1, min(65535, math.ceil(full * TICK / max(secs(tc), TICK))))


def clamp(v, lo, hi):
    return max(lo, min(hi, int(round(v))))


def zone(g, s, at):
    start, end, ls, le, sr, root, corr = s[1:8]
    start += g.get(0, 0) + 32768 * g.get(4, 0)
    end += g.get(1, 0) + 32768 * g.get(12, 0)
    ls += g.get(2, 0) + 32768 * g.get(45, 0)
    le += g.get(3, 0) + 32768 * g.get(50, 0)
    loop = g.get(MODES, 0) & 1
    if loop and le - ls < 2:
        loop = 0
    if g[ROOT] >= 0:
        root = g[ROOT]
    scale = g[SCALE]
    cents = (1200 * math.log2(sr / FS) + g.get(COARSE, 0) * 100 + g.get(FINE, 0) + corr - root * scale)
    k, v = span(g, KEYS), span(g, VELS)
    vib = g.get(VIBLFO_PITCH, 0) or g.get(MODLFO_PITCH, 0)
    which = VIBLFO_FREQ if g.get(VIBLFO_PITCH, 0) or not g.get(MODLFO_PITCH, 0) else MODLFO_FREQ
    hz = 8.176 * 2 ** (g.get(which, 0) / 1200)
    sustain = clamp(g.get(VE_SUSTAIN, 0), 0, 1000)
    r = struct.pack(
        "<4B III hBB HbB HhH 6H 6H HhH 4x",
        k[0], k[1], v[0], v[1],
        at + start | loop << 31, at + ls, at + (le if loop else end),
        clamp(cents, -32768, 32767), clamp(scale, 0, 255), g.get(EXCLUSIVE, 0) & 255,
        clamp(g.get(ATTEN, 0) * 0.4, 0, 1000),         # as the hardware had it, and everybody since
        clamp(g.get(PAN, 0) / 5, -100, 100), clamp(g.get(Q, 0) / 4, 0, 240),
        clamp(g[FC], 1500, 13500), clamp(g.get(MODENV_FC, 0), -12000, 12000),
        clamp(g.get(MODENV_PITCH, 0), -12000, 12000) & 0xffff,
        # volume, in sixteenths of a centibel but for the attack
        ticks(g[VE_DELAY]), rate(65535, g[VE_ATTACK]), ticks(g[VE_HOLD]),
        rate(16000, g[VE_DECAY]), sustain * 16, rate(16000, g[VE_RELEASE]),
        ticks(g[ME_DELAY]), rate(65535, g[ME_ATTACK]), ticks(g[ME_HOLD]),
        rate(65535, g[ME_DECAY]), clamp(65535 * (1 - g.get(ME_SUSTAIN, 0) / 1000), 0, 65535),
        rate(65535, g[ME_RELEASE]),
        clamp(65536 * hz * TICK, 1, 65535), clamp(vib, -1200, 1200),
        ticks(g[VIBLFO_DELAY if which == VIBLFO_FREQ else MODLFO_DELAY]))
    assert len(r) == 64, len(r)
    return r


programs = {}
for i, p in enumerate(phdr[:-1]):
    if p[2] in (0, 128):
        programs[p[2] + p[1]] = i
flat, index = [], {}
for num, i in sorted(programs.items()):
    first = len(flat)
    for pz in zones(pgen, pbag, phdr[i][3], phdr[i + 1][3], INSTRUMENT):
        n = pz[INSTRUMENT]
        for iz in zones(igen, ibag, inst[n][1], inst[n + 1][1], SAMPLE):
            g = {**DEFAULT, **iz}
            for k, v in pz.items():
                if k not in ABSOLUTE and k != INSTRUMENT:
                    g[k] = g.get(k, 0) + v
            for r in (KEYS, VELS):
                a, b = span(iz, r), span(pz, r)
                g[r] = max(a[0], b[0]) | min(a[1], b[1]) << 8
            if span(g, KEYS)[0] <= span(g, KEYS)[1] and span(g, VELS)[0] <= span(g, VELS)[1]:
                flat.append(g)
    index[num] = (first, len(flat) - first)

smpl = chunks["smpl"]
first_sample = 0x410 + 64 * len(flat)
at = (BASE + first_sample) // 2     # the engine counts 16-bit words of the flash
out = b"SFB1" + struct.pack("<I8x", len(smpl) // 2)
for n in range(256):
    # A kit that is not there is the standard one, an instrument the piano
    out += struct.pack("<HH", *index.get(n, index[n & 128]))
assert len(out) == 0x410
out += b"".join(zone(g, shdr[g[SAMPLE]], at) for g in flat) + smpl
if len(out) > ROOM:
    sys.exit("%d bytes, and there is room for %d" % (len(out), ROOM))
open(sys.argv[2], "wb").write(out)
print("%d programs, %d zones, %d bytes of %d" % (len(index), len(flat), len(out), ROOM))

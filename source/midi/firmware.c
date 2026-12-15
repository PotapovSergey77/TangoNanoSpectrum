/* firmware.c
 *
 * What the MIDI synthesizer's processor does: takes the bytes off the line,
 * finds the instrument's zones in the flash, gives them voices, and moves
 * every voice's volume, pitch and filter 250 times a second. The sound itself
 * is midi_voices.v.
 *
 * There is no multiplying in the processor, and a shift takes a clock a bit:
 * hence mul() and mulh(), which are a multiplier beside it.
 *
 * Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
 */
typedef unsigned char  u8;
typedef signed char    s8;
typedef unsigned short u16;
typedef short          s16;
typedef unsigned int   u32;
typedef int            s32;

#define IO      ((volatile u32 *)0x400000)
#define RX      IO[0]             /* bit 8 a byte there is; write: taken   */
#define TICKS   IO[1]             /* 4ms each, eight bits                  */
#define MUL     IO[2]             /* write a; read a*b, 18 bits signed     */
#define MULH    IO[3]             /* write b; read a*b >> 16               */
#define ENDED   IO[4]             /* voices past the end of their sample   */
#define LATE    IO[5]             /* write: when to look at the flash      */
#define VOICE   ((volatile u32 *)0x600000)
#define FLASH   0x800000u         /* all 8M of it                          */
#define BANK    (FLASH + 0x150000u)
#define VOICES  32
#define DRUMS   9

static inline s32 mul(s32 a, s32 b)  { MUL = a; MULH = b; return MUL; }
static inline s32 mulh(s32 a, s32 b) { MUL = a; MULH = b; return MULH; }

/* From its 17th byte, as tools/midibank.py writes it. Before that the keys
   and velocities it is for, and where its sample is. */
struct zone {
	s16 cents;  u8 scale;  u8 excl;
	u16 atten;  s8 pan;    u8 q;
	u16 fc;     s16 menv_fc, menv_pitch;
	u16 vdelay, vattack, vhold, vdecay, vsustain, vrelease;
	u16 mdelay, mattack, mhold, mdecay, msustain, mrelease;
	u16 lfo_rate;  s16 lfo_pitch;  u16 lfo_delay;
};

enum { FREE, DELAY, ATTACK, HOLD, DECAY, RELEASE };

static struct voice {
	struct zone z;
	u8  ch, key, stage, held;     /* held: let go, but for the pedal */
	u8  mstage, gen;
	u16 vwait, mwait;
	u16 level;                    /* of the attack, 65535 at its end */
	s32 att;                      /* of the envelope, 1/16 cB        */
	s32 base;                     /* of the note, 1/16 cB            */
	s32 cents;
	s32 menv;                     /* 0 to 65535 */
	u16 lfo, age;
} voice[VOICES];

static struct channel {
	u8  prog, vol, expr, pan, mod, pedal, rpn_l, rpn_h, range, pad;
	s16 bend;                     /* in cents */
	s16 wheel;                    /* as it came */
} chan[16];

static u16 age;

#include "tables.h"               /* exp2_t[65], quiet[128], sine[65] */

/* 2 to the power of x, both with 16 bits after the point */
static s32 exp2(s32 x)
{
	s32 i = x >> 16;
	u32 f = x & 0xffff, n = f >> 10;
	s32 a = exp2_t[n];
	s32 m = 65536 + a + (mul(exp2_t[n + 1] - a, f & 1023) >> 10);
	return i >= 0 ? m << i : i < -17 ? 0 : m >> -i;
}

/* Sixteenths of a centibel down, to 65536 for none */
static s32 gain(s32 att)
{
	if (att <= 0) return 65536;
	if (att > 18000) return 0;
	return exp2(-mul(att, 68));
}

static void filter(struct voice *v, volatile u32 *p)
{
	s32 fc = v->z.fc + mulh(v->menv, v->z.menv_fc), y;
	u32 q;
	/* Over 8kHz there is hardly any music left to take away. */
	if (fc > 12000) { p[5] = 0x80000000u; return; }
	if (fc < 1500) fc = 1500;
	if (fc > 11180) fc = 11180;       /* as high as it goes and stays stable */
	/* 2 pi 8.176/fs is 105.25 in these units, and then the sine */
	y = exp2((mul(fc, 874) >> 4) - 608322);
	y -= mulh(mulh(y, y), mulh(y, 2731));
	q = mulh(gain(v->z.q << 6), 23170);
	p[5] = q << 16 | (u32)y;
}

static void update(struct voice *v, volatile u32 *p)
{
	struct channel *c = &chan[v->ch];
	s32 cents = v->cents + c->bend, depth = v->z.lfo_pitch, g, pan;
	if (v->z.menv_pitch) cents += mulh(v->menv, v->z.menv_pitch);
	if (c->mod) depth += mul(c->mod, 26) >> 6;
	if (depth) {
		s32 t = v->lfo;               /* a triangle that begins at nought */
		t = t < 16384 ? t : t < 49152 ? 32768 - t : t - 65536;
		cents += mulh(t << 2, depth);
	}
	if (cents > 5900) cents = 5900;   /* 32 times is all there is */
	p[3] = exp2(mul(cents, 3495) >> 6);

	g = gain(v->base + v->att + quiet[c->vol] + quiet[c->expr]);
	if (v->stage == DELAY) g = 0;
	if (v->stage == ATTACK) g = mulh(g, v->level);
	g >>= 1;
	pan = v->z.pan + (mul(c->pan - 64, 25) >> 4);
	pan = pan < -100 ? 0 : pan > 100 ? 200 : pan + 100;
	pan = mul(pan, 21) >> 6;
	if (pan > 64) pan = 64;
	p[4] = (u32)mulh(g, sine[pan]) << 16 | mulh(g, sine[64 - pan]);
	if (v->z.menv_fc) filter(v, p);
}

/* How far down the voice is now, all of it: 1/16 cB */
static s32 loudness(struct voice *v)
{
	struct channel *c = &chan[v->ch];
	return v->base + v->att + quiet[c->vol] + quiet[c->expr];
}

static void release(struct voice *v)
{
	if (v->stage == FREE || v->stage == RELEASE) return;
	if (v->stage == DELAY) v->att = 16000;
	if (v->stage == ATTACK) {
		/* The same loudness as decibels: 6 for every halving */
		u32 l = v->level | 1;
		s32 a = 0;
		while (l < 32768) { l <<= 1; a += 963; }
		v->att = a + ((65536 - l) >> 5);
	}
	v->stage = RELEASE;
	v->mstage = RELEASE;
}

static void stop(struct voice *v, volatile u32 *p)
{
	v->stage = FREE;
	p[0] = 0;
}

static void tick(void)
{
	struct voice *v = voice;
	volatile u32 *p = VOICE;
	u32 gone = ENDED, n;
	for (n = 0; n < VOICES; n++, v++, p += 8, gone >>= 1) {
		if (v->stage == FREE) continue;
		if (gone & 1) { stop(v, p); continue; }
		switch (v->stage) {
		case DELAY:
			if (v->vwait) { v->vwait--; break; }
			v->stage = ATTACK;
			/* fall through */
		case ATTACK: {
			u32 l = v->level + v->z.vattack;
			if (l < 65535) { v->level = l; break; }
			v->stage = HOLD;
			v->vwait = v->z.vhold;
			break;
		}
		case HOLD:
			if (v->vwait) { v->vwait--; break; }
			v->stage = DECAY;
			/* fall through */
		case DECAY:
			v->att += v->z.vdecay;
			if (v->att > v->z.vsustain) v->att = v->z.vsustain;
			break;
		default:
			v->att += v->z.vrelease;
		}
		/* 84dB down nobody hears it, and the voice is wanted elsewhere */
		if (v->stage >= DECAY && (v->att >= 16000 || loudness(v) >= 13440)) { stop(v, p); continue; }

		switch (v->mstage) {
		case DELAY:
			if (v->mwait) { v->mwait--; break; }
			v->mstage = ATTACK;
			/* fall through */
		case ATTACK:
			v->menv += v->z.mattack;
			if (v->menv < 65535) break;
			v->menv = 65535;
			v->mstage = HOLD;
			v->mwait = v->z.mhold;
			break;
		case HOLD:
			if (v->mwait) { v->mwait--; break; }
			v->mstage = DECAY;
			/* fall through */
		case DECAY:
			v->menv -= v->z.mdecay;
			if (v->menv < v->z.msustain) v->menv = v->z.msustain;
			break;
		default:
			v->menv -= v->z.mrelease;
			if (v->menv < 0) v->menv = 0;
		}
		if (v->z.lfo_delay) v->z.lfo_delay--;
		else v->lfo += v->z.lfo_rate;
		update(v, p);
	}
}

static void start(u32 ch, u32 key, u32 vel, u32 at)
{
	struct voice *v = voice, *best = voice;
	volatile u32 *p = VOICE, *q = VOICE;
	u32 n, most = 0, *d;
	const volatile u32 *s = (const volatile u32 *)at;

	/* A free one. Failing that one that is dying, then one only the pedal
	   holds, then one still playing: of them the quietest, and of those
	   the oldest. Never one this same note has just started. */
	for (n = 0; n < VOICES; n++, v++, q += 8) {
		u32 score, l, a;
		if (v->stage == FREE) { best = v; p = q; break; }
		if (v->age == age) continue;
		l = loudness(v);
		if (l > 65535) l = 65535;
		a = (u16)(age - v->age);
		if (a > 63) a = 63;
		score = (v->stage == RELEASE ? 3u : v->held ? 2u : 1u) << 24 | l << 6 | a;
		if (score >= most) { most = score; best = v; p = q; }
	}
	v = best;
	p[0] = 0;

	for (n = 4, d = (u32 *)&v->z; n < 15; n++) *d++ = s[n];
	if (v->z.excl) {
		struct voice *o = voice;
		for (n = 0; n < VOICES; n++, o++)
			if (o != v && o->stage != FREE && o->ch == ch && o->z.excl == v->z.excl
			    && o->age != age) {
				release(o);
				o->z.vrelease = 2000;     /* 32ms */
			}
	}
	v->ch = ch;
	v->key = key;
	v->held = 0;
	v->stage = v->mstage = DELAY;
	v->vwait = v->z.vdelay;
	v->mwait = v->z.mdelay;
	v->level = 0;
	v->att = 0;
	v->menv = 0;
	v->lfo = 0;
	v->age = age;
	v->base = (v->z.atten << 4) + (v->z.q << 5) + quiet[vel];
	v->cents = v->z.cents + mul(key, v->z.scale);
	if (!v->z.vdelay) {
		/* Most begin at once, and should not wait for the tick. */
		v->stage = ATTACK;
		v->level = v->z.vattack;
		if (v->level == 65535) { v->stage = HOLD; v->vwait = v->z.vhold; }
	}
	p[1] = s[2];
	p[2] = s[3];
	filter(v, p);
	update(v, p);
	n = s[1];
	v->gen ^= 1;
	p[0] = 0x80000000u | (n >> 31) << 30 | (u32)v->gen << 29 | (n & 0x3fffff);
}

/* The same key again lets the last of it go, whatever the pedal says */
static void note_off_now(u32 ch, u32 key)
{
	struct voice *v = voice;
	u32 n;
	for (n = 0; n < VOICES; n++, v++)
		if (v->stage != FREE && v->ch == ch && v->key == key) release(v);
}

static void note_on(u32 ch, u32 key, u32 vel)
{
	u32 n = chan[ch].prog + (ch == DRUMS ? 128 : 0);
	u32 e = *(const volatile u32 *)(BANK + 16 + (n << 2));
	u32 at = BANK + 0x410 + ((e & 0xffff) << 6);
	note_off_now(ch, key);
	age++;
	for (n = e >> 16; n; n--, at += 64) {
		u32 w = *(const volatile u32 *)at;
		if (key >= (w & 255) && key <= ((w >> 8) & 255) &&
		    vel >= ((w >> 16) & 255) && vel <= (w >> 24))
			start(ch, key, vel, at);
	}
}

static void note_off(u32 ch, u32 key)
{
	struct voice *v = voice;
	u32 n;
	for (n = 0; n < VOICES; n++, v++)
		if (v->stage != FREE && v->stage != RELEASE && v->ch == ch && v->key == key) {
			if (chan[ch].pedal) v->held = 1;
			else release(v);
		}
}

static void all_off(u32 ch, u32 quick)
{
	struct voice *v = voice;
	u32 n;
	for (n = 0; n < VOICES; n++, v++)
		if (v->stage != FREE && v->ch == ch) {
			release(v);
			if (quick) v->z.vrelease = 2000;
		}
}

static void controllers(struct channel *c)
{
	c->expr = 127;
	c->mod = c->pedal = 0;
	c->rpn_l = c->rpn_h = 127;
	c->bend = c->wheel = 0;
}

static void reset(void)
{
	u32 n;
	for (n = 0; n < 16; n++) {
		struct channel *c = &chan[n];
		all_off(n, 1);
		controllers(c);
		c->prog = 0;
		c->vol = 100;
		c->pan = 64;
		c->range = 2;
	}
}

static void bend(struct channel *c)
{
	c->bend = mul(c->wheel, mul(c->range, 100)) >> 13;
}

static void control(u32 ch, u32 n, u32 x)
{
	struct channel *c = &chan[ch];
	struct voice *v = voice;
	switch (n) {
	case 1:   c->mod = x; break;
	case 6:
		if (!c->rpn_l && !c->rpn_h) { c->range = x > 24 ? 24 : x; bend(c); }
		break;
	case 7:   c->vol = x; break;
	case 10:  c->pan = x; break;
	case 11:  c->expr = x; break;
	case 64:
		c->pedal = x >= 64;
		if (c->pedal) break;
		for (n = 0; n < VOICES; n++, v++)
			if (v->held && v->ch == ch) { v->held = 0; release(v); }
		break;
	case 98: case 99:  c->rpn_l = c->rpn_h = 127; break;
	case 100: c->rpn_l = x; break;
	case 101: c->rpn_h = x; break;
	case 120: all_off(ch, 1); break;
	case 121: controllers(c); break;
	case 123: case 124: case 125: case 126: case 127: all_off(ch, 0); break;
	}
}

static void byte(u32 b)
{
	static u8 status, have, first, sys[8];
	u32 ch = status & 15;
	if (b >= 0xf8) return;
	if (b >= 0x80) {
		/* The end of something for us all: GM on, GS reset, XG on */
		if (b == 0xf7 && status == 0xf0 &&
		    ((sys[0] == 0x7e && sys[2] == 9) ||
		     (sys[0] == 0x41 && sys[2] == 0x42 && sys[4] == 0x40 && sys[5] == 0 && sys[6] == 0x7f) ||
		     (sys[0] == 0x43 && sys[2] == 0x4c && sys[3] == 0 && sys[5] == 0x7e)))
			reset();
		status = b;
		have = 0;
		return;
	}
	if (status == 0xf0) { if (have < 8) sys[have++] = b; return; }
	if (status < 0x80 || status > 0xf0) return;
	if (!have && (status & 0xe0) != 0xc0) { first = b; have = 1; return; }
	have = 0;
	switch (status >> 4) {
	case 8:  note_off(ch, first); break;
	case 9:  if (b) note_on(ch, first, b); else note_off(ch, first); break;
	case 11: control(ch, first, b); break;
	case 12: chan[ch].prog = b; break;
	case 14: chan[ch].wheel = (b << 7 | first) - 8192; bend(&chan[ch]); break;
	}
}

void main(void)
{
	u8 seen;
	u32 n;
	/* After a reset of the machine the memory is as it was */
	for (n = 0; n < VOICES; n++) { voice[n].stage = FREE; VOICE[n << 3] = 0; }
	/* Until the bank reads as one, looking now sooner, now later. Without
	   one this is as far as it goes. */
	for (n = 0; *(const volatile u32 *)BANK != 0x31424653; n ^= 1) LATE = n;
	reset();
	seen = TICKS;
	for (;;) {
		u32 b = RX;
		if (b & 256) { RX = 0; byte(b & 255); }
		if ((u8)TICKS != seen) { seen++; tick(); }
	}
}

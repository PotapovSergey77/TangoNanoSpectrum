// Real firmware, real commands: starts the card, asks it what memory it
// has, sends it a MOD and writes down what comes out of the DACs.
//   gs.exe gs.bin [file.mod out.wav seconds]
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
#include "Vgs_top.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <vector>
static Vgs_top *t; static uint64_t n = 0;
static std::vector<uint32_t> mem(1 << 19, 0xdeadbeef); static std::vector<uint8_t> flash;
static FILE *wav = 0; static long wavn = 0; static int64_t al = 0, ar = 0; static int ac = 0;
static uint64_t cens = 0, stalls = 0, reads = 0, writes = 0, clip = 0; static int peak = 0;
double sc_time_stamp() { return n; }
static void spi() {
	static int ps = 0, cnt = 0; static uint32_t cmd = 0, ad = 0;
	if (t->f_cs) { cnt = 0; cmd = 0; ps = 0; t->f_so = 1; return; }
	if (t->f_sck && !ps) { if (cnt < 32) cmd = cmd << 1 | t->f_si; cnt++; if (cnt == 32) { if (cmd >> 24 != 3) { puts("bad flash command"); exit(1); } ad = cmd & 0xffffff; } }
	if (!t->f_sck && ps && cnt >= 32) { int k = cnt - 32; uint32_t a = ad + k / 8 - 0x100000; t->f_so = a < flash.size() ? flash[a] >> (7 - k % 8) & 1 : 1; }
	ps = t->f_sck;
}
static void bus() {                                 // 4 to 11 clocks, as the slots fall
	static int w = 0;
	if (t->m_req != t->m_done) {
		if (!w) w = 4 + rand() % 8;
		if (--w == 0) {
			if (t->m_we) { mem[t->m_addr] = t->m_wdata; writes++; t->m_rdata = rand(); } else { t->m_rdata = mem[t->m_addr]; reads++; }
			t->m_done = t->m_req;
		}
	}
}
static void clk() {
	t->clk = 1; t->eval(); spi(); bus(); t->clk = 0; t->eval(); n++;
	stalls += t->stall; cens += t->cen;
	int l = (int16_t)(t->left << 1) >> 1, r = (int16_t)(t->right << 1) >> 1;
	al += l; ar += r;
	if (++ac == 594) { int16_t s[2] = { (int16_t)(al / 594), (int16_t)(ar / 594) }; if (abs(s[0]) > peak) peak = abs(s[0]); if (wav) { fwrite(s, 2, 2, wav); wavn++; } ac = 0; al = ar = 0; }
}
static int io(int a3, int wr, int v) {              // an IO cycle at 3.5MHz
	t->cs = 1; t->a3 = a3; t->din = v; t->wr = wr; t->rd = !wr;
	for (int i = 0; i < 16; i++) clk();
	int r = t->dout; clk(); t->cs = t->wr = t->rd = 0;
	for (int i = 0; i < 40; i++) clk();
	return r;
}
static void until(int bit, int val, const char *what, double s = 3) {
	uint64_t end = n + (uint64_t)(s * 28.5e6);
	while (((io(1, 0, 0) >> bit) & 1) != val) if (n > end) { printf("TIMEOUT: %s, status %02x, PC %04x\n", what, io(1, 0, 0), t->pc); exit(1); }
}
static void cmd(int c) { io(1, 1, c); until(0, 0, "command taken"); }
static int  get() { until(7, 1, "byte from the card"); return io(0, 0, 0); }
static void hdr(FILE *f, long k) {
	uint32_t d = k * 4, v; uint16_t s; fwrite("RIFF", 1, 4, f); v = d + 36; fwrite(&v, 4, 1, f); fwrite("WAVEfmt ", 1, 8, f);
	v = 16; fwrite(&v, 4, 1, f); s = 1; fwrite(&s, 2, 1, f); s = 2; fwrite(&s, 2, 1, f); v = 47980; fwrite(&v, 4, 1, f); v *= 4; fwrite(&v, 4, 1, f);
	s = 4; fwrite(&s, 2, 1, f); s = 16; fwrite(&s, 2, 1, f); fwrite("data", 1, 4, f); fwrite(&d, 4, 1, f);
}
int main(int c, char **v) {
	FILE *f = fopen(v[1], "rb"); int ch; while ((ch = fgetc(f)) != EOF) flash.push_back(ch); fclose(f);
	t = new Vgs_top; t->reset_n = 1; t->go = 0; t->f_so = 1; t->cs = t->rd = t->wr = 0;
	for (int i = 0; i < 100; i++) clk(); t->go = 1;
	while (!t->loaded) clk();
	printf("ROM loaded at %.2f ms, present %d\n", n / 28.5e3, t->present);
	int bad = 0; for (int i = 0; i < 32768; i++) if ((mem[i / 4] >> 8 * (i % 4) & 255) != flash[i + 4]) bad++;
	printf("ROM bytes wrong in memory: %d\n", bad); if (!t->present || bad) return 1;
	uint64_t s0 = n;
	// The flag is cleared on the way into the memory test, so it takes
	// a second command to see the end of it.
	until(0, 0, "reset", 1); io(1, 1, 0x00); for (int i = 0; i < 100000; i++) clk();
	io(1, 1, 0x00); until(0, 0, "start-up", 60);
	printf("firmware up after %.0f ms\n", (n - s0) / 28.5e3);
	cmd(0x20); int a = get(), b = get(), d = get(); printf("RAM for modules: %d bytes\n", a | b << 8 | d << 16);
	cmd(0x23); printf("RAM pages: %d\n", get());
	if (c > 4) {
		std::vector<uint8_t> m; f = fopen(v[2], "rb"); while ((ch = fgetc(f)) != EOF) m.push_back(ch); fclose(f);
		// #30 leaves the handle without the flag: its program reads the
		// data port after writing it, which clears the one for both.
		cmd(0x30); printf("module handle %d\n", io(0, 0, 0));
		cmd(0xd1); for (size_t i = 0; i < m.size(); i++) { io(0, 1, m[i]); until(7, 0, "data taken"); }
		until(7, 0, "last byte"); cmd(0xd2);
		printf("%zu bytes sent at %.2f s\n", m.size(), n / 28.5e6);
		// What the card holds against what was sent, wherever it put it
		io(0, 1, 1); cmd(0x31);
		wav = fopen(v[3], "wb"); hdr(wav, 0); uint64_t s1 = n; cens = stalls = reads = writes = 0; peak = 0;
		while (n < s1 + (uint64_t)(atof(v[4]) * 28.5e6)) clk();
		rewind(wav); hdr(wav, wavn); fclose(wav);
		printf("played: %.2fMHz after waits, stalled %.1f%%, %.2fM line fills/s, %.2fM writes/s, peak %d\n", cens / (double)(n - s1) * 28.5, 100.0 * stalls / (n - s1), reads / atof(v[4]) / 1e6, writes / atof(v[4]) / 1e6, peak);
		cmd(0x60); printf("song position %d\n", get());
	}
	return 0;
}

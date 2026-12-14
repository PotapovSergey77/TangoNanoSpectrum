// ZX Spectrum for the Sipeed Tang Nano 20K (GW2AR-LV18QN88C8/I7)
//
// Adapted from spectrum_mist.v (Copyright (c) 2009-2011 Mike Stirling,
// MiST port by the mist-board project).
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
//
// This is the EP4CE6E22C8 (OMDAZZ / RZ-EasyFPGA A2.2) version moved to
// another board, and the machine in it is the same one: the SDRAM arbiter
// shared by the CPU and video, turbo, the contention model, the choice
// between 48K, 128K/+2, +2A/+3 and Pentagon, DivMMC, the Z-Controller and
// the virtual floppies. Comments that speak of "the board" and of things
// measured on it mean that one.
//
// What is different here:
//   - 27MHz crystal and two PLLs (pll_tn20k.v). The machine's clock is
//     28.5MHz with whole slots dropped to get 28 or 28.375 (clocks.v).
//   - The 64Mbit SDRAM is inside the FPGA's package and 32 bits wide
//     (sdram_tn20k.v). Its ports must keep exactly the names below: the
//     tools find the bonded pads by them.
//   - HDMI instead of VGA, through a framebuffer (framebuffer.v,
//     hdmi_out.v).
//   - Sound goes out over HDMI (hdmi_audio.v) and to the board's I2S
//     DAC and amplifier (audio_i2s.v).
//   - The SD card is the board's own slot.
//   - The keyboard is USB, on the board's own connector, through its BL616.
//   - No seven-segment display, and two buttons rather than four.

module tn20k_spectrum #(
	// Simulation only. The boot zeroes 131072 SDRAM locations one per
	// slot, which is 18ms of modelled time - all of it before anything
	// interesting happens. Hardware needs every one of them; a simulator
	// starts its memory from a known value anyway.
	parameter SIM = 0
) (
	input           CLK_27,

	// The two buttons, high while pressed
	input           BTN_S1,     // reset
	input           BTN_S2,     // NMI, same as F12

	output  [5:0]   LED,        // active low

	// The picture goes to one or the other, the two share pins: LCD is
	// defined by build.sh --lcd.
`ifdef LCD
	output          LCD_CLK,
	output          LCD_HS,
	output          LCD_VS,
	output          LCD_DE,
	output          LCD_BL,
	output  [4:0]   LCD_R,
	output  [5:0]   LCD_G,
	output  [4:0]   LCD_B,
`else
	output          tmds_clk_p,
	output          tmds_clk_n,
	output  [2:0]   tmds_d_p,
	output  [2:0]   tmds_d_n,
`endif

	// SDRAM in the package
	output          O_sdram_clk,
	output          O_sdram_cke,
	output          O_sdram_cs_n,
	output          O_sdram_cas_n,
	output          O_sdram_ras_n,
	output          O_sdram_wen_n,
	output  [3:0]   O_sdram_dqm,
	output  [10:0]  O_sdram_addr,
	output  [1:0]   O_sdram_ba,
	inout   [31:0]  IO_sdram_dq,

	// The BL616, which hosts the USB keyboard: usb_keys.v
	input           USB_CSN,
	input           USB_SCK,
	input           USB_MOSI,
	output          USB_MISO,
	output          USB_IRQN,

	output          HP_BCK,
	output          HP_WS,
	output          HP_DIN,
	output          PA_EN,

	output          SD_CS,
	output          SD_SCK,
	output          SD_MOSI,
	input           SD_MISO,

	// MIDI out: what the 128K sends through its AY, idle high
	output          MIDI_TX,

	// The configuration flash, read once for General Sound's ROM
	output          FLASH_CS,
	output          FLASH_SCK,
	inout           FLASH_SI,
	inout           FLASH_SO,
	output          FLASH_WP,
	output          FLASH_HOLD
);
	// 48K ROM in block RAM; the others come off the card into SDRAM.
	localparam MODEL = 0;

	//-------------
	// Signals
	//-------------

	// SDRAM interface
	reg     [7:0]   sdram_di;
	wire    [7:0]   sdram_do;
	wire            sdram_ready;
	reg     [24:0]  sdram_addr;
	reg             sdram_we;
	reg             sdram_oe;

	wire    [18:0]  divmmc_lo_addr;
	wire    [18:0]  divmmc_hi_addr;
	wire    [18:0]  divmmc_addr;
	wire    [19:0]  rom_addr;
	// Combinational, so it always reflects the address the CPU is
	// presenting right now.
	//
	// It used to be registered on vid_clken, i.e. re-sampled only every
	// second clock, which left it lagging cpu_a by up to two clocks.
	// That was harmless while the CPU had a fixed memory slot and the
	// mux read the address live, part way through the slot - the value
	// had caught up by then. The arbiter captures the address at the
	// start of the cycle instead, so it captured the stale one whenever
	// cpu_a had just moved. Stack traffic moves it every few T-states:
	// simulation of a program that fills RAM showed exactly half of all
	// writes landing at the previous address, which is the kind of
	// sparse damage that lets small files load and large ones fail.
	wire    [19:0]  ram_addr;   // assigned below, after ram_page/cpu_a
	wire    [22:0]  cpu_addr;
	wire    [18:0]  vid_addr;
	reg     [7:0]   mem_do;
	// The ESXDOS ROM, like every other, comes out of the flash and is in
	// SDRAM before the CPU runs - see flash_rom.v. esxdos_downloaded
	// only latches true once that has actually finished - NOT
	// unconditionally: address 0x0000 is a DivMMC trap address hit on
	// every single reset, so if this were hardwired true from power-on,
	// DivMMC would page in on the very first boot before the copy had
	// written anything there, running whatever garbage SDRAM happened to
	// power up with.
	reg     [1:0]   esxdos_downloaded = 2'b00;
	wire            divmmc_paged_in;
	wire    [3:0]   divmmc_sram_page;
	wire            divmmc_mapram;
	wire            divmmc_conmem;
	// down: the DivMMC instance needs it to know who owns $3Dxx, and
	// Quartus tolerates using a net before its declaration where
	// ModelSim does not.
	wire            trdos_avail;
	wire            trdos_active;
	reg     [1:0]   romld_slot = 2'd0;
	reg     [1:0]   romld_drive = 2'd0;
	// Same reason: the DivMMC instance above needs to know whether the
	// machine ROM is coming from the slots, and that is decided a
	// thousand lines below.
	reg             rom_from_sd = 1'b0;
	// A Pentagon running its slot ROM, which is the only case where
	// DivMMC has to go away. Declared here and assigned below, where
	// `machine` exists - ModelSim will not take a net used before its
	// declaration even where Quartus does.
	wire            pent_from_sd;
	// Whether DivMMC's six ROM entry points may arm its automapper.
	// Assigned by the DivMMC instance below, where page_rom_sel exists.
	wire            divmmc_entry_ok;
	wire            key_f11;
	wire            key_f8;
	wire            key_f12;
	wire            key_f5;
	wire            key_f6;
	wire            key_f7;
	wire            key_f9;
	wire            key_prtscr;
	wire            key_scroll;
	wire            key_space;
	// CPU speed, set by F1..F4: 0 = 3.5 MHz, 1 = 7, 2 = 14, 3 = 28.
	//
	// The key only asks; the change lands further down, on a slot
	// boundary with no access in flight. Switching the moment the key
	// is pressed corrupted a running BASIC, and it would: the enable
	// pattern changes instantly, but the arbiter is built on the CPU
	// putting MREQ exactly on a slot boundary - which is why the 3.5 MHz
	// enables sit on counts 6 and 14. Change it under an open SDRAM
	// cycle and the address moves out from under it, splitting one
	// transaction across two locations. One byte of BASIC's system
	// variables is enough to break it.
	reg     [1:0]   cpu_speed_req = 2'd0;
	reg     [1:0]   cpu_speed     = 2'd0;
	// Two trims, for the two halves of the border that will not line up
	// together, and both start at zero.
	//
	// The table holds the correct figures and always will: the interrupt
	// is at the published 14336 T-states from the first paper pixel and
	// the contention window is where it is measured to be. At power-up
	// both trims are zero, so what comes up is exactly the untrimmed
	// machine - the reference to judge against. A board that starts
	// somewhere already adjusted gives nothing to adjust FROM.
	//
	// int_trim, Home and End, moves the interrupt and with it the border
	// ABOVE the raster - the only part of the frame drawn straight off
	// the interrupt with nothing to re-align it.
	//
	// io_trim, keypad - and +, moves the IO contention window and with
	// it the border BESIDE and BELOW the raster - that stream passes
	// through the contended area and comes out snapped to the window,
	// which is why the interrupt does not move it and this does.
	//
	// Both count CPU T-states, signed, two pixels a step, and they
	// saturate rather than wrap so the ends of the travel can be felt.
	// Neither reaches Pentagon: video.v drops them both there.
	// Ranges are deliberately far wider than any answer is expected to
	// need: +-200 T-states on the interrupt is nearly a whole line either
	// way, and +-120 on the IO window is half of one. A trim that runs
	// out mid-sweep cannot tell you whether the answer is past its end or
	// not there at all, and both of those have cost a day here already.
	// video.v takes the interrupt trim in hcounter counts, four to a
	// T-state, and the IO window trim in T-states.
	// Both figures live in video.v's tables now. The keys are gone: the
	// machine is set, and a knob that is not needed is a knob that can
	// be nudged.
	wire signed [11:0] int_adj = 12'sd0;
	wire        [7:0]  io_adj  = 8'd0;
	// Which trim the four-digit display is showing, set by whichever trim
	// key was pressed last. A fixed priority used to decide it, and setting
	// a trim the display was not on looked exactly like the keys being
	// dead - see the note by any_trim.
	//   0 = contention window   1 = IO window   2 = interrupt phase
	// Border group phase, on keypad - and +, shown as "b" and the value.
	//
	// 8 is where the birds demo is right on the board. It cannot also be
	// right for the demos that draw the border from a counted loop: at
	// their own best phase, 9, the grid point coincides with the OUT
	// itself - no delay at all, the causal minimum - and they still sit
	// four pixels right. So their write happens two T-states later than
	// it should, while the birds' happens on time.
	//
	// No setting reconciles the two. Both take the interrupt on the same
	// T-state and both answer to this knob identically; the only thing
	// that changes the distance between them is the wrap, and the wrap
	// moves it by a whole group. Four pixels cannot be closed by adding
	// eights, so the difference is in how many T-states each program is
	// charged on the way to its OUT, not in where this grid sits.
	// One knob, two mechanisms behind it, walked as a single number so a
	// press always moves the border the same way.
	//
	// [3:0] is the group phase and [5:4] the output delay in pixel
	// stages. Winding down takes the phase to zero, and the next press
	// wraps it to fifteen and drops a stage - which is a pixel further
	// left, not eight pixels back to the right. That jump is what the
	// phase on its own does when it runs off its floor, and the floor is
	// real: the latch cannot precede the OUT that sets it. The stages
	// after the latch can go, though, and there are three of them.
	//
	// 6'b11_1000 is delay 3, phase 8 - the chain as it always was, and
	// the phase the birds demo is right at. Saturates at both ends
	// rather than wrapping, so the travel has an end you can feel.
	// Border group phase, on Page Up and Page Down, and output delay
	// fixed at zero stages.
	//
	// The phase is the only knob that can move one program's border by a
	// whole group and leave another's alone. It snaps each write to the
	// next group boundary, and two programs whose writes sit at different
	// remainders modulo the group cross that boundary at different
	// settings - where the interrupt moves all of them together and can
	// never separate them.
	//
	// 9 was where the counted-loop demos put their write exactly on a
	// grid point, the causal floor. Two-way and saturating.
	//
	// Measured against a real 48K with btime, which sweeps the T-state
	// of the OUT and shows where the stripe lands: the real machine puts
	// it in place at 14112, ours wanted 14113. One T-state late - our
	// latch was closing after the write the real one still catches.
	//
	// A T-state is four hcounter counts, so the phase moves 9 to 5. That
	// alone would also move the colour four counts - two pixels - to the
	// left on screen, since the latch feeds the picture directly; two
	// stages of pixel delay put it back. The deadline shifts, the
	// position does not.
	//
	// Both of these are Sinclair-only knobs. Pentagon latches on
	// hcounter[0] and forces its own delay of 3, so neither line can
	// reach it.
	// ONE ROW PER MACHINE. 5 and 2 come from btime against a real 48K
	// and are right for the 48K and the 128K, but they were applied to
	// every Sinclair machine and the +2A/+3 started shimmering on the
	// border - which is what a write landing exactly on a sampling
	// instant looks like. That machine keys contention off MREQ rather
	// than off the start of the cycle, so its write sits elsewhere in
	// the T-state and the same phase does not suit it.
	//
	// It keeps 9 and 0, which is where it was and where it was correct.
	//
	// Assigned below, where `machine` exists.
	wire [3:0] bord_phase;
	wire [1:0] bord_delay;
	// Vertical trim: where the frame sits against the raster, stepped by
	// Page Up / Page Down. video.v takes this in sixteenths of a line
	// (INT_VADJ >>> 4), so a step of 16 is exactly one line.
	//
	// Unlike CONT_ADJ this does not touch the contention window - it
	// moves the interrupt, and so the whole frame, up or down. The two
	// are independent knobs: one for where the frame sits, one for where
	// the contention window sits inside it.
	reg  signed [7:0] int_vadj = 8'sd0;
	// F10 cycles the ULA contention model
	// 0 = no contention, 1 = memory only, 2 = memory and IO.
	//
	// Full on at power-up, which is what a real machine does. Judged on
	// the board with a demo that draws border stripes: with memory and
	// IO both contended the stripes line up and run at the right speed.
	// Which lengthened T-states count as internal ones - see cycle_extra
	// below. Declared here, with the other trims, because the block that
	// steps it on Home/End runs long before that point in the file and
	// Quartus was accepting the forward reference without wiring it.
	wire    [1:0]   cont_model = 2'd1;
	// Position of the whole contention window in the line, edges and
	// pattern together, one CPU T-state a step and signed - so 1F is one
	// T-state early, not thirty-one late. Stepped by the board's spare
	// buttons KEY3 and KEY4, sampled slowly so contact bounce does not
	// run it on.
	//
	// This board has no spare buttons, so it stays at zero.
	wire    [4:0]   cont_adj = 5'd0;
	// The same again for the IO window on its own, keypad - and +.
	//
	// Memory contention is exact now - Tact Meter reads what a real
	// machine reads - so anything still displaced cannot be trimmed with
	// cont_adj without breaking what already agrees. And what is still
	// displaced grows along the line: in the squares demo the first edge
	// is out by four pixels and the next by eight. A phase error does
	// not do that; an IO window in the wrong place does, because every
	// port write meets it at a different point in the pattern.
	wire            key_f3;
	wire            key_f4;
	reg             key_f3_d = 1'b0;
	reg             key_f4_d = 1'b0;
	// F10 is the DivMMC automapper switch - see divmmc_armed below.
	wire            key_f10;
	reg             key_f10_d = 1'b0;
	reg             divmmc_armed = 1'b1;
	// The NMI key hands the machine to DivMMC in the state it has at power-up -
	// see divmmc_takeover below.
	reg             divmmc_takeover = 1'b0;
	reg             key_nmi_d = 1'b1;
	wire            key_f1;
	wire            key_f2;
	reg             key_f1_d = 1'b0;
	reg             key_f2_d = 1'b0;
	// Per-row 'a key is held here', for spotting a stuck bit
	wire    [7:0]   kb_row_any;

	// Memory size select: F9 gives 48K, F10 gives 128K. 128K is the
	// default. This only gates the paging register's effect - the 0x7FFD
	// register and the banked RAM at 0xC000 are present either way, and
	// with page_ram_sel forced to 0 the mapping is exactly a 48K
	// machine's. There is no 128K ROM: it needs 32 of this device's 30
	// M9K blocks on its own, which is why the build is 48K-ROM based.
	// ESXDOS reads TRD images with its own driver rather than through
	// TR-DOS, so what those need is the RAM banks, not the 128K ROM.

	// Frame timing select:
	//   F5 Sinclair 48K   F6 Sinclair 128K
	//   F7 Sinclair +2A/+3   F8 Pentagon 128K
	// Geometry and interrupt positions per machine are in video.v,
	// taken from zx-sizif-512. Pentagon 128K is the power-up default.
	//
	// This picks timing only. The ROM is the 48K one in every mode - a
	// 128K ROM needs 32 of this device's 30 M9K blocks on its own - and
	// memory size follows from it. The +2A/+3 differs from
	// 128K in its contention pattern rather than its frame, and
	// contention is not modelled here at all, so F6 and F7 currently
	// produce the same frame; the distinction is wired through so it is
	// there when contention is.
	localparam MACHINE_S48  = 2'd0;
	localparam MACHINE_S128 = 2'd1;
	localparam MACHINE_S3   = 2'd2;
	localparam MACHINE_PENT = 2'd3;
	// Pentagon 128K at power-up.
	reg     [1:0]   machine = MACHINE_PENT;
	assign bord_phase = (machine == MACHINE_S3) ? 4'd9 : 4'd5;
	assign bord_delay = (machine == MACHINE_S3) ? 2'd0 : 2'd2;
	// Memory size follows the machine: 48K has none of it, the other
	// three have 128K. Pentagon can additionally be given 1024K on F9.
	wire            mem128 = (machine != MACHINE_S48);
	// DivMMC stands down for the Pentagon and for nothing else.
	//
	// It used to stand down for any machine running a ROM out of a slot,
	// and the reason written down for that is Pentagon-only: the DivMMC
	// automapper and TR-DOS both trap $3Dxx, and an automapper armed
	// under a Beta can never disarm. A 128K or a +2A/+3 has no Beta and
	// no such fight, and on real hardware those machines run their own
	// ROM with a DivMMC attached quite happily - which is the whole
	// point of the thing.
	//
	// The Z-Controller follows the same signal. It is Proteus's way to
	// the card and exists only on the Pentagon, so keeping the two tied
	// together leaves exactly one owner of the SD lines at any moment -
	// a mux rather than an arbitration, which is how the pin assignment
	// below is written.
	assign pent_from_sd = rom_from_sd & (machine == MACHINE_PENT);
	// The F10 switch is now the only thing DivMMC stands down for.
	//
	// The Pentagon used to stand it down too, and the reason written for
	// that was the $3Dxx fight: an automapper armed under a Beta can
	// never disarm, because its exit stub lives at $1FF8-$1FFF inside a
	// ROM that is no longer mapped. That entry is closed on its own now,
	// by beta_owns_3d - trdos_avail is exactly "Pentagon, slot ROM
	// filled" - so the blanket stand-down was left doing only what
	// divmmc_entry_ok does properly: keeping the other entries from
	// arming under a ROM where those addresses are different code.
	//
	// With it gone, the NMI key reaches ESXDOS from the Pentagon menu the same
	// way it does from the 128 menu. There was never a reason for the
	// two machines to differ from where the user sits.
	//
	// Standing down clears paged_in as well as holding the automapper
	// off, which is what a real switch does - not merely refusing to arm
	// again, but letting go of the map it is already holding.
	wire            divmmc_down = ~divmmc_armed;
	// Declared here rather than beside its use, because the SD pin mux
	// needs it and that sits above the old position.
	// CONMEM forces the DivMMC memory in, automapper or not - that is what
	// bit 7 of the control port is for, and how the firmware reaches its
	// own banks from code running above $4000. divmmc_mcleod.v drives
	// sram_write_n = wr_n unconditionally in CONMEM mode, which only makes
	// sense with the memory actually mapped.
	wire            divmmc_maps = (divmmc_paged_in | divmmc_conmem) & ~divmmc_down;
	reg             ext1024 = 1'b0;   // 128K until F9 asks for the megabyte

	// Master clock - 28.5 MHz, 28 or 28.375 effective
	wire            clk56;
	wire            pll_locked;
	// Explicit power-up value. Cyclone IV registers come out of
	// configuration at 0 regardless, so this changes nothing on hardware
	// - but this register is derived from itself (clock <= ~clock), so
	// without it the whole 28MHz domain is stuck at X in simulation and
	// the design does absolutely nothing.
	wire            clock;
	wire            clk28;
	reg             reset_n;

	// Clock control
	wire            psg_clken;
	wire            cpu_clken;
	wire            mem_clken;
	wire            dio_clken;
	wire            vid_clken;
	wire            clk_ref;
	wire            vid_mem_sync;
	wire            vid_contention;
	wire            vid_contention_io;
	wire            vid_contention_io_next;
	wire            vid_port_ff_active;
	wire    [7:0]   vid_port_ff_data;
	// The CPU's enable after the ULA has had its say - see the contention
	// block further down. Declared here because the CPU instance is above
	// it.
	wire            cpu_clken_gated;
	// one tick per SDRAM cycle boundary - the arbiter's decision point
	wire            slot_tick;
	// which byte video is asking for right now: 0 = pixels, 1 = attribute
	wire            vid_req_step;
	wire            vid_req_gen;
	wire            vid_stale;
	// arbiter -> video handshake (driven in the arbiter block below,
	// declared here because the video instance reads them first)
	reg     [7:0]   vid_do = 8'd0;
	reg             vid_data_valid = 1'b0;
	reg             vid_data_step = 1'b0;
	reg             vid_data_gen = 1'b0;
	reg             vid_req_ack = 1'b0;

	// Address decoding
	wire            ula_enable; // all even IO addresses
	wire            rom_enable; // 0x0000-0x3FFF
	wire            ram_enable; // 0x4000-0xFFFF
	// 128K extensions
	wire            page_enable; // A15 and A1 clear; A14 set on +2A/+3, A0 on 48K
	wire            psg_enable; // all odd IO addresses with A15 set and A1 clear
	// +3 extensions
	// MMC
	wire            divmmc_enable; // A7-A4 = "1110"
	wire            kempston_enable; // A7-A0 = "00011111"

	// 128K paging register (with default values for systems that don't have it)
	wire            page_rom_sel; // bit 4
	wire            page_shadow_scr; // bit 3
	// Six bits: three from the 128K paging register, three more from the
	// Pentagon 1024 extension in bits 7:5 of the same port.
	wire    [5:0]   page_ram_sel;

	// +3 extensions (with default values for systems that don't have it)
	// +2A/+3 port $1FFD. Declared here and driven far below, next to the
	// $7FFD register it belongs with: rom_enable and ram_page are above
	// that point, and a name used before it is declared quietly becomes
	// an implicit one-bit net instead of an error.
	reg             plus3_special;   // bit 0: all of $0000-$FFFF is RAM
	reg     [1:0]   plus3_page;      // bits 2:1: which RAM configuration

	// RAM bank actually being accessed
	wire    [5:0]   ram_page;

	// CPU signals
	wire            cpu_wait_n;
	// Held low for the span of one DivMMC SPI transfer - see divmmc.v's
	// wait_n. ANDed with the arbiter's own wait below to make the signal
	// T80 actually sees; cpu_wait_n itself keeps its name and meaning
	// (the SDRAM arbiter alone) everywhere else in this file. Declared
	// here, ahead of the T80 instance that reads it: Quartus accepts
	// use-before-declaration, ModelSim does not.
	wire            divmmc_wait_n;
	wire    [2:0]   cpu_mc;
	wire    [2:0]   cpu_ts;
	wire            cpu_io_cyc;
	wire            cpu_idle_cyc;
	wire            cpu_wait_all_n;
	wire            cpu_irq_n;
	wire            cpu_nmi_n;
	wire            cpu_busreq_n;
	wire            cpu_m1_n;
	wire            cpu_mreq_n;
	wire            cpu_ioreq_n;
	wire            cpu_rd_n;
	wire            cpu_wr_n;
	wire            cpu_rfsh_n;
	wire            cpu_halt_n;
	wire            cpu_busack_n;
	wire    [15:0]  cpu_a;
	wire    [7:0]   cpu_di;
	wire    [7:0]   cpu_do;

	// ULA port signals
	wire    [7:0]   ula_do;
	wire    [2:0]   ula_border;
	wire            ula_ear_out;
	wire            ula_mic_out;
	wire            ula_ear_in;

	// ULA video signals
	wire    [12:0]  vid_a;
	wire            vid_rd_n;
	wire            vid_wait_n;
	wire    [3:0]   vid_r_out;
	wire    [3:0]   vid_g_out;
	wire    [3:0]   vid_b_out;
	wire            vid_vsync_n;
	wire            vid_hsync_n;
	wire            vid_csync_n;
	wire            vid_hcsync_n;
	wire            vid_irq_n;
	wire            vid_scanline;

	// Keyboard
	wire    [4:0]   keyb;

	// Sound (PSG default values for systems that don't have it)
	wire    [7:0]   psg_do;
	wire            psg_bdir;
	wire            psg_bc1;

	// DIVMMC interface
	wire    [7:0]   divmmc_do;

	wire            divmmc_sclk;
	wire            divmmc_mosi;
	wire            divmmc_miso;
	wire            divmmc_cs;

	//--------------------------------
	// Clocks - see pll_tn20k.v
	//--------------------------------
	wire mach_locked, hdmi_locked;
	wire clk_ser, clk_pix;

	pll_machine pll (
		.clk27(CLK_27),
		.clk57(clk56),
		.clk57_sd(O_sdram_clk),
		.clk28(clk28),
		.locked(mach_locked)
	);
`ifdef LCD
	assign clk_pix     = CLK_27;     // needs no PLL
	assign clk_ser     = 1'b0;
	assign hdmi_locked = mach_locked;
`else
	pll_hdmi pllh (
		.clk27(CLK_27),
		.clk135(clk_ser),
		.clk_pix(clk_pix),
		.locked(hdmi_locked)
	);
`endif

	// Into the domain it is used in, and not before it has held a while.
	reg [7:0] lock_cnt = 8'd0;
	reg       lock_ok  = 1'b0;
	always @(posedge clock or negedge mach_locked) begin
		if (mach_locked == 1'b0) begin
			lock_cnt <= 8'd0;
			lock_ok  <= 1'b0;
		end else if (lock_cnt != 8'hff)
			lock_cnt <= lock_cnt + 8'd1;
		else
			lock_ok <= 1'b1;
	end
	assign pll_locked = lock_ok;

	// The 128K, +2, +2A and +3 take their clock from the PAL subcarrier
	// times four over five, 3.546895MHz at the CPU, where the 48K and
	// Pentagon have 3.5 from a 14MHz crystal. clocks.v makes the one or
	// the other out of the same PLL output.
	wire want_128 = (machine == MACHINE_S128) | (machine == MACHINE_S3);

	assign clock = clk28;

	// The four clocks of a dropped slot, and the SDRAM cycle that goes
	// with them. A cycle boundary at which the arbiter gets no tick leads
	// into a cycle nobody asked for; flagged on the same edge cur_own
	// would have changed on, so the controller sees it the same way.
	wire       hold;
	wire       slot_tick_all;
	reg        sdram_skip = 1'b0;
	always @(posedge clock)
		if (slot_tick_all == 1'b1) sdram_skip <= ~slot_tick;

	// Clock enable logic
	clocks clken (
		.CLK(clock),
		.nRESET(pll_locked),
		.MREQ(~cpu_mreq_n | ~cpu_ioreq_n),
		.SPEED(cpu_speed),
		.CLKEN_PSG(psg_clken),
		.CLKEN_CPU(cpu_clken),
		.CLKEN_MEM(mem_clken),
		.CLKEN_DIO(dio_clken),
		.CLKEN_VID(vid_clken),
		.VID_MEM_SYNC(vid_mem_sync),
		.CLK_REF(clk_ref),
		.CLKEN_SLOT(slot_tick),
		.RATE128(want_128),
		.HOLD(hold),
		.CLKEN_SLOT_ALL(slot_tick_all)
	);

	// SDRAM
	wire        gsm_req, gsm_we, gsm_done;
	wire [18:0] gsm_addr;
	wire [31:0] gsm_din, gsm_dout;
	sdram_tn20k sdr (
		// RAM chip
		.sd_data(IO_sdram_dq),
		.sd_addr(O_sdram_addr),
		.sd_dqm(O_sdram_dqm),
		.sd_cs(O_sdram_cs_n),
		.sd_ba(O_sdram_ba),
		.sd_we(O_sdram_wen_n),
		.sd_ras(O_sdram_ras_n),
		.sd_cas(O_sdram_cas_n),

		// General Sound, in bank 3
		.b_req(gsm_req),
		.b_we(gsm_we),
		.b_addr(gsm_addr),
		.b_din(gsm_din),
		.b_dout(gsm_dout),
		.b_done(gsm_done),

		// System
		.clk(clk56),
		.clkref(clk_ref),
		.init(~pll_locked),

		// cpu interface
		.din(sdram_di),
		.dout(sdram_do),
		.ready(sdram_ready),
		.addr(sdram_addr),
		.we(sdram_we),
		.oe(sdram_oe),

		// Refresh comes every 16 T-states, which divides the 48K's 69888
		// and Pentagon's 71680 exactly - so on those two it steals the
		// same cycles in every frame and no program can see it. It does
		// not divide the 128K's 70908: the phase walks 12 T a frame, and
		// what a program timing its border sees is 4 T of jitter, eight
		// pixels, cycling over four frames.
		//
		// So those two machines - and only those - restart the refresh
		// count at the top of each frame. Elsewhere this line is a
		// constant 1 and the schedule is untouched.
		.refresh_sync(vid_vsync_n | ~want_128)
	);
	// SDRAM clock always enabled
	assign O_sdram_cke = 1'b1;

	//--------------------------------------------------------------
	// Filling the SDRAM at power-up, with the CPU held in reset and off
	// the bus: first the DivMMC pages to zero, then every ROM out of the
	// flash.
	//--------------------------------------------------------------
	//
	// The controller says when it is done now. Counting 36us here was
	// enough for an initialisation that took four; this one waits out
	// the chip's 200us first.
	reg         boot_ready_s     = 1'b0;
	reg         boot_settle_done = 1'b0;
	always @(posedge clock) begin
		boot_ready_s     <= sdram_ready & pll_locked;
		boot_settle_done <= boot_ready_s;
	end

	reg         boot_zero_active = 1'b1;
	wire        from_ok;         // every ROM is in, see below

	// ZERO FIRST, THEN COPY. The zeroing covers DivMMC RAM pages 0 to 15
	// as {2'b11, 2'b01, page, offset}, and ESXDOS's second copy goes to
	// {2'b11, 6'b010011, offset} - which for page 3 is the same eight
	// leading bits, 11010011. The other way round the copy carefully
	// seeded bank 3 with the image and the zeroing then wiped it.
	//
	// Nothing noticed because nothing used bank 3: MAPRAM was never set.
	// The moment it was, $0000-$1FFF became eight kilobytes of zeros and
	// the machine came up with a black screen.

	// Zeroing the DivMMC sram pages (see below for why).
	reg  [16:0] boot_zero_addr   = 17'd0;
	wire        boot_zero_wr = boot_zero_active & boot_settle_done;

	// And then an empty TR-DOS disk in A, B and C: the first nine sectors
	// of each, all zero but for the info block that ends the ninth - first
	// free sector 0 of track 1, 80 tracks double sided, no files, 2544
	// sectors free, and $10 for TR-DOS. romload used to lay them down, and
	// with the ROMs coming from the flash nobody runs it any more. TR-DOS
	// cannot do it: its WRITE TRACK writes nothing here, see bdi.v. Only at
	// power-up, so what is on the disks outlives a reset.
	//
	// D is left alone, as romload left it.
	reg  [1:0]  boot_fmt = 2'd0;         // 0 the pages, 1 to 3 drives A to C
	wire [22:0] boot_fmt_addr = {3'd1 + {1'b0, boot_fmt}, 8'd0, boot_zero_addr[11:0]};
	reg  [7:0]  boot_fmt_byte;
	always @* begin
		boot_fmt_byte = 8'h00;
		if (boot_zero_addr[11:5] == 7'h47)   // $8E0 to $8FF
			case (boot_zero_addr[4:0])
				5'd2:    boot_fmt_byte = 8'h01;
				5'd3:    boot_fmt_byte = 8'h16;
				5'd5:    boot_fmt_byte = 8'hf0;
				5'd6:    boot_fmt_byte = 8'h09;
				5'd7:    boot_fmt_byte = 8'h10;
				5'd0, 5'd1, 5'd4, 5'd8, 5'd9, 5'd19, 5'd20, 5'd31: ;
				default: boot_fmt_byte = 8'h20;
			endcase
	end

	// Advance exactly one byte per CPU slot, at the end of the slot.
	//
	// This was previously gated on `mem_clken`, which looks like a slow
	// per-slot tick but is not: clocks.v holds CLKEN_MEM high for three
	// consecutive 56MHz clocks (counter 7, 8 and 9), so a
	// `posedge clock, if (mem_clken)` block fires three times back to
	// back and the address ran three bytes ahead inside a single slot.
	// sdram_tn20k.v needs the address stable across its whole 8-clock
	// RAS->CAS sequence, so the row it opened and the column it wrote
	// belonged to different addresses. Together with the write address
	// being delayed a tick while the ROM data behind it was not, every
	// byte landed several bytes away from where it belonged - confirmed
	// on hardware, where reading the image back gave 0x01 at offset 0
	// (the value from offset 5/6) instead of 0xF3.
	//
	// Keying off cpu_cycle instead gives the same address/data stability
	// discipline the CPU's own SDRAM accesses get.
	always @(posedge clock) begin
		// Not once the ROMs are in: one of them is among those pages.
		if (pll_locked == 1'b0 && from_ok == 1'b0) begin
			boot_zero_active    <= 1'b1;
			boot_zero_addr      <= 17'd0;
			boot_fmt            <= 2'd0;
		end else begin
			if (slot_tick == 1'b1
			    && boot_zero_active == 1'b1
			    && boot_settle_done == 1'b1) begin
				// Clear the 16 DivMMC sram pages BEFORE the ROM copy runs.
				//
				// ESXDOS keeps tables in this window and expects to find
				// zeroed entries in them. Launching a TRD hangs without
				// this: the ROM scans a table at 0x2C00 in steps of 40
				// bytes looking for a zero byte, and since only the low
				// address byte is incremented the search wraps inside one
				// 256-byte page and never terminates if no zero is there.
				// Observed directly on hardware - the CPU sat in the loop
				// at 0x034C-0x0354 with the DivMMC ROM paged in. Real
				// DivMMC SRAM powers up arbitrarily too, so this is the
				// sort of thing that works by luck rather than by design.
				if (boot_zero_addr == (boot_fmt != 2'd0 ? 17'd2303 :
				                       SIM ? 17'd1023 : 17'd131071)) begin
					boot_zero_addr <= 17'd0;
					boot_fmt       <= boot_fmt + 2'd1;
					if (boot_fmt == 2'd3)
						boot_zero_active <= 1'b0;
				end else
					boot_zero_addr <= boot_zero_addr + 17'd1;
			end
		end
	end

	// The ROMs, out of the flash once the zeroing has left the bus - see
	// flash_rom.v, which says where each goes. The CPU waits in reset
	// for them, and for ever if they are not there: there is nothing for
	// it to run. LED4 stays dark then.
	//
	// The loader's byte is taken on a slot tick and held for the slot,
	// the discipline everything else on this port keeps.
	wire        from_req;
	wire [19:0] from_addr;
	wire [7:0]  from_dout;
	reg         from_wr      = 1'b0;
	reg  [19:0] from_addr_h  = 20'd0;
	reg  [7:0]  from_dout_h  = 8'd0;
	always @(posedge clock) begin
		if (slot_tick == 1'b1) begin
			from_wr <= from_req;
			if (from_req == 1'b1) begin
				from_addr_h <= from_addr;
				from_dout_h <= from_dout;
			end
		end
	end

	// esxdos_downloaded only turns (and stays) on once they are in - see
	// the comment by its declaration for why this can't just be a
	// permanent constant.
	always @(posedge clock) begin
		if (pll_locked == 1'b0)
			esxdos_downloaded <= 2'b00;
		else if (from_ok == 1'b1)
			esxdos_downloaded <= 2'b11;
	end

	// Active low.
	//
	//   LED0  Pentagon 1024K extension on
	//   LED1  HDMI frame locked to the machine's (Scroll Lock)
	//   LED2  DivMMC automapper switched off (F10)
	//   LED3  SD card access
	//   LED4  CPU running (out of reset)
	//   LED5  both PLLs locked
	//
	// The last two would be lit for ever, so they go out five seconds
	// after a reset has ended.
	reg [27:0] led_cnt = 28'd0;
	wire       led_off = (led_cnt == 28'd142500000);
	always @(posedge clock)
		if (reset_n == 1'b0)       led_cnt <= 28'd0;
		else if (led_off == 1'b0)  led_cnt <= led_cnt + 28'd1;
	reg        genlock = 1'b0;   // Scroll Lock, see below
	// The SD lamp goes by the card's own clock, whichever of the two
	// controllers is driving it. It used to show DivMMC's /CS, too short
	// to see, or the Z-Controller's ports and nothing of DivMMC's, and
	// those stretched so far that a long load was not a blink but a lamp
	// left on. Now 37ms lit and 37 dark for as long as bytes are moving,
	// and one blink for a single one.
	reg  [2:0]  sck_s  = 3'd0;
	reg  [20:0] sd_cnt = 21'd0;
	reg         sd_lamp = 1'b0;
	always @(posedge clock) begin
		sck_s <= {sck_s[1:0], SD_SCK};
		if (sd_cnt != 21'd0)
			sd_cnt <= sd_cnt - 21'd1;
		else if (sd_lamp == 1'b1) begin
			sd_lamp <= 1'b0;
			sd_cnt  <= 21'd1054500;
		end else if (sck_s[2] != sck_s[1]) begin
			sd_lamp <= 1'b1;
			sd_cnt  <= 21'd1054500;
		end
	end
	assign LED[3] = ~sd_lamp;
	assign LED[2] = divmmc_armed;
	assign LED[1] = ~genlock;
	assign LED[4] = ~reset_n | led_off;
	assign LED[5] = ~(mach_locked & hdmi_locked) | led_off;
	assign LED[0] = ~ext1024;

	// ULA "ear" input (tape in) - no tape hardware on this board, keep idle
	assign ula_ear_in = 1'b1;

	// The two buttons, sampled every 4.6ms, which is slower than they
	// bounce.
	reg [16:0] btn_div = 17'd0;
	reg        btn_s1 = 1'b0, btn_s2 = 1'b0;
	always @(posedge clock) begin
		btn_div <= btn_div + 17'd1;
		if (btn_div == 17'd0) begin
			btn_s1 <= BTN_S1;
			btn_s2 <= BTN_S2;
		end
	end
	wire btn_reset, btn_nmi, btn_down, btn_enter;
`ifdef BTN_KEYS
	btn_keys btns (
		.clk(clock), .tick(btn_div == 17'd1), .s1(btn_s1), .s2(btn_s2),
		.down(btn_down), .enter(btn_enter), .nmi(btn_nmi), .reset(btn_reset)
	);
`else
	assign {btn_reset, btn_nmi, btn_down, btn_enter} = {btn_s1, btn_s2, 2'b00};
`endif

	// Keys that step or toggle something have to act on the press, not
	// on the level.
	//
	// The key signals stay high for as long as the key is held, and
	// these blocks run at 28MHz, so a level test fires millions of times
	// per press: the trim jumped to a value set by how long the key was
	// held, and the 1024K toggle below settled wherever it happened to
	// stop. Every position picked with the trim before this was
	// measured with an instrument that did not work.
	reg key_f9_d = 1'b0;
	wire key_f9_press = key_f9 & ~key_f9_d;
	always @(posedge clock) begin
		key_f9_d <= key_f9;
	end

	// F1..F4 pick the CPU speed: 3.5, 7, 14, 28 MHz. They used to trim
	// the interrupt position and line, which was set aside once no trim
	// could satisfy two demos at once - the interrupt now sits at the
	// value the published 14336 T-states give and is not adjustable.
	always @(posedge clock) begin
		key_f1_d <= key_f1;
		key_f2_d <= key_f2;
		if (key_f1 == 1'b1 && key_f1_d == 1'b0)
			cpu_speed_req <= 2'd0;
		else if (key_f2 == 1'b1 && key_f2_d == 1'b0)
			cpu_speed_req <= 2'd1;
		else if (key_f3 == 1'b1 && key_f3_d == 1'b0)
			cpu_speed_req <= 2'd2;
		else if (key_f4 == 1'b1 && key_f4_d == 1'b0)
			cpu_speed_req <= 2'd3;
		key_f3_d <= key_f3;
		key_f4_d <= key_f4;

	end


	// F5..F8 pick the machine. Switching deliberately does NOT reset,
	// so the effect can be watched on a running program.
	always @(posedge clock) begin
		if (key_f5 == 1'b1)
			machine <= MACHINE_S48;
		else if (key_f6 == 1'b1)
			machine <= MACHINE_S128;
		else if (key_f7 == 1'b1)
			machine <= MACHINE_S3;
		else if (key_f8 == 1'b1)
			machine <= MACHINE_PENT;
	end

	// Switching memory size under a running program leaves it with its
	// banks moved out from under it, so it will usually crash - but the
	// switch deliberately does NOT reset the machine, to leave room to
	// experiment. Press F11 to reset when needed.
	// F9 turns the 1024K extension on and off, and only means anything
	// on Pentagon. Leaving Pentagon drops it: the extra pages do not
	// exist on the other machines and leaving them selected would strand
	// whatever is running on a bank it cannot reach.
	always @(posedge clock) begin
		// Pentagon comes up as a plain 128K and F9 asks for the megabyte.
		// It was forced on at every machine change while Proteus needed a
		// RAM disk of its own; Proteus now runs from ROM and wants none, so
		// the extra banks are again something you switch on deliberately.
		if (machine != MACHINE_PENT)
			ext1024 <= 1'b0;
		else if (key_f9_press == 1'b1)
			ext1024 <= ~ext1024;
	end

	// Any of the keys the on-screen line reports on, so pressing one
	// shows the line even when the value it selects is already current.
	// Pressing F8 on a Pentagon changes nothing and should still answer
	// the question the press was asking.
	wire osd_keys = key_f1 | key_f2 | key_f3 | key_f4
	                | key_f5 | key_f6 | key_f7 | key_f8 | key_f9
	                | key_prtscr;   // Print Screen just asks the question
	// Scroll Lock used to choose between 15 and 31kHz. HDMI has no such
	// choice, so it picks whether the HDMI frame is the standard 50Hz one
	// or follows the machine's - see GENLOCK in hdmi_out.v. The LCD always
	// follows, and the key does nothing there.
`ifndef LCD
	reg  key_scroll_d = 1'b0;
	always @(posedge clock) begin
		key_scroll_d <= key_scroll;
		if (key_scroll == 1'b1 && key_scroll_d == 1'b0)
			genlock <= ~genlock;
	end
`endif

	reg  osd_keys_d = 1'b0;
	always @(posedge clock) osd_keys_d <= osd_keys;
	wire osd_poke = osd_keys & ~osd_keys_d;
	// F12, or the board's button S2.
	wire key_nmi     = key_f12 | btn_nmi;
	wire nmi_trigger = key_nmi;

	// CPU
	//
	// T2Write=1 puts a write's WR_n/MREQ_n on the TState==1 edge, the
	// same edge a read or an opcode fetch uses (T80se.v:157/166 against
	// :170). With the core's default T2Write=0 a write asserts MREQ a
	// T-state later than a read does, and since ULA contention here is
	// charged off MREQ going low (cont_mem, below), the delay a program
	// was charged depended on whether it was reading or writing.
	//
	// Measured, by phase of the machine cycle's own T1, against the
	// 6,5,4,3,2,1,0,0 a real 48K charges:
	//     reads   5,4,3,2,1,0,0,6   - one T-state late
	//     writes  4,3,2,1,0,0,6,5   - two T-states late
	//
	// One T-state apart, so no single CONT_ADJ trim can straighten both
	// at once - which is exactly why no trim ever satisfied two demos
	// together. This makes them agree; video.v then takes out the
	// one-T-state lateness they now share.
	T80se #(.T2Write(1)) cpu (
		.RESET_n(reset_n),
		.CLK_n(clock),
		.CLKEN(cpu_clken_gated),
		.WAIT_n(cpu_wait_all_n),
		.INT_n(cpu_irq_n),
		.NMI_n(cpu_nmi_n),
		.BUSRQ_n(cpu_busreq_n),
		.M1_n(cpu_m1_n),
		.MREQ_n(cpu_mreq_n),
		.IORQ_n(cpu_ioreq_n),
		.RD_n(cpu_rd_n),
		.WR_n(cpu_wr_n),
		.RFSH_n(cpu_rfsh_n),
		.HALT_n(cpu_halt_n),
		.BUSAK_n(cpu_busack_n),
		.A(cpu_a),
		.DI(cpu_di),
		.DO(cpu_do),
		.MC(cpu_mc),
		.TS(cpu_ts),
		.IO_CYC(cpu_io_cyc),
		.IDLE_CYC(cpu_idle_cyc)
	);
	// VSYNC interrupt routed to CPU
	// (tested disabling this entirely as a diagnostic - made no
	// difference on real hardware, ruled out)
	//
	// Fed straight to the core. There used to be a resampler here, a
	// register clocking vid_irq_n on the CPU's own enable, on the
	// argument that nIRQ is made in the video domain and its edges land
	// wherever they land inside a T-state.
	//
	// T80 already does exactly that. Its own input stage is
	// `INT_s <= ~INT_n` on CEN, which is this CPU enable, so the edge was
	// being sampled onto the CPU's grid twice and cost a T-state for it.
	// Measured: from this signal to the acknowledge came out 2, 3 and 5
	// T-states over the phases, where a Z80 out of HALT can only ever
	// give 0..3.
	//
	// The shimmer that put the resampler here was really 840ab94's bug:
	// the pulse was a window compared against hcounter, so trimming right
	// clipped it against the end of the line and 128 counts came out as
	// 14. The CPU caught it or missed it by luck. The pulse is counted
	// out by length now and holds its full 32 T-states, which is what
	// that register was covering for.
	//
	// Those two T-states are what 4fac427 and 219544b were cancelling by
	// moving the interrupt in video.v. That worked - it took the birds
	// demo from twelve pixels to four - but it paid for a CPU fault out
	// of the raster geometry, which then no longer matched the published
	// 14336. Fixed here, the geometry can stay at the reference value.
	assign cpu_irq_n = vid_irq_n;
	// ULA contention, after zx-sizif-512's cpu.sv.
	//
	// The ULA holds the CPU while it is fetching, but only when the CPU
	// is touching something the ULA is also using: the contended RAM
	// bank, or an even IO port. Pentagon has no contention at all, which
	// is why its demos can count T-states in the first place.
	//
	// Contended RAM is 0x4000-0x7FFF on every machine, plus the banked
	// window at 0xC000 when the bank paged there is a contended one -
	// odd banks on a 128K, banks 4..7 on a +2A/+3.
	wire cont_page = (machine == MACHINE_S3) ? page_ram_sel[2] : page_ram_sel[0];
	// In an idle machine cycle the ULA sees whatever the CPU last put on
	// the address bus, because a real Z80 leaves it there: the
	// displacement's address through JR's five internal T-states, DE
	// through LDIR's, HL through CPIR's and INIR's, the port through
	// OTIR's, IR after an opcode fetch's refresh. T80 drives PC instead,
	// which is contended whenever the code is - so LDDR at $5B3B was
	// charged against $5B3D where a real machine judges $D00E, which is
	// uncontended, and every block instruction in contended memory came
	// out slow. So the address of the last real bus cycle is kept, and
	// judged in its place.
	reg  [15:0] last_bus_a = 16'h0000;
	always @(posedge clock)
		if (cpu_clken == 1'b1 && (cpu_mreq_n == 1'b0 || cpu_ioreq_n == 1'b0))
			last_bus_a <= cpu_a;
	wire [15:0] cont_a = cpu_idle_cyc ? last_bus_a : cpu_a;
	wire cont_addr = cont_a[14] & (~cont_a[15] | cont_page);
	// The +2A/+3 does not contend IO at all. On the others an IO cycle
	// is charged from the published four-case table, which keys on the
	// port's high byte and on A0:
	//
	//   high byte 0x40..0x7F, A0=0 : C:1, C:3       - two delays
	//   high byte 0x40..0x7F, A0=1 : C:1 four times - four delays
	//   any other high byte,  A0=0 : N:1, C:3       - one delay
	//   any other high byte,  A0=1 : N:4            - none
	//
	// What stood here charged one delay for every even port and nothing
	// for odd ones, which is right for 0xFE - other high byte, A0 zero,
	// one delay - and wrong everywhere else. 0x7FFD is the case it got
	// most wrong: high byte 0x7F is contended and A0 is one, so it is
	// due four delays and was given none, and a 128K demo writes it
	// every frame.
	//
	// Keyed on the microcode's IO_CYC, true from T1, and not on IORQ_n,
	// which T80se registers at the edge ending T1 and so cannot be seen
	// until T2. FUSE settles what the right reference is: it keeps one
	// contention table indexed by the absolute T-state and charges IO at
	// T1 and T2 of the IO cycle (peripherals/ula.c, ula_contend_port_early
	// and _late) out of that same table, on the same phase reference
	// memory uses. The published "IO is a T-state different" is not a
	// second window - it is only where in the cycle the two checks fall.
	//
	// Starting at T1 also stops a second charge nothing had noticed. The
	// walk used to begin in T2, so at T1 of an IO cycle io_cyc was still
	// low and cont_mem below saw an ordinary machine cycle beginning with
	// the port address on the bus. For OUT ($40FE),A - high byte inside
	// the contended page - that charged a memory delay on top of the two
	// the IO table already gives. That is the C:1,C:3 row, the one row
	// this design had never measured.
	wire io_cyc     = cpu_io_cyc & cpu_m1_n & (machine != MACHINE_S3);
	// The port's high byte is contended on the same rule as memory: 0x40-
	// 0x7F always, and 0xC0-0xFF when the bank paged at 0xC000 is a
	// contended one. Only the first half was here, so on a 128K a port
	// in the 0xC000-0xFFFF range was charged nothing where a real
	// machine charges it. No effect on a 48K, where cont_page is 0.
	wire io_hi_cont = cpu_a[14] & (~cpu_a[15] | cont_page);

	// A machine cycle is charged the delay once, at its start, and then
	// runs to its end untouched. These flags remember that this cycle
	// has already paid: they set on the tick the access is finally let
	// through, and clear when the cycle ends and the strobe goes high.
	//
	// The one-tick delay line that used to stand here was not enough.
	// A memory cycle is three T-states and an opcode fetch four, so the
	// mask expired inside the cycle and the CPU was charged again, and
	// again, for the same access. Measured with a loop running out of
	// contended RAM, that cost 98% of every clock enable inside the
	// contention window - the CPU very nearly stopped there, where the
	// published table says it should lose about 44%. That is what made
	// the music drag and the border stripes come out dim.
	//
	// Nothing updates while the CPU is held, since these are clocked by
	// the gated enable, so a hold stays a hold until the window frees.
	// What marks the cycle the ULA charges against.
	//
	// sinclair.wiki.zxnet.co.uk, on the Amstrad gate array: "it applies
	// memory contention only if the MREQ line is active, whereas the
	// 16K/48K ULA applies it under all circumstances". Keying on MREQ is
	// therefore the +2A/+3 rule, and this design applied it to every
	// machine - so 48K and 128K were running a gate array's contention.
	//
	// The early ULA watches the address bus, and the delay lands once
	// per machine cycle because a Z80 only samples WAIT at the end of
	// T2. Here the CPU is held by withholding its clock enable rather
	// than through WAIT_n, and a withheld enable freezes it in any
	// T-state, not just T2 - so the T2 test has to be made explicitly.
	// Without it the CPU is charged again on every T-state of the cycle,
	// which is the old defect that cost 98% of the enables in the window
	// where the table says 44%.
	// The published instruction timings are written as a list of
	// sub-cycles - "pc:4, hl:3, hl:1, hl:3" for INC (HL) - and EVERY one
	// of them is charged, the internal `:1` entries included. That is
	// what "the 16K/48K ULA applies it under all circumstances" means in
	// practice, and it is why the error depends on what the program is
	// executing rather than being a fixed offset: two programs with
	// different instruction mixes have different numbers of internal
	// T-states, so no single window trim can suit both.
	//
	// T80 folds an internal T-state into the machine cycle it follows,
	// making that cycle longer instead of starting a new one. So a
	// sub-cycle boundary is T1, plus any T-state beyond the normal
	// length - beyond 4 for an opcode fetch (MCycle 1), beyond 3 for
	// everything else. INC (HL)'s read comes through as a 4-T-state
	// cycle and is charged twice, PUSH's 5-T-state fetch likewise, while
	// a plain fetch or read is charged once.
	// Charged at T1. Moving this to T2 was tried on the theory that T80
	// might still be showing the previous cycle's address during T1, so
	// that cont_addr would sometimes be tested against the wrong bus
	// value - a per-instruction-sequence error, which is the shape of
	// the remaining fault. **Disproven on hardware**: the only effect was
	// a clean one-T-state shift of everything (a border stripe moved two
	// pixels, exactly one T-state), the striped demo went from perfect to
	// broken, and nothing improved. A pure phase shift with no change in
	// distribution means the address IS valid at T1 and no charge was
	// landing on the wrong address. Do not repeat this.
	wire cycle_first = (cpu_ts == 3'd1);

	// Which lengthened T-states count as internal ones, selectable from
	// the keyboard because the answer has to come off the board and a
	// simulation run costs half an hour.
	//
	// Every variant charges T1 of each machine cycle. They differ only
	// in the extra charge for T-states beyond a cycle's normal length,
	// and T80 produces those for two unrelated reasons: a genuine
	// internal T-state folded onto the cycle - what the published
	// timings write as hl:1 and a real ULA charges - and its own
	// lengthening of interrupt acknowledge and the like, which nothing
	// should charge. The two are indistinguishable from a length test
	// alone, so each combination is offered:
	//
	//   0  none          - one charge per machine cycle
	//   1  all           - every T-state past the normal length
	//   2  non-fetch     - only on cycles other than the opcode fetch
	//   3  fetch only    - only on the opcode fetch
	wire extra_nonm1 = (cpu_mc != 3'd1) && (cpu_ts > 3'd3);
	wire extra_m1    = (cpu_mc == 3'd1) && (cpu_ts > 3'd4);
	wire cycle_extra = (cont_model == 2'd0) ? 1'b0 :
	                   (cont_model == 2'd1) ? (extra_m1 | extra_nonm1) :
	                   (cont_model == 2'd2) ? extra_nonm1 : extra_m1;
	// A machine cycle of nothing but internal T-states is charged on
	// every one of them, not just on T1 and past the third.
	//
	// T80 does not always fold internal T-states onto an access. JR e
	// is "pc:4, pc+1:3, pc+1:1 x5", and T80 runs the five as a machine
	// cycle of their own, with no read and no write. The length test
	// above saw T1, T4 and T5 of it and missed T2 and T3, so a JR in
	// contended memory was charged three of its five checks. Richard
	// Chandler's ttst48 counts T-states to the interrupt and caught it:
	// every test looping on a JR from $5B00 came out short.
	wire cycle_idle = cpu_idle_cyc;
	// The refresh half of M1 has to come out of this.
	//
	// Only the +2A/+3 keys contention off the bare MREQ level; the other
	// machines key off the start of a machine cycle and never meet the
	// problem. A Z80 drives MREQ low twice in an M1 - once for the fetch
	// at PC, once for the refresh - and the refresh carries { I, R } on
	// the bus, which has nothing to do with what the program is touching.
	// mreq_paid does not help: MREQ goes high between the two, so the
	// flag clears and the refresh is charged in its own right.
	//
	// Measured, tb_s3io.v with I set to $FE the way an IM2 demo sets it:
	// every refresh reads fe04, fe05, fe06 - R walking - and every one of
	// them was charged. That is one spurious delay per M1, thousands a
	// frame, and it is why the +2A/+3 looked right only with contention
	// switched off. The board said the same thing before the simulation
	// did: the first held address of each frame was $FExx with the low
	// byte running.
	//
	// No emulator charges it and no real machine does. FUSE contends the
	// M1 fetch as contend_read( pc, 4 ) and never looks at the refresh
	// address at all.
	wire cont_trigger = (machine == MACHINE_S3) ? (~cpu_mreq_n & cpu_rfsh_n)
	                                            : (cycle_first | cycle_extra | cycle_idle);

	// No "already paid" flag on the ULA path, deliberately. It existed
	// because MREQ stays low for two or three T-states, so the level
	// alone re-charged the same access; a T-state test is true for one
	// T-state and clears itself. Worse, the flag would break the case
	// this change is for: two internal T-states in a row must be charged
	// twice, and a paid flag suppresses the second. The hold still ends
	// on its own, because it lasts only while the window is in a delay
	// phase. The +2A/+3 path keeps the flag - it is still keyed on MREQ.
	reg mreq_paid = 1'b0;
	always @(posedge clock) begin
		if (cpu_clken_gated == 1'b1) begin
			if (cpu_mreq_n == 1'b1) mreq_paid <= 1'b0;
			else                    mreq_paid <= 1'b1;
		end
	end

	// An IO cycle walks its delays one T-state at a time rather than
	// taking one hold like a memory access, because the table gives it
	// as many as four of them and they are separate: each waits for the
	// window afresh, so two delays cost more than one twice as long.
	//
	// The walk starts at T1 of the IO machine cycle, off the microcode's
	// IO_CYC rather than off IORQ_n - see io_cyc above. It used to start
	// at IORQ, a T-state later, and every delay sat a T-state later than
	// the table puts it. There were exactly as many, which is why the
	// cost of an OUT looked right while its phase was not.
	//
	// The port is latched at the start: A0 and the high byte have to
	// keep their values through a walk that outlives IORQ itself in the
	// four-delay case.
	reg [2:0] io_seq  = 3'd0;       // 0 = idle, else the delay's index
	reg       io_done = 1'b0;       // this cycle's walk is finished
	reg       io_a0   = 1'b0;
	reg       io_hic  = 1'b0;
	wire      io_start = io_cyc & ~io_done & (io_seq == 3'd0);

	always @(posedge clock) begin
		if (cpu_clken_gated == 1'b1) begin
			if (io_start == 1'b1) begin
				io_seq <= 3'd1;
				io_a0  <= cpu_a[0];
				io_hic <= io_hi_cont;
			end else if (io_seq == 3'd3) begin
				io_seq  <= 3'd0;
				io_done <= 1'b1;
			end else if (io_seq != 3'd0)
				io_seq <= io_seq + 3'd1;

			if (io_cyc == 1'b0)
				io_done <= 1'b0;
		end
	end

	wire [2:0] io_idx = io_start ? 3'd0 : io_seq;
	wire       io_ha0 = io_start ? cpu_a[0]   : io_a0;
	wire       io_hh  = io_start ? io_hi_cont : io_hic;
	// WHICH T-state each delay falls on, not just how many there are.
	// Taken straight off FUSE's periph.c:writeport(), which is
	//
	//   ula_contend_port_early:  if page contended, check;  then +1
	//   ula_contend_port_late:   if A0==0, check, +2
	//                            else if page contended, check,+1,
	//                                 check,+1, check
	//                            else +2
	//   then +1
	//
	// so the four rows fall out as:
	//
	//   page contended, A0=0 : T1, T2                 - C:1, C:3
	//   page contended, A0=1 : T1, T2, T3, T4         - C:1 four times
	//   page plain,     A0=0 : T2 only                - N:1, C:3
	//   page plain,     A0=1 : none                   - N:4
	//
	// The ULA-port check is the LATE one and belongs on T2. It used to
	// sit on T1 here, which is right for nothing and wrong for the one
	// case that matters most: OUT ($xxFE),A with the high byte outside
	// the contended page is the N:1,C:3 row, and it is what every demo
	// drawing the border does. A T-state early on that check draws the
	// delay from the wrong step of the 6,5,4,3,2,1,0,0 group.
	wire       io_point = (io_idx == 3'd0) ? io_hh :
	                      (io_idx == 3'd1) ? (io_hh | ~io_ha0) :
	                                         (io_hh & io_ha0);

	// The MREQ term is not optional either. Without it the address bus
	// alone asks for contention, and a Z80 leaves the last address on
	// the bus through the internal T-states that follow an access.
	wire cont_mem = ~io_cyc & cont_trigger & cont_addr
	                & ((machine == MACHINE_S3) ? ~mreq_paid : 1'b1);
	wire cont_io  = (io_start | (io_seq != 3'd0)) & io_point;
	// One window for both memory and IO. It is worth recording why,
	// because the opposite looks plausible: a real Z80 puts MREQ in T1
	// and IORQ in T2, so it seems as though the two would need windows a
	// T-state apart. They do not, because T80se raises MREQ a T-state
	// late (on the edge ending T1, so first visible in T2) and IORQ on
	// time - which lands both of them in T2 here, once T2Write=1 has
	// moved a write's onto the same edge as a read's.
	//
	// Measured, on this build, with a loop containing both a contended
	// read and a contended OUT so the two share a phase reference: both
	// follow the same rule on every sample with real statistics behind
	// it - read 5.8 where 6 is due and 0.0 where 0 is, IO 4.9 where 5 is
	// due and 4.0 where 4 is. Splitting the window was tried and put a
	// T-state of difference between them that the hardware does not
	// have.
	//
	// F10 turns contention off, to tell whether the model is what makes
	// border stripes spread out from the middle of the screen: a demo's
	// loop taking longer than it should stretches everything it draws.
	// Memory and IO take their delay from windows a T-state apart now:
	// memory is charged against the machine cycle's own T1, IO against
	// IORQ, which a Z80 puts in T2. See the comment by CONTENTION_IO in
	// video.v - measured, IO was coming out a T-state short of the
	// published table at every phase, and that is the ONLY contention
	// path a border-drawing OUT goes through.
	// F10 used to switch this off a piece at a time, and the +2A/+3 came
	// up with it off entirely, because that machine was right without
	// contention and wrong with it. The cause was the refresh cycle being
	// charged - see cont_trigger above - and with that gone the model
	// stands on its own on every machine. There is nothing left worth
	// switching between, so the key and its two lamps are gone with it.
	//
	// Worth keeping from that episode: a +2A/+3 contends nothing on IO at
	// all and nothing on the internal T-states either, so a program
	// painting the border with OUTs out of uncontended RAM is charged
	// nothing on real hardware. "Off" and "correct" agree exactly there,
	// which is why switching it off looked like a fix for so long.
	wire contention = (machine != MACHINE_PENT)
	                  & ((vid_contention & cont_mem)
	                     | (vid_contention_io & cont_io));

	// Holding the CPU means withholding its clock enable here, which is
	// what Sizif does by holding clkcpu.
	assign cpu_clken_gated = cpu_clken & ~contention;

	// A write to the ULA port lands when the CPU is let go, not when
	// IORQ and WR go low.
	//
	// A real 48K stops the CPU's clock before the IO cycle's T2 edge, so
	// IORQ has not even been asserted while the CPU waits, and the
	// border changes after the wait: WoS's 48K reference puts the colour
	// at the end of the OUT minus three T-states. Here IORQ and WR are
	// already low throughout T2, and the wait is decided on the enable
	// that ends it - so the port used to take the value at the start of
	// T2 and the delay came afterwards, d T-states too early for a write
	// charged d. FUSE does the same (periph.c: writeport_internal sits
	// between ula_contend_port_early and _late), and so did we.
	//
	// It shows in exactly one place. T-state 14335 is the only one on
	// the line that is both the last border group before the picture
	// and charged the full six. esh2_48's black OUT (C),0 lands there,
	// and the real machine paints it six T-states later, inside the
	// picture where no border shows; we painted it at once, as an
	// eight-pixel dash on the first display line. Uncharged writes are
	// untouched: with no wait the value is taken at the same clock as
	// before.
	//
	// Set on each CPU enable, for the T-state that follows it: true when
	// the CPU will still be in T2 of an IO cycle whose T2 is charged, and
	// the enable ending that T2 will be withheld. The port waits while it
	// is true and takes the value in the first T-state that will not be.
	// Only at 3.5MHz, since the lookahead is one T-state at that speed.
	wire io_t2_next = (io_start & ~contention) | ((io_seq == 3'd1) & contention);
	reg  ula_io_held = 1'b0;
	always @(posedge clock) begin
		if (cpu_clken == 1'b1)
			ula_io_held <= (machine != MACHINE_PENT) & (cpu_speed == 2'd0)
			               & io_t2_next & (io_hh | ~io_ha0)
			               & vid_contention_io_next;
	end

	// The speed change lands here rather than where the key is read: on
	// a slot boundary, with no memory or IO cycle open and nothing
	// waiting on the arbiter. Everything downstream assumes the CPU's
	// MREQ arrives on a boundary, so the enable pattern must only ever
	// change while there is nothing in flight to disturb.
	always @(posedge clock) begin
		if (slot_tick == 1'b1 && cpu_mreq_n == 1'b1 && cpu_ioreq_n == 1'b1 &&
		    cpu_wait_n == 1'b1)
			cpu_speed <= cpu_speed_req;
	end

	// cpu_wait_n is driven by the arbiter further down.
	// F12 on the keyboard or board button S2 triggers a plain NMI directly -
	// the T80 core only latches this on the falling edge internally
	// (see T80.v's NMI_s/OldNMI_n), so holding it doesn't re-trigger
	// A one-shot, not the level.
	//
	// NMI is edge-triggered, so a trigger that is already low when the
	// key is pressed produces nothing - and nmi_trigger sat low whenever
	// KEY[1] drifted, the board's buttons having had no pull-up until
	// now. On the board that read as the NMI working on the second or
	// third press and not the first. The pull-up is the fix; this is the
	// belt to its braces, and it also stops a held key from parking NMI
	// low across a whole run of instructions.
	//
	// 64 CPU T-states low: a Z80 needs the line held only until it
	// samples it, and 64 is comfortably longer than the longest
	// instruction plus any contention stall.
	reg        nmi_trig_d = 1'b0;
	reg  [6:0] nmi_cnt    = 7'd0;
	always @(posedge clock) begin
		nmi_trig_d <= nmi_trigger;
		if (nmi_trigger == 1'b1 && nmi_trig_d == 1'b0)
			nmi_cnt <= 7'd64;
		else if (nmi_cnt != 7'd0 && cpu_clken == 1'b1)
			nmi_cnt <= nmi_cnt - 7'd1;
	end
	assign cpu_nmi_n = (nmi_cnt != 7'd0) ? 1'b0 : 1'b1;
	assign cpu_busreq_n = 1'b1;

	// Keyboard
	// The keyboard is deliberately NOT reset by reset_n. F11 is the reset
	// key, and resetting the keyboard along with the machine cleared the
	// very register holding F11 down - so the reset tore itself down
	// again instead of staying asserted, and holding F11 could not work
	// the way holding the board's button does. It only resets with the
	// PLL now, which is also closer to how a real keyboard behaves: it
	// does not forget which keys are held just because the computer was
	// reset.
	wire       usb_valid, usb_up;
	wire [6:0] usb_code;
	usb_keys usb (
		.CLK(clock), .CSN(USB_CSN), .SCK(USB_SCK), .MOSI(USB_MOSI),
		.VALID(usb_valid), .UP(usb_up), .CODE(usb_code)
	);
	assign USB_MISO = 1'b0;     // never an answer, see usb_keys.v
	wire midi_say;
	// Nobody asks for it, and it is the debugger's serial line when the board
	// is at a PC: the MIDI synthesizer's firmware can report there.
	assign USB_IRQN = midi_say;
	keyboard kb (
		.CLK(clock),
		.nRESET(pll_locked),
		.VALID(usb_valid),
		.UP(usb_up),
		.CODE(usb_code),
		.DOWN(btn_down),
		.ENTER(btn_enter),
		.A(cpu_a),
		.KEYB(keyb),
		.F11(key_f11),
		.F8(key_f8),
		.NMI(key_f12),
		.F5(key_f5),
		.F6(key_f6),
		.F7(key_f7),
		.F9(key_f9),
		.F1(key_f1),
		.F2(key_f2),
		.F3(key_f3),
		.F4(key_f4),
		.F10(key_f10),
		.PRTSCR(key_prtscr),
		.SCROLL(key_scroll),
		// Lost once already, taken out by a line-range delete meant for
		// the six trim keys either side of it. Without a driver
		// key_space is simply zero, so F11+Space never clears the ROM
		// slot flags and the machine cannot be brought back up on
		// DivMMC - which is exactly how it presented on the board.
		.SPACEKEY(key_space),
		.ROW_ANY(kb_row_any)
	);

	// ULA port
	ula_port ula (
		.CLK(clock),
		.nRESET(reset_n),
		.D_IN(cpu_do),
		.D_OUT(ula_do),
		// Not gated by psg_clken. That enable passes once every 16
		// clocks - once every two T-states - so a border write landed
		// on a two-T-state grid at best, and at worst was missed
		// entirely depending on where the CPU's T-states fell. Border
		// effects are written to this port at exact T-state positions,
		// which is why they came out wrong while everything else in the
		// frame was right. It is also the likely reason a reset
		// sometimes left the border black: the ROM's OUT setting it
		// white was simply dropped.
		//
		// The write is an idempotent register load, so letting it run
		// for the whole bus cycle is harmless. The first load waits out
		// any contention on the cycle's T2 - see ula_io_held - and
		// otherwise happens the moment IORQ and WR are both low.
		.ENABLE(ula_enable & ~ula_io_held),
		.nWR(cpu_wr_n),
		.BORDER_OUT(ula_border),
		.EAR_OUT(ula_ear_out),
		.MIC_OUT(ula_mic_out),
		.KEYB_IN(keyb),
		.EAR_IN(ula_ear_in)
	);

	// ULA video - native 15.625kHz (non scan-doubled) mode. Sync is
	// combined composite sync on VGA_HS (vid_hcsync_n); VGA_VS is held
	// high and unused, matching the classic RGB/SCART 15kHz convention
	// this timing was designed for. (The monitor sync theory was wrong -
	// the real bug was DivMMC paging into never-written SDRAM, see
	// esxdos_downloaded above.)
	wire       ram_write;   // assigned beside the arbiter
	wire [9:0] vid_hcnt, vid_vcnt, vid_hlast;
	wire [8:0] vid_vlast;
	wire       vid_osd_active;
	video vid (
		.CLK(clock),
		.HOLD(hold),
		.HCNT(vid_hcnt),
		.VCNT(vid_vcnt),
		.HLAST(vid_hlast),
		.VLAST(vid_vlast),
		.CLKEN(vid_clken),
		.MEM_CYC(vid_mem_sync),
		.nRESET(reset_n),
		// Always the native 15.625kHz here. The doubled output is made
		// downstream by scandoubler.v, so the machine's own timing - the
		// contention window, the interrupt, the border group grid - never
		// has to know which mode the monitor wants.
		.VGA(1'b0),   // the machine never leaves 15kHz
		.MACHINE(machine),
		.CONTENTION(vid_contention),
		.CONTENTION_IO(vid_contention_io),
		.CONTENTION_IO_NEXT(vid_contention_io_next),
		.INT_ADJ(int_adj),
		.INT_VADJ(int_vadj),
		.CONT_ADJ(cont_adj),
		.IO_ADJ(io_adj),
		.BORD_PHASE(bord_phase),
		.BORD_DELAY(bord_delay),
		.OSD_SPEED(cpu_speed),
		.OSD_EXT(ext1024),
		.OSD_POKE(osd_poke),
		.OSD_ACTIVE(vid_osd_active),
		.PORT_FF_ACTIVE(vid_port_ff_active),
		.PORT_FF_DATA(vid_port_ff_data),
		.VID_A(vid_a),
		// The registered byte the arbiter hands back, not the raw bus:
		// video's cycle is no longer at a predictable moment, so there
		// is no fixed instant at which the bus could be sampled.
		.VID_D_IN(vid_do),
		.nVID_RD(vid_rd_n),
		.nWAIT(vid_wait_n),
		.VID_REQ_STEP(vid_req_step),
		.VID_REQ_ACK(vid_req_ack),
		.VID_DATA_VALID(vid_data_valid),
		.VID_DATA_STEP(vid_data_step),
		.VID_REQ_GEN(vid_req_gen),
		.VID_DATA_GEN(vid_data_gen),
		.VID_STALE(vid_stale),
		.BORDER_IN(ula_border),

		// The CPU writing the screen, handed straight to video.v so it
		// can overtake the fetch that has already gone to memory. Only
		// $4000-$5FFF, which is where every machine here keeps the
		// screen the ULA is showing; the 128K's shadow screen, written
		// through $C000, is not covered and would need the paged bank
		// compared against the displayed one.
		.SCR_WR(ram_write & (cpu_a[15:13] == 3'b010)),
		.SCR_A(cpu_a[12:0]),
		.SCR_D(cpu_do),
		.FWD_HIT(),
		.R(vid_r_out),
		.G(vid_g_out),
		.B(vid_b_out),
		.nVSYNC(vid_vsync_n),
		.nHSYNC(vid_hsync_n),
		.nCSYNC(vid_csync_n),
		.nHCSYNC(vid_hcsync_n),
		.SCANLINE(vid_scanline),
		.nIRQ(vid_irq_n)
	);

	// Sound - AY-3-8912 (via YM2149) wired in unconditionally, see MODEL
	// comment above for why this isn't gated on MODEL != 0 like upstream.
	wire [7:0] psg_aout;
	// Turbo Sound: a second AY, selected by writing 1111111N to the
	// register-select port, after sorgelig/ZX_Spectrum-128K_MIST's
	// turbosound.sv: bit 0 says which. Not 0xFE and 0xFF alone but all of
	// 0xFx, as on the cards that have more than the two AYs: there the
	// other bits switch the rest, see sound_ports.v for the SAA1099's.
	// None is a valid register number, so it does no harm if it also
	// reaches a chip.
	//
	// Both the direction and the select strobe are gated per chip, not
	// just the select strobe as the reference does: with only the
	// select gated, a data write still reaches the chip that is not
	// selected and lands in whatever register it had latched.
	//
	// The write is edge-triggered, like every other port in this design
	// - gating it on the psg_clken level is what silently dropped
	// writes to the DivMMC SPI port, the paging register and the ULA.
	reg  ay_select = 1'b0;
	reg  ay_sel_wr_d = 1'b0;
	wire ay_sel_wr = psg_bdir & psg_bc1;
	always @(posedge clock or negedge reset_n) begin
		if (reset_n == 1'b0) begin
			ay_select   <= 1'b0;
			ay_sel_wr_d <= 1'b0;
		end else begin
			ay_sel_wr_d <= ay_sel_wr;
			if (ay_sel_wr == 1'b1 && ay_sel_wr_d == 1'b0
			    && cpu_do[7:4] == 4'b1111)
				ay_select <= cpu_do[0];
		end
	end

	wire psg_bdir_0 = psg_bdir & ~ay_select;
	wire psg_bc1_0  = psg_bc1  & ~ay_select;
	wire psg_bdir_1 = psg_bdir &  ay_select;
	wire psg_bc1_1  = psg_bc1  &  ay_select;
	wire [7:0] psg_do_0;
	wire [7:0] psg_do_1;
	wire [7:0] psg_aout_0;
	wire [7:0] psg_aout_1;
	// One volume table, two read ports - see YM2149/vol_table_array.v.
	wire [11:0] vol_addr_0;
	wire [11:0] vol_addr_1;
	wire [9:0]  vol_data_0;
	wire [9:0]  vol_data_1;
	vol_table u_vol_table (
		.CLK(clock),
		.ADDR(vol_addr_0),
		.DATA(vol_data_0),
		.ADDR_B(vol_addr_1),
		.DATA_B(vol_data_1)
	);
	// The FM side's status instead, if asked for: ts_fm.v
	wire       fm_stat_rd;
	wire [7:0] fm_stat;
	assign psg_do   = fm_stat_rd ? fm_stat : ay_select ? psg_do_1 : psg_do_0;
	// Summed and halved so two chips playing cannot clip the mixer.
	assign psg_aout = ({1'b0, psg_aout_0} + {1'b0, psg_aout_1}) >> 1;

	// Bit 2 of port A is the 128K's serial output, MIDI to its PLAY: the
	// ROM makes the 31250 baud itself. Either chip will do. Pulled up
	// while the port is an input, which is also how it comes out of reset.
	wire [7:0] psg_ioa_0, psg_ioa_1;
	wire       psg_ioa_in_0, psg_ioa_in_1;
	assign MIDI_TX = (psg_ioa_in_0 | psg_ioa_0[2]) & (psg_ioa_in_1 | psg_ioa_1[2]);

	YM2149 psg (
		.I_DA(cpu_do),
		.O_DA(psg_do_0),
		.O_DA_OE_L(),
		.I_A9_L(1'b0), // /A9 pulled down internally
		.I_A8(1'b1), // A8 pulled up on Spectrum
		.I_BDIR(psg_bdir_0),
		.I_BC2(1'b1), // BC2 pulled up on Spectrum
		.I_BC1(psg_bc1_0),
		.I_SEL_L(1'b1), // /SEL is high for AY-3-8912 compatibility
		.O_AUDIO(psg_aout_0),
		.VOL_ADDR(vol_addr_0),
		.VOL_DATA(vol_data_0),
		.I_IOA(8'b0),
		.O_IOA(psg_ioa_0),
		.O_IOA_OE_L(psg_ioa_in_0),
		.I_IOB(8'b0),
		.O_IOB(),
		.O_IOB_OE_L(), // port B unused (non-existent on AY-3-8912)
		.ENA(psg_clken),
		.RESET_L(reset_n),
		.CLK(clock)
	);
	YM2149 psg2 (
		.I_DA(cpu_do),
		.O_DA(psg_do_1),
		.O_DA_OE_L(),
		.I_A9_L(1'b0),
		.I_A8(1'b1),
		.I_BDIR(psg_bdir_1),
		.I_BC2(1'b1),
		.I_BC1(psg_bc1_1),
		.I_SEL_L(1'b1),
		.O_AUDIO(psg_aout_1),
		.VOL_ADDR(vol_addr_1),
		.VOL_DATA(vol_data_1),
		.I_IOA(8'b0),
		.O_IOA(psg_ioa_1),
		.O_IOA_OE_L(psg_ioa_in_1),
		.I_IOB(8'b0),
		.O_IOB(),
		.O_IOB_OE_L(),
		.ENA(psg_clken),
		.RESET_L(reset_n),
		.CLK(clock)
	);
	assign psg_bdir = psg_enable & cpu_rd_n;
	assign psg_bc1 = psg_enable & cpu_a[14];

	// General Sound - see general_sound.v. In the machine only if its ROM
	// was found in the flash; without it the two ports are nobody's.
	wire        gs_present, gs_loaded;
	wire        gsl_req, gsc_req, gsc_we;
	wire [12:0] gsl_addr;
	wire [18:0] gsc_addr;
	wire [31:0] gsl_dout, gsc_dout;
	wire [7:0]  gs_do;
	// 15/32 of what the card gives: its four channels together are then as
	// loud as a chord on the AY. Here, so that HDMI and the amplifier get the same mix.
	wire signed [14:0] gs_l_full, gs_r_full;
	wire signed [18:0] gs_l15 = gs_l_full * 5'sd15;
	wire signed [18:0] gs_r15 = gs_r_full * 5'sd15;
	wire signed [14:0] gs_l  = gs_l15 >>> 5;
	wire signed [14:0] gs_r  = gs_r15 >>> 5;
	wire        gs_enable = gs_present & (~cpu_ioreq_n) & cpu_m1_n
	                      & (cpu_a[7:4] == 4'b1011) & (cpu_a[2:0] == 3'b011);
	assign FLASH_WP   = 1'b1;
	assign FLASH_HOLD = 1'b1;
	wire        fr_cs, fr_sck, fr_si, roms_done;
	flash_rom #(.ROM_LEN(SIM ? 2048 : 196608)) roms (
		.clk(clock),
		.go(sdram_ready),
		.f_cs(fr_cs),
		.f_sck(fr_sck),
		.f_si(fr_si),
		.f_so(FLASH_SO),
		.m_req(gsl_req),
		.m_addr(gsl_addr),
		.m_dout(gsl_dout),
		.done(gs_loaded),
		.ok(gs_present),
		.rom_go(~boot_zero_active),
		.rom_req(from_req),
		.rom_ack(slot_tick),
		.rom_addr(from_addr),
		.rom_dout(from_dout),
		.rom_done(roms_done),
		.rom_ok(from_ok)
	);
	// The flash is the loader's until it has finished, and from then on the
	// MIDI synthesizer's, which reads two bits at a time both ways.
	wire        ms_cs, ms_sck, ms_oe_si, ms_oe_so;
	wire [1:0]  ms_o;
	assign FLASH_CS  = roms_done ? ms_cs  : fr_cs;
	assign FLASH_SCK = roms_done ? ms_sck : fr_sck;
	// One choice between a level and z to a pin: given two, one inside the
	// other, Yosys made a plain output of it and said nothing.
	wire        si_oe = ~roms_done | ms_oe_si;
	wire        si_o  = roms_done ? ms_o[0] : fr_si;
	assign FLASH_SI  = si_oe ? si_o : 1'bz;
	assign FLASH_SO  = (roms_done && ms_oe_so) ? ms_o[1] : 1'bz;
	wire signed [15:0] midi_l, midi_r;
	reg  midi_reset_n = 1'b0;
	always @(posedge clock) midi_reset_n <= reset_n & roms_done;
	midi_synth midi (
		.clk(clock),
		.reset_n(midi_reset_n),
		.rx(MIDI_TX),
		.f_cs(ms_cs),
		.f_sck(ms_sck),
		.f_o(ms_o),
		.f_oe_si(ms_oe_si),
		.f_oe_so(ms_oe_so),
		.f_i({FLASH_SO, FLASH_SI}),
		.say(midi_say),
		.left(midi_l),
		.right(midi_r)
	);

	// The loader first and then the card, never both. Each asks by
	// changing its line, so the two lines together are their XOR; the
	// loader changes its own an even number of times.
	assign gsm_req  = gsl_req ^ gsc_req;
	assign gsm_we   = gs_loaded ? gsc_we   : 1'b1;
	assign gsm_addr = gs_loaded ? gsc_addr : {6'd0, gsl_addr};
	assign gsm_din  = gs_loaded ? gsc_dout : gsl_dout;
	reg gs_reset_n = 1'b0;
	always @(posedge clock) gs_reset_n <= reset_n & gs_present;
	general_sound gs (
		.clk(clock),
		.reset_n(gs_reset_n),
		.cs(gs_enable),
		.a3(cpu_a[3]),
		.rd(~cpu_rd_n),
		.wr(~cpu_wr_n),
		.din(cpu_do),
		.dout(gs_do),
		.m_req(gsc_req),
		.m_we(gsc_we),
		.m_addr(gsc_addr),
		.m_dout(gsc_dout),
		.m_din(gsm_dout),
		.m_done(gsm_done),
		.left(gs_l_full),
		.right(gs_r_full)
	);

	// AY and beeper together, to the board's I2S DAC and amplifier and,
	// further down, into the HDMI stream.
	// The beeper is a square wave and carries well: 67 of 255 for the
	// speaker bit, 34 for the tape one.
	wire [7:0] beeper_aout = (ula_ear_out ? 8'd67 : 8'd0) + (ula_mic_out ? 8'd34 : 8'd0);
	wire [8:0] mono_sum = psg_aout + beeper_aout;
	assign PA_EN = 1'b1;

	// Covox, SounDrive and the SAA1099, with General Sound in stereo.
	wire signed [16:0] ports_l, ports_r;
	// Turbo Sound FM's other half, in both ears like the AYs.
	wire signed [15:0] fm_snd;
	ts_fm fm (
		.clk(clock),
		.reset_n(reset_n),
		.sel_wr(ay_sel_wr),
		.dat_wr(psg_bdir & ~psg_bc1),
		.din(cpu_do),
		.stat_rd(fm_stat_rd),
		.stat(fm_stat),
		.snd(fm_snd)
	);
	sound_ports sound_io (
		.clk(clock),
		.reset_n(reset_n),
		.io_wr(~cpu_ioreq_n & cpu_m1_n & ~cpu_wr_n & ~trdos_active),
		.a(cpu_a[8:0]),
		.din(cpu_do),
		.ay_sel(ay_sel_wr),
		.left(ports_l),
		.right(ports_r)
	);
	// Everything at its loudest at once does not fit: it clips, not wraps.
	function signed [14:0] sat15(input signed [17:0] x);
		sat15 = (x >  18'sd16383) ? 15'sh3fff :
		        (x < -18'sd16384) ? 15'sh4000 : x[14:0];
	endfunction
	wire signed [17:0] mix_l = gs_l + ports_l + fm_snd + (midi_l >>> 1);
	wire signed [17:0] mix_r = gs_r + ports_r + fm_snd + (midi_r >>> 1);
	reg  signed [14:0] stereo_l = 15'sd0, stereo_r = 15'sd0;
	always @(posedge clock) begin
		stereo_l <= sat15(mix_l);
		stereo_r <= sat15(mix_r);
	end

	audio_i2s snd (
		.clk(clock),
		.resetn(pll_locked),
		.mono(mono_sum),
		.gs_l(stereo_l),
		.gs_r(stereo_r),
		.bck(HP_BCK),
		.ws(HP_WS),
		.din(HP_DIN)
	);

	// Which ROM has to be selected before ESXDOS's entry points count.
	//
	// The six of them are addresses in the 48K BASIC ROM - $0008 is the
	// API, $0038 the interrupt handler - so they only mean what ESXDOS
	// intends while that ROM is the one paged. The reference DivMMC says
	// exactly this, but as a flat rule, and a flat rule is wrong here
	// because our machines do not all have a ROM select:
	//
	//   built-in 48K image   no select at all, so always
	//   128K slot ROM        48 BASIC is bit 4 of $7FFD
	//   +2A/+3 slot ROM      48 BASIC is ROM 3, $1FFD bit 2 over that
	//   Pentagon slot ROM    48 BASIC is bank 3, TR-DOS over bit 4
	//
	// The Pentagon row also shuts the entries while TR-DOS is paged,
	// which is the half of the $3Dxx trap this side is responsible for:
	// beta_owns_3d refuses the $3Dxx entry itself, and this refuses the
	// rest of them for as long as the Beta ROM is the one running.
	//
	// Applying the 128K rule to a 48K is what broke ESXDOS when this was
	// tried before: bit 4 is clear out of reset, so only the $0000 entry
	// ever armed and every dot command failed at $0008. Leaving it off
	// for a 128K running its own ROM is what came up in 48 BASIC instead
	// of the 128 menu - $0000 armed on the reset fetch and ESXDOS took
	// the machine before the menu ever ran.
	assign divmmc_entry_ok = divmmc_takeover ? 1'b1 :
		(rom_from_sd & (machine == MACHINE_S128)) ? page_rom_sel :
		(rom_from_sd & (machine == MACHINE_S3))   ? (plus3_page[1] & page_rom_sel) :
		(rom_from_sd & (machine == MACHINE_PENT)) ? (~trdos_active & page_rom_sel) :
		                                            1'b1;

	// F10 switches the DivMMC automapper off and on, which is what the
	// switch on a real DivMMC board is for.
	//
	// It is needed to run a demo against a machine's own ROM at all.
	// BBG128 is the case that showed it: its snapshot carries
	// $7FFD = $30 and IM 1, so it runs on the ROM's $0038 handler with
	// 48 BASIC paged - which is exactly the condition that arms the
	// automapper. ESXDOS then pages in over the ROM every frame, inside
	// the handler the demo depends on. Loading the demo needs ESXDOS and
	// running it needs ESXDOS gone, and nothing but a switch can be both.
	//
	// A block of its own because it needs the reset, and the block the
	// other keys are edge-detected in has none. Re-armed by reset
	// deliberately: a machine that can be left with no way back to
	// ESXDOS short of a power cycle is a machine that will be. Nothing
	// is lost by that - a demo is started with RANDOMIZE USR, not by
	// resetting into it.
	always @(posedge clock or negedge reset_n) begin
		if (reset_n == 1'b0) begin
			divmmc_armed    <= 1'b1;
			key_f10_d       <= 1'b0;
			divmmc_takeover <= 1'b0;
			// As if already pressed: an NMI key held through the reset, or
			// one whose release never arrived, is not a press. Taken for
			// one it gave every reset fetch to ESXDOS, and the machine came
			// up in 48 BASIC instead of its own menu until the power went.
			key_nmi_d       <= 1'b1;
		end else begin
			key_f10_d <= key_f10;
			if (key_f10 == 1'b1 && key_f10_d == 1'b0)
				divmmc_armed <= ~divmmc_armed;
			// The NMI key means "give me ESXDOS", and this makes it mean
			// exactly that.
			//
			// Everything DivMMC touches goes to the state it has at
			// power-up, which is the one state ESXDOS is known to work
			// in - the slots are empty then, so nothing of the slot
			// machinery is in its way. Three flags carry that: the
			// entry condition, TR-DOS availability (and with it
			// beta_owns_3d), and who owns the card.
			//
			// Gating them one at a time was the wrong approach and cost
			// several builds. There is no need to work out WHICH of them
			// stops ESXDOS on a Pentagon when all three can simply be
			// put where they already work.
			//
			// Cleared by reset, which is the natural way back: F11 puts
			// the machine on its own ROM again with TR-DOS and the
			// Z-Controller back in place.
			key_nmi_d <= key_nmi;
			if (key_nmi == 1'b1 && key_nmi_d == 1'b0)
				divmmc_takeover <= 1'b1;
		end
	end

	// DIVMMC interface - wired straight to the SD card module pins. See
	// file header comment: the ESXDOS ROM is copied into SDRAM at boot,
	// so this is live as soon as an SD card is present.
	divmmc dmmc (
		.clk(clock),
		.reset_n(reset_n),
		.clken(psg_clken),
		.enable(divmmc_enable),
		.beta_owns_3d(trdos_avail),
		.stand_down(divmmc_down),
		.entry_ok(divmmc_entry_ok),
		.a(cpu_a),
		.wr_n(cpu_wr_n),
		.rd_n(cpu_rd_n),
		.mreq_n(cpu_mreq_n),
		.m1_n(cpu_m1_n),
		.din(cpu_do),
		.dout(divmmc_do),
		.paged_in(divmmc_paged_in),
		.sram_page(divmmc_sram_page),
		.mapram(divmmc_mapram),
		.conmem(divmmc_conmem),
		.sd_cs(divmmc_cs),
		.sd_sck(divmmc_sclk),
		.sd_mosi(divmmc_mosi),
		.sd_miso(divmmc_miso),
		.wait_n(divmmc_wait_n)
	);
	// --- Z-Controller ---------------------------------------------------
	//
	// The Pentagon way to the card: two ports, $77 for power and /CS and
	// $57 for a byte, and no involvement in the memory map at all. It is
	// what lets Proteus - already running from the disk image in slot 3 -
	// read the SD card itself, which puts the whole of the FAT work in
	// software that exists rather than in logic or in a dot command.
	//
	// Live only on a machine running a ROM out of the slots, which is
	// where DivMMC is stood down anyway. That keeps exactly one owner of
	// the card at a time and makes the pin mux below a single choice
	// rather than an arbitration.
	wire       zc_enable = pent_from_sd & (~cpu_ioreq_n) & cpu_m1_n;
	wire [7:0] zc_do;
	wire       zc_cs_n, zc_sck, zc_mosi, zc_wait_n;
	zcontroller u_zc (
		.clk(clock),
		.reset_n(reset_n),
		.enable(zc_enable),
		.a(cpu_a[7:0]),
		.wr_n(cpu_wr_n),
		.rd_n(cpu_rd_n),
		.din(cpu_do),
		.dout(zc_do),
		.sd_cs_n(zc_cs_n),
		.sd_sck(zc_sck),
		.sd_mosi(zc_mosi),
		.sd_miso(SD_MISO),
		.act(),
		.wait_n(zc_wait_n)
	);

	// The card goes to whoever used it last, and STAYS there.
	//
	// It was combinational on divmmc_maps, and that cannot work on this
	// machine: the Pentagon menu pages 48 BASIC in for its own routines,
	// so the automapper arms and disarms every frame, and the SD lines
	// were being handed back and forth at that rate - including
	// mid-transfer, with SD_CS going up and down under a card that was
	// half way through a command. The board says how often: the arm
	// counter saturates in a second or two just sitting in the menu.
	//
	// A latch instead. DivMMC takes the card whenever it is mapped; the
	// Z-Controller takes it back when a program actually touches one of
	// its two ports, which is Proteus and nothing else. Neither can lose
	// it in the middle of a transfer, because nothing but the other one
	// deliberately using the card moves it.
	wire       zc_ports = zc_enable & ((cpu_a[7:0] == 8'h57)
	                                 | (cpu_a[7:0] == 8'h77));
	reg        card_to_divmmc = 1'b1;
	// Clocked reset: it loads a signal, see rom_from_sd.
	always @(posedge clock) begin
		if (reset_n == 1'b0)
			card_to_divmmc <= ~pent_from_sd;
		else if (divmmc_maps == 1'b1 || divmmc_takeover == 1'b1)
			card_to_divmmc <= 1'b1;
		else if (zc_ports == 1'b1)
			card_to_divmmc <= 1'b0;
	end
	wire       zc_owns_card = pent_from_sd & ~card_to_divmmc;
	assign SD_CS   = zc_owns_card ? zc_cs_n : divmmc_cs;
	assign SD_SCK  = zc_owns_card ? zc_sck  : divmmc_sclk;
	assign SD_MOSI = zc_owns_card ? zc_mosi : divmmc_mosi;
	assign divmmc_miso = SD_MISO;

	// Asynchronous reset
	// System is reset by button S1 or PLL being out of lock

	// delay reset so sdram can be initialized etc. especially clearing the
	// divmmc ram after esxdos upload needs some time (9.3ms)
	// F11 or board button S1 resets the computer. Also
	// held until the ROMs are in SDRAM, so the CPU can never page DivMMC
	// in before that content is valid - the very first instruction fetch
	// after reset (address 0x0000) is one of divmmc.v's auto-page-in trap
	// addresses.
	wire reset_cond = (pll_locked == 1'b0) || (key_f11 == 1'b1) || (btn_reset == 1'b1) || (from_ok == 1'b0);
	reg [24:0] reset_cnt = 25'd32000000;
	always @(posedge clock) begin
		if (reset_cond) begin
			if (reset_cnt < 25'd280000)
				reset_cnt <= 25'd280000;
		end else begin
			if (reset_cnt != 25'd0)
				reset_cnt <= reset_cnt - 25'd1;
		end
	end

	// make sure cpu runs synchronous to bus state machine
	always @(posedge clock) begin
		if (cpu_clken == 1'b1) begin
			if (reset_cnt == 25'd0)
				reset_n <= 1'b1;
			else
				reset_n <= 1'b0;
		end
	end

	// Address decoding.  Z80 has separate IO and memory address space
	// IO ports (nominal addresses - incompletely decoded):
	// 0xXXFE R/W = ULA
	// 0x7FFD W   = 128K paging register
	// 0xFFFD W   = 128K AY-3-8912 register select
	// 0xFFFD R   = 128K AY-3-8912 register read
	// 0xBFFD W   = 128K AY-3-8912 register write
	// 0x1FFD W   = +3 paging and control register
	// 0x2FFD R   = +3 FDC status register
	// 0x3FFD R/W = +3 FDC data register
	// 0xXXEX R/W = DIVMMC interface
	assign ula_enable = (~cpu_ioreq_n) & cpu_m1_n & ~cpu_a[0]; // all even IO addresses
	// $DD is the Scorpion's Covox. Its address is inside the AY's and the
	// paging registers' incomplete decodes, and OUT ($DD),A puts the sample
	// on A15-A8 as well, so every sample would be a write to one of them.
	// The Scorpion decodes those ports in full; here $DD is taken out.
	wire covox_dd = (cpu_a[7:0] == 8'hdd);
	assign psg_enable = (~cpu_ioreq_n) & cpu_m1_n & cpu_a[0] & cpu_a[15] & ~cpu_a[1] & ~covox_dd;
	assign kempston_enable = (~cpu_ioreq_n) & cpu_m1_n & ~cpu_a[7] & ~cpu_a[6] & ~cpu_a[5] & cpu_a[4] & cpu_a[3] & cpu_a[2] & cpu_a[1] & cpu_a[0];
	// With F10 standing DivMMC down its ports go too, not just the
	// automapper: a switched-off interface is one that is not there.
	// ttst48's test 35 is what showed it. Its loop does OUT (C),r with
	// every value of C in turn, and at C = $E3 that is $E3 written to
	// the control port - CONMEM and the set-only MAPRAM. With the port
	// live the latch took it while the memory map ignored it, and
	// pressing F10 again brought ESXDOS back in over the ROM on a
	// control byte nobody had meant to write. Without F10 the same OUT
	// pages ESXDOS in at once and the machine goes down, exactly as it
	// would with a real DivMMC plugged in.
	assign divmmc_enable = esxdos_downloaded[1] & ~divmmc_down & (~cpu_ioreq_n) & cpu_m1_n & cpu_a[7] & cpu_a[6] & cpu_a[5] & ~cpu_a[4] & cpu_a[0];

	// Beta Disk ports, live only while the TR-DOS ROM is paged in - that
	// is how a real interface behaves, and it keeps $1F, $3F, $5F, $7F
	// and $FF out of everyone else's way the rest of the time.
	//
	// All five have their bottom five address bits set, and all five bits
	// have to be checked here: bdi.v picks its register from a[7:5] alone
	// and looks at nothing below that, so whatever this lets through
	// reaches a register. Requiring only A0 let through every odd port on
	// the machine. $7FFD is one of them - its low byte $FD has A7 set,
	// which selects the system register - so while TR-DOS was paged a
	// read of the paging port returned {intrq, drq, 6'b111111} = $3F, and
	// a write to it went to the drive select. Test v4.3 saw exactly that:
	// wrote $10 to $7FFD and read back $3F.
	wire       bdi_enable = trdos_active & (~cpu_ioreq_n) & cpu_m1_n
	                       & (cpu_a[4:0] == 5'b11111);
	wire [7:0]  bdi_do;
	wire [19:0] bdi_img_addr;
	wire        bdi_img_busy;
	// A read of the data register while a sector is in progress is an
	// SDRAM read of the image, served by the arbiter exactly like any
	// other CPU access - the CPU waits on WAIT until the byte is there.
	// Same path the ROM slots are read back through.
	wire        bdi_img_wbusy;
	wire [1:0]  bdi_drive;
	wire        bdi_img_rd = bdi_enable & ~cpu_rd_n & cpu_m1_n
	                         & ~cpu_a[7] & (cpu_a[6:5] == 2'b11) & bdi_img_busy;
	// The same access the other way round: a write to the data register
	// during a sector write. It goes into SDRAM through the arbiter,
	// which holds the CPU on WAIT until the byte is taken, exactly as an
	// ordinary store does.
	wire        bdi_img_wr = bdi_enable & ~cpu_wr_n & cpu_m1_n
	                         & ~cpu_a[7] & (cpu_a[6:5] == 2'b11) & bdi_img_wbusy;

	// All four drives are alike now: a full 640K double-sided disk, one
	// megabyte of address space apart from $200000 up. See cpu_addr for
	// why there is suddenly room for that.
	//
	// A holds the boot image; B, C and D come up blank, laid down by the
	// loader. They have to be: TR-DOS formats with WRITE TRACK, which
	// writes no data here, so a drive that started as SDRAM garbage could
	// never become a disk from the machine's side.
	//
	// None is write protected. A was, to stop a stray seek on what used
	// to be a 32K drive walking into the big one beside it, and TR-DOS
	// put "Read Only" on the screen for it. With every drive a megabyte
	// apart there is nothing to walk into.
	wire [3:0]  drive_present = 4'b1111;
	wire [3:0]  drive_wprot   = 4'b0000;

	bdi u_bdi (
		.clk(clock),
		.clken(cpu_clken_gated),
		.reset_n(reset_n),
		.enable(bdi_enable),
		.a(cpu_a[7:0]),
		.wr_n(cpu_wr_n),
		.rd_n(cpu_rd_n),
		.din(cpu_do),
		.dout(bdi_do),
		.drive_present(drive_present),
		.drive_wprot(drive_wprot),
		.drive(bdi_drive),
		.img_addr(bdi_img_addr),
		.img_busy(bdi_img_busy),
		.img_wbusy(bdi_img_wbusy)
	);

	// --- ROM loader channel ------------------------------------------
	//
	// 128K and Pentagon ROM images come off the SD card, read by ESXDOS,
	// which already has the FAT drivers - none of that belongs in logic.
	// What the hardware provides is a way in, and it is deliberately NOT
	// a writable ROM window: 0x0000-0x3FFF stays unwritable from the
	// memory map at all times, with no enable bit, so a program cannot
	// overwrite the ROM it is executing from. Bytes arrive through a port
	// instead.
	//
	//   0x9B write : [1:0] slot, [2] reset counter, [3] mark filled,
	//                [4] clear filled
	//   0x9B read  : [3:0] the filled flags
	//   0x9F write : one byte, the counter steps on its own
	//
	// Ports chosen clear of everything already decoded: A0=1 keeps them
	// off the ULA, A1=1 off the AY and the paging register, A4=1 off
	// DivMMC's 1110 group, and neither is 0x1F.
	//
	// Live only while DivMMC's memory is mapped in, which is where the
	// loader runs - romload is a dot command, executing at $2000 in
	// DivMMC RAM. Everywhere else the two ports do not exist, as on the
	// machines being copied. They used to answer any program, and
	// ttst48's test 35 found it: its loop does OUT (C),r and IN r,(C)
	// through every value of C, so at $9B it wrote $9B to the control
	// port - slot 3, and clear its filled flag - and at $9F it wrote a
	// byte into the disk image and stepped the counter. Each of those
	// is an SDRAM access the CPU waits on, so the test also lost
	// T-states it has no reason to lose.
	wire romld_live       = esxdos_downloaded[1] & divmmc_maps;
	wire romld_ctl_enable = romld_live & (~cpu_ioreq_n) & cpu_m1_n & (cpu_a[7:0] == 8'h9b);
	wire romld_dat_enable = romld_live & (~cpu_ioreq_n) & cpu_m1_n & (cpu_a[7:0] == 8'h9f);
	wire romld_write      = romld_dat_enable & ~cpu_wr_n;
	// Slot 3 is a disk image, not a ROM, and it goes in the RAM half of
	// SDRAM rather than the ROM half: a .trd is 640K and the ROM half has
	// only the gap between the slots and DivMMC. Based at $40000 so a
	// 768K image still fits inside twenty bits of address.
	wire disk_slot        = (romld_slot == 2'd3);
	// Reading the data port hands back the byte the counter is pointing
	// at, and steps it, so software can read a slot back and compare it
	// with the file it came from. Everything up to here was verified in
	// simulation and the board still would not boot from a slot, which
	// left one thing nobody could see: what 32768 writes actually put
	// there. Now it can be measured on the board instead of guessed at.
	wire       romld_read       = romld_dat_enable & ~cpu_rd_n;

	// Where each slot sits in rom_addr space. Bit 19 is DivMMC's and
	// every base here leaves it clear, so the two cannot overlap by
	// construction rather than by arithmetic.
	//
	//   slot 0  128K/+2    rom_addr 0x00000  32K   2 banks
	//   slot 1  Pentagon   rom_addr 0x10000  64K   4 banks
	//   slot 2  +2A/+3     rom_addr 0x20000  64K   4 banks
	//
	// and in the gap after slot 0, out of the loader's reach, the 48K's
	// own ROM at 0x08000.
	//   slot 3  disk image - not here, it goes through cpu_addr
	//
	// Slot 2 was TR-DOS and is the +2A/+3's now. TR-DOS stopped being a
	// slot of its own when the Pentagon image became one 64K file with
	// TR-DOS as its bank 1, and what was left behind was worse than
	// unused: slot_base put it at 0x10000, which is where the Pentagon
	// image starts, so anything written to it landed on top of Pentagon.
	//
	// The old slot_base function is gone with it. It expressed a base in
	// units of 32K, and two of the three slots are 64K now, so the units
	// no longer fit the thing they were measuring.

	reg [19:0] romld_cnt       = 20'd0;
	reg [3:0]  rom_slot_filled = 4'b0000;
	reg        romld_wr_d      = 1'b0;
	always @(posedge clock or negedge reset_n) begin
		if (reset_n == 1'b0) begin
			romld_slot      <= 2'd0;
			romld_drive     <= 2'd0;
			romld_cnt       <= 20'd0;
			romld_wr_d      <= 1'b0;
		end else begin
			// Not gated by the CPU clock enable, for the same reason as
			// the filled flags: the port, the data and WR hold for the
			// whole OUT, so acting on every clock of it is idempotent,
			// while waiting for an enable pulse made it depend on where
			// a contention stall happened to fall. A ROM survived that
			// because a miscount only shifts one image; a disk image is
			// hundreds of blocks and a single miscounted byte moves
			// every sector after it.
			if (romld_ctl_enable == 1'b1 && cpu_wr_n == 1'b0) begin
				romld_slot <= cpu_do[1:0];
				// Bits 6-5 pick which drive the disk slot writes to,
				// so the loader can put the boot image in A and lay a
				// blank TR-DOS filesystem on B, C and D.
				romld_drive <= cpu_do[6:5];
				if (cpu_do[2] == 1'b1) romld_cnt <= 20'd0;
			end
			// Stepped when the write ENDS, not while it is asserted: the
			// CPU is held through the arbiter's grant and the level would
			// otherwise count the same byte several times over.
			romld_wr_d <= romld_write | romld_read;
			if (romld_wr_d == 1'b1 && (romld_write | romld_read) == 1'b0)
				romld_cnt <= romld_cnt + 20'd1;
		end
	end

	// A machine reads its ROM out of SDRAM only once its slot says it has
	// been filled. Unfilled, it falls back to the 48K image -
	// which is the behaviour before any of this existed, so a card with no
	// ROM files on it still boots and can print the error saying so.
	// The filled flags get a block of their own, with NO reset in it.
	//
	// They have to survive a reset: switching machine and pressing reset
	// is how a loaded ROM is brought up, and a slot that forgot it was
	// loaded would send the CPU into an empty window at the very moment
	// it starts. They used to live in the block above with the async
	// reset, simply left out of its reset branch - which means "hold" to
	// a simulator but leaves synthesis free to clear them with everything
	// else in the block. That is exactly what split the board from the
	// model: in simulation the flags were forced and stayed set, so the
	// machine booted its slot; on the board they cleared on the reset that
	// was supposed to bring the new ROM up, rom_sd_ready went to zero with
	// them, and the 48K image came back instead.
	//
	// Reset with SPACE held forgets the loaded slots, which lets DivMMC
	// come back up. Without it, loading the images was a one-way door:
	// the flags survive a reset by design, so every reset afterwards came
	// up on the slot ROM with the automapper stood down, and only a power
	// cycle got ESXDOS back. For that one reset only: the flags are back
	// as it ends, see below.
	//
	// The write is NOT gated by the CPU clock enable. IORQ, WR, the port
	// address and the data all stay put for the whole of the OUT's bus
	// cycle, so setting the same bit on every clock of it is idempotent -
	// while gating on the clock enable made the one bit that decides
	// which ROM the machine boots depend on where a contention stall
	// happened to fall. That is a coin toss, not a decode.
	//
	// The images from the flash are in their slots before the CPU has
	// run at all, but the slots are marked only as it leaves a reset,
	// which is after rom_from_sd has looked. So power-up still comes up in
	// ESXDOS, and the next reset on the machine's own ROM - the same as
	// when a command off the card filled them. romload still works, and
	// what it loads replaces these.
	//
	// Every reset, not the first alone. A flag could be lost - to SPACE
	// held with F11, or to a crashed program's stray OUT to $9B - and it
	// was romload, run at each start, that used to put it back. Without
	// it the machine was left with 48 BASIC until the power went.
	reg from_reset_d = 1'b0;
	always @(posedge clock) begin
		from_reset_d <= reset_n;
		if (key_f11 == 1'b1 && key_space == 1'b1)
			rom_slot_filled <= 4'b0000;
		else if (reset_n == 1'b1 && from_reset_d == 1'b0)
			rom_slot_filled[2:0] <= 3'b111;
		else if (romld_ctl_enable == 1'b1 && cpu_wr_n == 1'b0) begin
			if (cpu_do[3] == 1'b1) rom_slot_filled[cpu_do[1:0]] <= 1'b1;
			if (cpu_do[4] == 1'b1) rom_slot_filled[cpu_do[1:0]] <= 1'b0;
		end
	end

	// Whether a loaded slot is used at all, on keypad 5.
	//
	// Without it, loading the images was a one-way door: the flags
	// survive a reset by design, so every reset afterwards came up on the
	// slot ROM with DivMMC stood down, and the only way back to ESXDOS
	// was a power cycle. Now the choice is a keypress and a reset, in
	// either direction, and the slots keep their contents either way.
	wire       rom_sd_ready = ((machine == MACHINE_S128) & rom_slot_filled[0])
	                        | ((machine == MACHINE_PENT) & rom_slot_filled[1])
	                        | ((machine == MACHINE_S3)   & rom_slot_filled[2]);

	// Which ROM the machine runs can only change across a reset.
	//
	// It used to follow rom_sd_ready directly, and that swapped the ROM
	// out from under whatever was executing. The loader marks the Pentagon
	// slot filled while it is still running, and Pentagon is the power-up
	// machine, so the swap happened mid-command - and since the interrupt
	// handler lives in the ROM at $0038, the very next frame vectored into
	// a different ROM's handler. The screen filled with rubbish there and
	// then. The dot command itself survived because it executes at $2000
	// in DivMMC RAM, which is why it could still finish printing.
	//
	// Held in the reset branch, so it tracks while reset is asserted and
	// freezes when it lifts: load the images, pick the machine, press
	// reset, and the new ROM is what comes up.
	// Clocked, not asynchronous. Written the obvious way -
	//
	//   always @(posedge clock or negedge reset_n)
	//       if (reset_n == 1'b0) rom_from_sd <= rom_sd_ready;
	//
	// it assigns a SIGNAL in the asynchronous reset branch rather than a
	// constant, which is outside the pattern synthesis recognises.
	// ModelSim runs it exactly as intended and Quartus inferred a latch
	// from it (Warning 10240), on combinational feedback with no timing
	// closed - and the board went back to filling the screen with rubbish
	// while simulation stayed clean. The clock does not stop during
	// reset, so a plain clocked register does the same job properly.
	// Only on reset, and re-evaluating it on a machine change was tried
	// and is wrong: it swaps the ROM under whatever is running, the next
	// frame vectors into a different ROM's $0038, and switching machines
	// while DivMMC is initialising hangs the board. The rule stands -
	// load the images, pick the machine, press reset.
	always @(posedge clock) begin
		if (reset_n == 1'b0)
			rom_from_sd <= rom_sd_ready;
	end

	// TR-DOS paging, the Beta Disk rule: the ROM comes in on an opcode
	// fetch at $3Dxx while 48 BASIC is the selected half, and goes out
	// on the first fetch outside the ROM area.
	//
	// Gated on rom_from_sd, which is what makes it safe. TR-DOS and
	// DivMMC both trap $3Dxx, and an earlier attempt armed this whenever
	// slot 2 was filled - so it fired while ESXDOS was still running, ate
	// its own entry and the card would not initialise.
	//
	// This signal is also beta_owns_3d, and that is now the whole of the
	// defence on the $3Dxx side: DivMMC no longer stands down wholesale
	// on a Pentagon, so the two do share the machine. They do not share
	// the entry - whenever this is true, DivMMC refuses $3Dxx - and
	// divmmc_entry_ok shuts the other entries for as long as TR-DOS is
	// the ROM actually paged.
	reg  trdos_paged = 1'b0;
	assign trdos_avail = rom_from_sd & (machine == MACHINE_PENT)
	                     & rom_slot_filled[1] & ~divmmc_takeover;

	// The fetch that triggers the entry has to come from the TR-DOS ROM
	// ALREADY. $3D00 is the address programs CALL to reach TR-DOS, and
	// if that first byte still comes from the BASIC ROM the caller gets
	// the character set - $3D00 there is the blank for "space", eight
	// zero bytes, which decode as NOPs and run on into $3D08 without
	// complaining. Everything downstream then happens one byte out of
	// step, and a program that enters TR-DOS to ask whether it is there
	// gets an answer built from the wrong first byte.
	//
	// A latch cannot deliver that byte. It takes effect on the following
	// clock, and this one was gated by the CPU clock enable on top, so
	// it landed a whole T-state after T80 had already latched what it
	// read. Same defect, and the same fix, as the DivMMC $3Dxx entry in
	// divmmc.v - which had to become combinational for exactly this
	// reason and for exactly this address.
	//
	// The exit keeps its register: it fires on a fetch at $4000 or above,
	// and that fetch reads RAM whichever way the ROM is switched, so
	// nothing depends on it being immediate.
	// No page_rom_sel here any more.
	//
	// FUSE gates the Beta entry on the 48 BASIC ROM being selected and
	// that is right for a stock machine, where entering from the menu
	// ROM would be meaningless. On this ROM it is the opposite: the
	// menu's Proteus entry goes through Dxx with the MENU selected,
	// and the bank that arrives is Proteus. Requiring bit 4 was exactly
	// what left that entry with a black screen behind it.
	wire trdos_now = trdos_avail & (~cpu_m1_n) & (~cpu_mreq_n) & (~cpu_rd_n)
	                 & (cpu_a[15:8] == 8'h3d);
	assign trdos_active = trdos_paged | trdos_now;

	always @(posedge clock) begin
		if (reset_n == 1'b0)
			trdos_paged <= 1'b0;
		else if (divmmc_takeover == 1'b1)
			// The takeover puts TR-DOS out of the picture, and a latched
			// page from before it would otherwise outlive that.
			trdos_paged <= 1'b0;
		else if (cpu_m1_n == 1'b0 && cpu_mreq_n == 1'b0 && cpu_rd_n == 1'b0) begin
			if (trdos_now == 1'b1)
				trdos_paged <= 1'b1;
			else if (cpu_a[15] == 1'b1 || cpu_a[14] == 1'b1)
				trdos_paged <= 1'b0;
		end
	end


	generate
	if (MODEL != 2) begin : addr_decode_128k
		// A0 is not part of this decode on real hardware. A 128K
		// answers on A15 and A1 clear and nothing else, so $7FFC
		// reaches the paging register just as $7FFD does - and because
		// $7FFC has A0 clear it reaches the ULA at the same moment, so
		// a single OUT sets the border and the displayed screen
		// together. scroll17-128 scrolls its text exactly that way: a
		// run of OUTI to $7FFC whose data byte carries the border
		// colour in bits 2:0 and the screen select in bit 3. Requiring
		// A0 here dropped every one of those writes, so the border half
		// of the effect appeared and the raster half did not.
		//
		// The 48K keeps the old decode. Its paging register is wired up
		// but has no effect (see page_ram_sel), bar bit 4 reaching the
		// DivMMC through page_rom_sel - and a real 48K has no paging
		// port at all, so widening what it answers to could only invent
		// behaviour that machine never had.
		// A14 as well, and only on the +2A/+3. That machine decodes
		// the port as A15 clear, A14 SET and A1 clear, where a 128K
		// or a Pentagon does not look at A14 at all - so $3FFD
		// reaches the register on a 128K and must not on a +3.
		//
		// The comment on the declaration promised this and the code
		// never did it. Taken from the MiSTer core, which has it as
		// ~addr[15] & ~addr[1] & (addr[14] | ~plus3).
		assign page_enable = (~cpu_ioreq_n) & cpu_m1_n
		                     & ~(cpu_a[15] | cpu_a[1]) & ~covox_dd
		                     & (cpu_a[14] | (machine != MACHINE_S3))
		                     & (mem128 | cpu_a[0]);
	end
	endgenerate

	// ROM is enabled between 0x0000 and 0x3fff except in +3 special mode
	assign rom_enable = (~cpu_mreq_n) & ~(plus3_special | cpu_a[15] | cpu_a[14]);
	// RAM is enabled for any memory request when ROM isn't enabled
	assign ram_enable = (~cpu_mreq_n) & ~rom_enable;

	generate
	if (MODEL != 2) begin : ram_page_map
		// 128K pages a bank in at $C000; +2A/+3 can additionally throw
		// the ROM out altogether and make all four blocks RAM, in one of
		// four fixed arrangements chosen by bits 2:1 of $1FFD:
		//
		//   plus3_page   $0000  $4000  $8000  $C000
		//   00             0      1      2      3
		//   01             4      5      6      7
		//   10             4      5      6      3
		//   11             4      7      6      3
		//
		// Written as arithmetic on the two address lines rather than as
		// a table: 00 and 01 are the address plus nothing or plus four,
		// and the other two differ from 01 only where the top block
		// stays at bank 3.
		assign ram_page =
			(plus3_special == 1'b1 && plus3_page == 2'b00) ?
				{4'b0000, cpu_a[15:14]} :
			(plus3_special == 1'b1 && plus3_page == 2'b01) ?
				{3'b000, 1'b1, cpu_a[15:14]} :
			(plus3_special == 1'b1 && plus3_page == 2'b10) ?
				{3'b000, ~(cpu_a[15] & cpu_a[14]), cpu_a[15:14]} :
			(plus3_special == 1'b1) ?
				{3'b000, ~(cpu_a[15] & cpu_a[14]),
				         (cpu_a[15] | cpu_a[14]), cpu_a[14]} :
			// Normal: the selectable bank at $C000, and 5 / 2 below it.
			(cpu_a[15:14] == 2'b11) ? page_ram_sel :
			{3'b000, cpu_a[14], cpu_a[15:14]};
	end
	endgenerate

	// Latch SDRAM data at the end of the CPU's memory cycle.
	//
	// This used to be `always @(negedge cpu_cycle)`, i.e. clocked by a
	// logic-generated signal on ordinary routing. TimeQuest does not
	// recognise cpu_cycle as a clock at all (the design's clock list holds
	// only CLOCK_50 and the two PLL outputs), so that register's timing
	// was never analysed and its skew came out differently on every
	// build - which is exactly the behaviour seen on the board, where two
	// builds differing only in which signal drove an LED behaved
	// completely differently. Clocking it from the real 28MHz clock and
	// instant while putting the path under proper timing analysis.
	// Captured one clock after the end of the CPU's slot, not on the edge
	// itself: sdram_tn20k.v now latches read data internally at its q==0,
	// which lands just after cpu_cycle has already fallen. Sampling on
	// the falling edge therefore picked up the *previous* transaction's
	// byte - on the board that showed as the CPU fetching a constant
	// wrong value and spinning on address 0000 forever, with opcode
	// fetches still happening (so not a reset).
	// ram_page is six bits and cpu_a[13:0] is fourteen, which is exactly
	// the twenty ram_addr holds.
	//
	// There were TWO of these, both unconditional, one of them written
	// {3'b000, ram_page, cpu_a[13:0]} - twenty-three bits into a
	// twenty-bit net. Verilog trims from the top, so that one dropped
	// ram_page[5:3] and left only the bottom eight banks reachable: the
	// 1024K extension addressed nothing above 128K. Two drivers on one
	// net on top of that, so which of them won was the fitter's business
	// rather than the design's.
	//
	// The same shape of fault as the ROM slot address, and from the same
	// cause - a line dropped into the middle of an unrelated comment
	// block by an editing script.
	assign ram_addr = {ram_page, cpu_a[13:0]};

	// Moved above the arbiter, which reads ram_write: Quartus
	// accepts use-before-declaration, ModelSim does not.
	wire divmmc_lo_write = 1'b0;
	wire divmmc_hi_write = ~(divmmc_conmem & divmmc_mapram &
		~divmmc_sram_page[3] & ~divmmc_sram_page[2] &
		divmmc_sram_page[1] & divmmc_sram_page[0]);
	wire divmmc_write = (~cpu_a[13] & divmmc_lo_write) |
		(cpu_a[13] & divmmc_hi_write);
	// DivMMC's automapper stands down while the machine is running a ROM
	// out of a slot.
	//
	// It traps the reset fetch at $0000, and the trace says it wins it
	// outright: the first fetch after reset reads $0000 with paged_in
	// clear, and by the second the DivMMC page is in and the CPU is off
	// into ESXDOS. A loaded Pentagon or 128K image therefore never got
	// control at all, which is why every attempt on the board ended up in
	// the 48K BASIC no matter what had been loaded.
	//
	// The two cannot both own the reset vector, and once an image has
	// been loaded and the machine deliberately switched to it, that image
	// is what the user asked to run - ESXDOS has already done its job of
	// fetching it off the card. It comes back on a power cycle, which
	// clears the slot flags; a plain reset does not, so switching machine
	// and resetting brings the loaded ROM up rather than ESXDOS again.
	// All three machines keep DivMMC while running their own ROM, which
	// is how the real machines behave, and the entries are gated instead
	// of the whole device - see divmmc_entry_ok. What stops DivMMC
	// winning the reset fetch above is that gate: out of reset the ROM
	// select is clear on every machine, so $0000 is not an entry, and the
	// loaded image gets control.
	//
	// F10 is the way to put DivMMC out of the way once a program is
	// loaded, which some of them need: a demo running IM 1 on the ROM
	// handler with 48 BASIC paged meets the automapper at $0038 every
	// frame otherwise.

	wire ext_ram_write = (rom_enable & esxdos_downloaded[1] & divmmc_maps & divmmc_write) & ~cpu_wr_n;
	wire int_ram_write = ram_enable & ~cpu_wr_n;
	assign ram_write = int_ram_write | ext_ram_write | romld_write | bdi_img_wr;

	// ---------------------------------------------------------------
	// CPU/video SDRAM arbiter, after zx-sizif-512's ram_arbiter
	// (cpld/rtl/mem.sv).
	//
	// The old scheme nailed the CPU to one fixed SDRAM cycle per
	// 16-count window (counters 9-12) and gave video everything else.
	// That is not a bandwidth problem - a group of 8 pixels spans 8
	// SDRAM cycles and video only needs 2 of them - it is a rigidity
	// problem: an access that becomes ready just after counter 12 has
	// to sit out a whole window, and clocks.v papered over it with a
	// blanket wait state on every memory access. That cost ~0.15% of
	// the CPU's T-states, which is exactly what stops Pentagon demos
	// keeping time.
	//
	// Sizif inverts the priority: the CPU is served first and video
	// yields, because video asks far enough ahead that being pushed
	// back a cycle still leaves its data in time. Video therefore can
	// no longer read the bus at a fixed moment - it is handed its byte
	// with a data-valid strobe whenever the cycle happens to land.
	//
	// The step tag travels with the transaction rather than being read
	// from video's current state at capture time. Video has usually
	// moved on to its next request by then, and reading its live state
	// is what corrupted several earlier attempts at this.
	localparam OWN_NONE = 2'd0;
	localparam OWN_CPU  = 2'd1;
	localparam OWN_VID  = 2'd2;

	reg  [1:0]  cur_own  = OWN_NONE;   // owner of the cycle in flight
	reg  [1:0]  prev_own = OWN_NONE;   // owner of the cycle just finished
	reg  [22:0] cpu_addr_held = 23'd0;
	reg  [18:0] vid_addr_held = 19'd0;
	reg         cur_vid_step = 1'b0;
	reg         prev_vid_step = 1'b0;
	reg         cur_vid_gen = 1'b0;
	reg         prev_vid_gen = 1'b0;
	reg         cpu_served = 1'b0;
	reg         cpu_oe_held = 1'b0;
	reg         cpu_we_held = 1'b0;
	reg  [7:0]  cpu_di_held = 8'd0;
	reg         slot_tick_d = 1'b0;
	reg         slot_tick_d2 = 1'b0;

	// A request the CPU has made and that has not been answered yet.
	// esxdos_downloaded gates the DivMMC ROM because before the boot
	// copy has run there is nothing in SDRAM to fetch.
	wire cpu_needs_sdram = ram_enable |
		rom_enable;
	// The loader's port write is served by the same arbiter as a memory
	// cycle - it is a write to SDRAM like any other, and the CPU is held
	// on WAIT until it is granted, exactly as it would be for a store.
	wire cpu_mem_active  = ((~cpu_mreq_n) & ((~cpu_rd_n) | (~cpu_wr_n)) & cpu_needs_sdram)
	                       | romld_write | romld_read | bdi_img_rd | bdi_img_wr;
	// A CPU cycle is in flight while either the cycle running now or
	// the one that just ended belongs to the CPU - its answer only
	// lands two clocks after that cycle finishes.
	//
	// This was a separate flag, set at the grant and cleared when
	// prev_own said CPU. prev_own is the previous cycle's owner, so two
	// CPU cycles back to back cleared the flag two clocks after it was
	// set, while its own cycle was still running: the CPU could then be
	// granted again on top of an unfinished cycle, overwriting the held
	// address, and the answer was never credited. The request stayed up
	// with WAIT_n low and the CPU stopped for good - which is what the
	// board showed, 2511: waiting, with a request active and nothing
	// else holding it.
	wire cpu_inflight = (cur_own == OWN_CPU) | (prev_own == OWN_CPU);
	// A watchdog on top of that.
	//
	// The board still shows a request left outstanding with WAIT_n low
	// and the CPU stopped for good, so a way to deadlock remains that I
	// have not found by reading, and simulation does not reach it - the
	// workload there is far too thin. Rather than keep guessing on
	// hardware, a request that has waited more than sixteen cycle
	// boundaries is granted regardless.
	//
	// This is a backstop, not an explanation: it costs nothing when
	// things are healthy - a request is normally served within two
	// boundaries - and it keeps the machine running while the cause is
	// found.
	reg [4:0] cpu_stall_cnt = 5'd0;
	always @(posedge clock) begin
		if (cpu_mem_active == 1'b0 || cpu_served == 1'b1)
			cpu_stall_cnt <= 5'd0;
		else if (slot_tick == 1'b1 && cpu_stall_cnt != 5'd31)
			cpu_stall_cnt <= cpu_stall_cnt + 5'd1;
	end
	wire cpu_overdue = (cpu_stall_cnt >= 5'd16);

	wire cpu_wants = cpu_mem_active & ~cpu_served & (~cpu_inflight | cpu_overdue);
	wire vid_wants = ~vid_rd_n;

	wire [1:0] next_own = cpu_wants ? OWN_CPU :
	                      vid_wants ? OWN_VID : OWN_NONE;

	always @(posedge clock) begin
		slot_tick_d    <= slot_tick;
		slot_tick_d2   <= slot_tick_d;
		vid_data_valid <= 1'b0;
		vid_req_ack    <= 1'b0;

		if (slot_tick == 1'b1) begin
			prev_own      <= cur_own;
			prev_vid_step <= cur_vid_step;
			prev_vid_gen  <= cur_vid_gen;
			cur_own       <= next_own;
			// Hold the address for the whole cycle. sdram_tn20k.v opens
			// the row at the start and selects the column three clk56
			// later, so an address that moves underneath it splits one
			// transaction across two different locations.
			if (next_own == OWN_CPU) begin
				cpu_addr_held <= cpu_addr;
				// The control signals are held for the whole cycle for
				// the same reason as the address: sdram_tn20k.v opens
				// the row at q==0 but issues the read or write at
				// q==3, from whatever oe/we say at that moment. Live
				// signals that change in between turn one transaction
				// into half of two.
				cpu_oe_held   <= ((~cpu_mreq_n) & (~cpu_rd_n)) | romld_read | bdi_img_rd;  // a slot read-back is an IO cycle, so mreq_n is high
				cpu_we_held   <= ram_write;
				cpu_di_held   <= cpu_do;
			end
			if (next_own == OWN_VID) begin
				vid_addr_held <= vid_addr;
				cur_vid_step  <= vid_req_step;
				cur_vid_gen   <= vid_req_gen;
				vid_req_ack   <= 1'b1;
			end
		end

		// Two clocks after the boundary the finished cycle's byte has
		// been registered inside sdram_tn20k.v and is stable on
		// sdram_do. This is the same instant the previous fixed-slot
		// design captured at, just reached by counting from the cycle
		// boundary instead of from a cpu_cycle edge.
		if (slot_tick_d2 == 1'b1) begin
			if (prev_own == OWN_CPU) begin
				mem_do <= sdram_do;
				// Sizif's cpu_read_misaddress: only answer the request
				// if the CPU is still asking about the address the
				// cycle actually fetched. Without this the answer can
				// be credited to a later access - after a write to X,
				// a read of X straight afterwards took the write
				// cycle's leftovers.
				// Overdue accepts the answer whatever the address says.
				// Granting alone was not enough: serving is only
				// credited on an address match, so if that match never
				// comes the request waits for ever however many cycles
				// it is given - which is what the board shows, a CPU
				// executing nothing with the interrupt arriving at its
				// own pin and no way to take it.
				if (cpu_addr_held == cpu_addr || cpu_overdue == 1'b1)
					cpu_served <= 1'b1;
			end
			if (prev_own == OWN_VID) begin
				vid_do         <= sdram_do;
				vid_data_valid <= 1'b1;
				vid_data_step  <= prev_vid_step;
				vid_data_gen   <= prev_vid_gen;
			end
		end

		// The request going away retires its answer with it, so nothing
		// is ever carried over into the next access.
		if (cpu_mem_active == 1'b0) begin
			cpu_served   <= 1'b0;
		end
	end

	// The CPU runs at a steady 3.5MHz and is held only while its own
	// data is genuinely outstanding.
	assign cpu_wait_n = ~(cpu_mem_active & ~cpu_served);

	// What T80 is actually given: held by the arbiter or by an in-flight
	// DivMMC SPI transfer, whichever wants it.
	assign cpu_wait_all_n = cpu_wait_n & divmmc_wait_n & zc_wait_n;

	// CPU data bus mux
	assign cpu_di =
		// System RAM
		(ram_enable == 1'b1) ? mem_do :
		// and whatever is in the ROM area, DivMMC's memory included
		(rom_enable == 1'b1) ? mem_do :
		// the loader's status, so software can tell a missing file from
		// a loaded one before it switches machine
		(romld_read == 1'b1) ? mem_do :
		(romld_ctl_enable == 1'b1) ? {4'b0000, rom_slot_filled} :
		// IO ports
		(ula_enable == 1'b1) ? ula_do :
		// Only 0xFFFD reads back. The AY drives the bus when BC1 is
		// high with BDIR low, which is A14 set - port 0xFFFD, the
		// register read. At 0xBFFD, A14 clear, both are low and the
		// chip is inactive, so a read there gets the idle bus and not
		// the selected register. psg_enable alone does not tell the two
		// apart, so this returned register data for both and Test 4.3
		// reported the port wrong.
		((psg_enable == 1'b1) && (cpu_a[14] == 1'b1)) ? psg_do :
		(bdi_img_rd == 1'b1) ? mem_do :
		(bdi_enable == 1'b1) ? bdi_do :
		// After the Beta, not before it. $57 and $77 both fall inside
		// the Beta's register decode - A7 low with A6:A5 picking the
		// register - so while the TR-DOS ROM is paged the disk wins,
		// exactly as it does on real hardware. Programs that talk to
		// the card have paged TR-DOS out by then, which happens on
		// their first fetch at $4000 or above.
		((zc_enable == 1'b1) && ((cpu_a[7:0] == 8'h57)
		                      || (cpu_a[7:0] == 8'h77))) ? zc_do :
		// Every port in the group reads back, not just $EB.
		//
		// Restricting it to the data register was a fidelity change with
		// nothing behind it, and it sits in the DivMMC path - which is
		// the path the Spectrum machines use for the card, while
		// Pentagon uses the Z-Controller. That is exactly how the fault
		// presented: .browse working on Pentagon and on nothing else.
		(divmmc_enable == 1'b1) ? divmmc_do :
		(gs_enable == 1'b1) ? gs_do :
		// map kempston joystick port - no joystick hardware on this board, idle
		(kempston_enable == 1'b1) ? 8'b00000000 :
		// The floating bus on port 0xFF. A read of an unattached port
		// picks up whatever the ULA is fetching, which programs use to
		// find where the raster is. zx-sizif-512 gives this to port
		// 0xFF alone and not on the +2A/+3, and so does this.
		//
		// Nor on Pentagon. A real one has no attribute port at all, which
		// Test v4.3 reports in as many words, and ours answered like a
		// Sinclair. A read there now reaches the idle bus and returns
		// 0xFF, which is what a Pentagon gives.
		//
		// This costs Pentagon nothing in software terms: a program
		// written for one cannot have been using a port its hardware
		// never had, and the machines that do have it are untouched.
		((~cpu_ioreq_n) && (cpu_m1_n == 1'b1) && (cpu_a[7:0] == 8'hFF)
		 && (vid_port_ff_active == 1'b1)
		 && (machine != MACHINE_S3) && (machine != MACHINE_PENT))
			? vid_port_ff_data :
		// Idle bus
		8'b11111111;

	generate
	if (MODEL == 0) begin : rom_48k
		// DivMMC low mapping (0x0000 - 0x1fff)
		assign divmmc_lo_addr = ((divmmc_conmem == 1'b1) || (divmmc_mapram == 1'b0)) ?
			{6'b000000, cpu_a[12:0]} : {6'b010011, cpu_a[12:0]};

		// DivMMC hi mapping (0x2000 - 0x3fff)
		assign divmmc_hi_addr = {2'b01, divmmc_sram_page, cpu_a[12:0]};

		// DivMMC mapping
		assign divmmc_addr = (cpu_a[13] == 1'b0) ? divmmc_lo_addr : divmmc_hi_addr;

		// 48K, with DivMMC paged in over the ROM address space (0x0000-0x3fff)
		// when active - unlike stock 48K hardware, the trap logic in
		// divmmc.v works from the raw address bus regardless of ROM content.
		// Gated on esxdos_downloaded so this can't page into SDRAM before
		// the ESXDOS ROM is actually there.
		assign rom_addr =
			// The loader's write goes FIRST, ahead of the DivMMC mapping.
			//
			// It used to sit below it, and that was silently fatal: a dot
			// command runs with DivMMC paged in, so every byte it sent to
			// the port was addressed as DivMMC RAM instead of as the slot
			// - which is exactly the memory the command itself is
			// executing from. It overwrote its own code and ESXDOS's
			// workspace from the first byte, and being SDRAM the damage
			// survived a reset.
			//
			// The same two lines typed at the BASIC prompt worked
			// perfectly, because there DivMMC is not paged in and the
			// slot address won. That difference is what identified it.
			// romld_cnt[14:0], not romld_cnt.
			//
			// rom_addr is 20 bits and a slot is 32K, so the counter
			// contributes fifteen of them. Written with the whole 20-bit
			// counter the concatenation came to twenty-five bits, and
			// Verilog trims a too-wide value from the TOP - so
			// slot_base fell off the front and every slot was written at
			// address zero, one image on top of the last. Reads still
			// used the proper base, so the 128K slot came back holding
			// whatever had been written there last and the Pentagon and
			// TR-DOS slots came back holding nothing at all. No warning,
			// no error: the widths just quietly did not add up.
			//
			// The counter is 20 bits wide because the disk image needs
			// that reach, and the disk slot takes its own path through
			// cpu_addr rather than this one.
			// The Pentagon slot is 64K now and takes sixteen bits of the
			// counter; the others are 32K and take fifteen.
			// Sixteen bits of counter for the two 64K slots, fifteen
			// for the 32K one - the width has to match the slot or the
			// concatenation does not come to twenty bits, and Verilog
			// trims a too-wide value from the TOP, taking the base off
			// the front. That is what once wrote all three images at
			// address zero, one on top of the last.
			(romld_write | romld_read) ?
				((romld_slot == 2'd1) ? {4'd1, romld_cnt[15:0]} :
				 (romld_slot == 2'd2) ? {4'd2, romld_cnt[15:0]} :
				                        {5'd0, romld_cnt[14:0]}) :
			((esxdos_downloaded[1] == 1'b1) && (divmmc_maps == 1'b1)) ? {2'b11, divmmc_addr[17:0]} :
			// Otherwise the 48K's, on the last line, or
			// a loaded 128K or Pentagon image, 32K via page_rom_sel
			// One 64K image, four banks, addressed the way the real
			// Pentagon ROM this came from is: two lines, and the second
			// of them is the TR-DOS signal.
			//
			//   not-TR-DOS, bit4=0  bank 2  the 128 menu
			//   not-TR-DOS, bit4=1  bank 3  48 BASIC
			//   TR-DOS,     bit4=1  bank 1  TR-DOS
			//   TR-DOS,     bit4=0  bank 0  Proteus
			//
			// The last line is the whole point. The menu's Proteus entry
			// jumps into $3Dxx with the MENU ROM selected, the Beta
			// pages its half in, and because bit 4 is zero what arrives
			// is Proteus rather than TR-DOS. TR-DOS is no longer a slot
			// of its own - it is bank 1 of this image.
			// One row per machine, because the three do not agree on
			// where the image sits OR on what selects a bank inside it.
			//
			//   128K/+2   32K, one line:  $7FFD bit 4
			//   +2A/+3    64K, two lines: $1FFD bit 2 over $7FFD bit 4
			//   Pentagon  64K, two lines: TR-DOS over $7FFD bit 4
			//
			// This used to be the Pentagon row alone, for every machine.
			// A 128K with its slot filled read from the Pentagon's base
			// with the Pentagon's banking - which nothing noticed only
			// because no 128K image was ever loaded into it.
			rom_from_sd ?
				((machine == MACHINE_S128) ?
					{5'd0, page_rom_sel, cpu_a[13:0]} :
				 (machine == MACHINE_S3) ?
					{4'd2, plus3_page[1], page_rom_sel, cpu_a[13:0]} :
					{4'd1, ~trdos_active, page_rom_sel, cpu_a[13:0]}) :
			{6'b000010, cpu_a[13:0]};
	end
	endgenerate



	// first 1MB of sdram are used as ram, second 1MB sdram are used as rom
	// Both halves are combinational now. Holding the address still for
	// the whole of the SDRAM RAS->CAS sequence is the arbiter's job -
	// it captures cpu_addr into cpu_addr_held when it grants the cycle -
	// and doing it here as well only made the address the arbiter
	// captured a stale one.
	// The disk image lives in the ROM half, not the RAM half.
	//
	// It used to sit at $40000 with the RAM, which is Spectrum RAM banks
	// 16 to 55 - precisely the memory a 1024K RAM disk wants. The two
	// cannot share it, and the RAM disk is what Proteus needs somewhere
	// to copy an image to. So the image moves out and the whole megabyte
	// of RAM goes back to the machine.
	//
	// rom_addr $14000 is the first free address above the three ROM
	// slots, and DivMMC starts at $80000, so there are 432K here. That is
	// plenty: slot 3 only ever holds the boot image now - anything else
	// Proteus loads goes to its RAM disk, not through here.
	// The four drives live above the old two megabytes, a megabyte apart.
	//
	// The chip is 8MB - sdram_tn20k.v decodes addr[22:0], four banks of
	// 4096 rows by 256 columns of 16 bits - and we were using a quarter
	// of it. Squeezing drives into what was left below DivMMC gave one
	// full disk and 16K of change; there was no room for C and D at any
	// useful size, and shrinking them all to fit would have been the
	// wrong trade.
	//
	// So cpu_addr goes from 21 bits to 23 and the drives go to $200000,
	// one megabyte of stride each, 640K used of it. The first two
	// megabytes keep their layout exactly: RAM below $100000, ROM slots
	// and DivMMC above it. Nothing that worked has moved.
	wire [22:0] drive_area = 23'h200000 + {bdi_drive, 20'd0} + bdi_img_addr;
	wire [22:0] disk_area  = 23'h200000 + {romld_drive, 20'd0} + romld_cnt;
	assign cpu_addr =
		(bdi_img_rd | bdi_img_wr) ? drive_area :
		((romld_write | romld_read) & disk_slot) ? disk_area :
		(ram_enable == 1'b1) ? {3'b000, ram_addr} : {3'b001, rom_addr};

	// Video from bank 7 (128K/+3)
	// Video from bank 5
	// 16-bit address, LSb selects high/low byte
	// Snow.
	//
	// In an M1 cycle the Z80 puts the refresh address I:R on the bus. On
	// a 48K, if I points into $40-$7F that address lands in the display
	// bank, and the ULA - which is fetching a display byte at the same
	// moment - takes it instead of its own. The wrong byte reaches the
	// screen, and because R steps every M1 the spoiled cells crawl,
	// which is what the effect looks like.
	//
	// The substitution is the whole of it: same bank, the ULA's own
	// address replaced by the low fourteen bits of I:R. Nothing else in
	// the machine changes, and no timing moves - the fetch still happens
	// when it always did, it just reads somewhere else.
	//
	// Sinclair machines only. Pentagon's memory is not shared this way
	// and shows no snow.
	wire snow_now = (machine != MACHINE_PENT)
	                & (cpu_rfsh_n == 1'b0)
	                & (cpu_a[15:14] == 2'b01);
	// The ULA keeps its own HIGH address bits - the third of the screen
	// and the pixel row - and only the low byte is taken from R. On the
	// bus the two drivers meet on the low lines; the high ones are the
	// ULA's alone. So the spoiled byte comes from the same 256-byte
	// block, which is why real snow is a ripple along a line rather than
	// rubbish from elsewhere on the screen.
	//
	// Substituting all thirteen bits, R and the low bits of I together,
	// pulls the fetch into an unrelated part of the display and looks
	// nothing like it.
	wire [12:0] vid_a_eff = snow_now ? {vid_a[12:8], cpu_a[7:0]} : vid_a[12:0];

	assign vid_addr = (page_shadow_scr == 1'b1) ? {6'b001110, vid_a_eff} :
		{6'b001010, vid_a_eff};

	// 128K-style paging register (port 0x7FFD), kept live even in the 48K
	// build: it doesn't cost any block RAM (just address decode + 3 FFs),
	// and page_ram_sel[2:0] still genuinely selects which of the 8 SDRAM
	// RAM banks is mapped at 0xC000-0xFFFF (see ram_page above) - software
	// that OUTs to 0x7FFD can bank-switch RAM even without the paged 128K
	// ROM. page_rom_sel has no effect in the 48K rom_48k address generate.
	reg     preg_disable;
	reg     prom_sel;
	reg     pshadow_scr;
	reg     [2:0] pram_sel;
	// Pentagon 1024 keeps its extra page bits in the top three bits of
	// the same 0x7FFD port, where a 128K has the paging lock and the
	// unused pair. Six bits give 64 banks of 16K.
	reg     [2:0] pram_hi;
	// Taken on the start of the OUT, not on the level while psg_clken
	// happens to be high.
	//
	// psg_clken fires once every 16 clocks and an IO cycle lasts about
	// 20, so whether a write to 0x7FFD was seen at all depended on
	// where the CPU's T-states happened to fall. Simulation of a
	// program that pages bank 1, then bank 2, then bank 1 again caught
	// it: only the middle OUT took effect, so the machine reported
	// itself as 48K however often software asked for a bank. This is
	// the same fault the DivMMC SPI strobe had, for the same reason.
	reg page_wr_d = 1'b0;
	wire page_wr = page_enable & ~cpu_wr_n;
	always @(posedge clock or negedge reset_n) begin
		if (reset_n == 1'b0) begin
			preg_disable <= 1'b0;
			prom_sel <= 1'b0;
			pshadow_scr <= 1'b0;
			pram_sel <= 3'b000;
			pram_hi  <= 3'b000;
			page_wr_d <= 1'b0;
		end else begin
			page_wr_d <= page_wr;
			if (page_wr == 1'b1 && page_wr_d == 1'b0 && preg_disable == 1'b0) begin
				// On Pentagon 1024 bit 5 is a page bit, not the paging
				// lock, so the lock must never engage there - otherwise
				// the first write selecting a high bank would freeze the
				// port for good.
				preg_disable <= ext1024 ? 1'b0 : cpu_do[5];
				prom_sel <= cpu_do[4];
				pshadow_scr <= cpu_do[3];
				pram_sel <= cpu_do[2:0];
				// Bits 7:5 are an extended bank number only when the
				// 1024K extension is on. On a plain 128K or a Pentagon
				// bit 5 is the paging lock and 6:7 mean nothing, so
				// taking them as bank bits regardless moved the bank at
				// $C000 by eight the moment anything wrote the lock -
				// and the machine lost the RAM out from under itself.
				// Test v4.3 hung exactly there, on its $7FFD test.
				pram_hi  <= ext1024 ? cpu_do[7:5] : 3'b000;
			end
		end
	end
	assign page_rom_sel = prom_sel;
	assign page_shadow_scr = mem128 & pshadow_scr;

	// Port $1FFD - the +2A/+3's second paging register.
	//
	// Decoded the way that machine does it: A15, A14, A13 and A1 clear
	// with A12 set, and gated on the machine itself so nothing else can
	// see the port. Taken on the START of the write, like $7FFD above -
	// a level test catches one OUT several times over.
	//
	// Only two of its five bits do anything here. Bit 3 is the disk
	// motor and bit 4 the printer strobe, and there is neither a drive
	// nor a printer on this board, so capturing them would be writing
	// registers nothing can read.
	wire plus3_enable = (machine == MACHINE_S3) & (~cpu_ioreq_n) & cpu_m1_n & ~covox_dd
	                    & cpu_a[0] & cpu_a[12]
	                    & ~(cpu_a[15] | cpu_a[14] | cpu_a[13] | cpu_a[1]);
	wire plus3_wr = plus3_enable & ~cpu_wr_n;
	reg  plus3_wr_d    = 1'b0;


	always @(posedge clock or negedge reset_n) begin
		if (reset_n == 1'b0) begin
			plus3_wr_d    <= 1'b0;
			plus3_special <= 1'b0;
			plus3_page    <= 2'b00;
		end else begin
			plus3_wr_d <= plus3_wr;
			if (plus3_wr == 1'b1 && plus3_wr_d == 1'b0) begin
				plus3_special <= cpu_do[0];
				plus3_page    <= cpu_do[2:1];
			end
			// Leaving +2A/+3 drops the all-RAM mode. On any other
			// machine it would take the ROM away from under a program
			// that has one, with nothing to come back to.
			if (machine != MACHINE_S3)
				plus3_special <= 1'b0;
		end
	end
	// In 48K mode the paging register still exists and can be written,
	// but has no effect: bank 0 at 0xC000 and the normal screen is
	// exactly the 48K machine's layout.
	assign page_ram_sel =
		(mem128 == 1'b0)  ? 6'b000000 :
		(ext1024 == 1'b1) ? {pram_hi, pram_sel} :
		                    {3'b000, pram_sel};

	// Picture out: the finished raster into the framebuffer, and HDMI or
	// the LCD out of it.
	wire [16:0] fb_raddr;
	wire [3:0]  fb_rdata;
	wire        fb_row4;
	framebuffer fb (
		.clk(clock),
		.ce(vid_clken),
		.hcnt(vid_hcnt),
		.vcnt(vid_vcnt),
		.hlast(vid_hlast),
		.vlast(vid_vlast),
		.pentagon(machine == MACHINE_PENT),
		.osd(vid_osd_active),
		.r(vid_r_out),
		.g(vid_g_out),
		.b(vid_b_out),
		.row4(fb_row4),
		.rclk(clk_pix),
		.raddr(fb_raddr),
		.rdata(fb_rdata)
	);
`ifdef LCD
	assign LCD_BL = 1'b1;
	lcd_out lcd (
		.clk(clk_pix),
		.resetn(hdmi_locked),
		.zoom(1'b0),
		.row4(fb_row4),
		.fb_addr(fb_raddr),
		.fb_data(fb_rdata),
		.lcd_clk(LCD_CLK),
		.lcd_hs(LCD_HS),
		.lcd_vs(LCD_VS),
		.lcd_de(LCD_DE),
		.lcd_r(LCD_R),
		.lcd_g(LCD_G),
		.lcd_b(LCD_B)
	);
`else
	wire        snd_req;
	wire [15:0] snd_l, snd_r;
	hdmi_sampler snd_hdmi (
		.clk(clock),
		.resetn(pll_locked),
		.mono(mono_sum),
		.gs_l(stereo_l),
		.gs_r(stereo_r),
		.req(snd_req),
		.pcm_l(snd_l),
		.pcm_r(snd_r)
	);
	hdmi_out hdmi (
		.clk_pix(clk_pix),
		.clk_ser(clk_ser),
		.resetn(hdmi_locked),
		.genlock(genlock),
		.row4(fb_row4),
		.fb_addr(fb_raddr),
		.fb_data(fb_rdata),
		.snd_req(snd_req),
		.snd_l(snd_l),
		.snd_r(snd_r),
		.tmds_clk_p(tmds_clk_p),
		.tmds_clk_n(tmds_clk_n),
		.tmds_d_p(tmds_d_p),
		.tmds_d_n(tmds_d_n)
	);
`endif

	// share SDRAM between CPU and Video. This must stay combinational (not
	// clocked): sdram_tn20k.v's internal ACTIVE->CAS state machine runs on
	// clk56 with only a 3-cycle RAS-to-CAS latency, and registering this mux
	// on posedge clock adds up to a full clock-cycle of extra latency
	// between cpu_cycle changing and sdram_we/addr/di reflecting it --
	// enough to shift the row-select (ACTIVE) and column/data-select (CAS)
	// phases of one transaction onto two different requesters, silently
	// corrupting the target address.
	always @* begin
		if (sdram_skip == 1'b1) begin
			// The cycle of a dropped slot. Whoever owned the last one
			// still does as far as cur_own is concerned, and must not
			// get its access a second time.
			sdram_oe = 1'b0;
			sdram_we = 1'b0;
			sdram_di = 8'b00000000;
			sdram_addr = {6'b000000, vid_addr_held};
		end else if (from_wr == 1'b1) begin
			// a ROM byte from the flash, to {3'b001, rom_addr}. The CPU is
			// held in reset for all of this, so it's safe to just
			// override the normal cpu/video arbitration outright.
			sdram_oe = 1'b0;
			sdram_we = 1'b1;
			sdram_di = from_dout_h;
			sdram_addr = {5'b00001, from_addr_h};
		end else if (boot_zero_wr == 1'b1) begin
			// zeroing the DivMMC sram pages: {2'b11, 2'b01, page, offset}
			sdram_oe = 1'b0;
			sdram_we = 1'b1;
			// or an empty disk
			sdram_di = boot_fmt != 2'd0 ? boot_fmt_byte : 8'h00;
			sdram_addr = boot_fmt != 2'd0 ? {2'b00, boot_fmt_addr} :
			             {4'b0000, 4'b1111, boot_zero_addr[16:13], boot_zero_addr[12:0]};
		end else if (cur_own == OWN_CPU) begin
			// All held at the grant, see the arbiter above.
			sdram_oe = cpu_oe_held;
			sdram_we = cpu_we_held;
			sdram_di = cpu_di_held;
			// The held address, not the live one: the CPU may move on
			// mid-cycle, and sdram_tn20k.v needs one address for the
			// whole RAS-to-CAS sequence.
			sdram_addr = {2'b00, cpu_addr_held};
		end else if (cur_own == OWN_VID) begin
			sdram_oe = 1'b1;
			sdram_we = 1'b0;    // video never writes
			sdram_di = 8'b00000000;
			sdram_addr = {6'b000000, vid_addr_held};
		end else begin
			// nobody asked for this cycle - leave it idle so
			// sdram_tn20k.v can slot a refresh into it
			sdram_oe = 1'b0;
			sdram_we = 1'b0;
			sdram_di = 8'b00000000;
			sdram_addr = {6'b000000, vid_addr_held};
		end
	end

endmodule

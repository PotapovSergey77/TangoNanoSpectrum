//
// sdram_tn20k.v
//
// sdram controller for the SDRAM inside the GW2AR-18 of the Tang Nano
// 20K, adapted by way of the EP4CE6 board's from the MiST board sdram.v.
//
// The chip is 64Mbit, 2M x 32: four banks, 11-bit row, 8-bit column. The
// machine still sees eight megabytes of bytes; addr[1:0] picks the lane.
//
// Original copyright (c) 2013 Till Harbaum <till@harbaum.org>
// Licensed under the GNU General Public License v3 (or later).
//
// Adaptation copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com),
// released under the same licence.
//

module sdram_tn20k (

	// interface to the SDRAM chip (2M x 32)
	inout [31:0]  		sd_data,    // 32 bit bidirectional data bus
	output reg [10:0]	sd_addr,    // 11 bit multiplexed address bus
	output reg [3:0] 	sd_dqm,     // four byte masks
	output reg [1:0] 	sd_ba,      // four banks
	output 				sd_cs,      // a single chip select
	output 				sd_we,      // write enable
	output 				sd_ras,     // row address select
	output 				sd_cas,     // columns address select

	// cpu/chipset interface
	input 		 		init,			// init signal after FPGA config to initialize RAM
	input 		 		clk,			// sdram is accessed at up to 128MHz
	input					clkref,		// reference clock to sync to

	input [7:0]  		din,			// data input from chipset/cpu
	output [7:0]  dout,				// data output to chipset/cpu (registered)
	output reg    ready = 1'b0,	// the chip is initialised
	input [24:0]   	addr,       // byte address (addr[22:0] decoded, giving 8MB usable)
	input 		 		oe,         // cpu/chipset requests read
	input 		 		we,         // cpu/chipset requests write
	input				refresh_sync, // restart the refresh schedule on its falling edge

	// A second port, for General Sound: whole 32-bit words in bank 3,
	// the top two megabytes, which nothing else touches. Its accesses
	// are threaded between the commands of the first port's in the same
	// eight clocks, so it costs the machine nothing at all - see below.
	// A request is b_req differing from b_done; the rest stands still
	// until b_done follows.
	input             b_req,
	input             b_we,
	input      [18:0] b_addr,     // word address: row, column
	input      [31:0] b_din,
	output reg [31:0] b_dout,
	output reg        b_done = 1'b0
);

// falling edge on oe/we/rfsh starts state machine

// no burst configured
localparam RASCAS_DELAY   = 3'd3;   // tRCD=20ns -> 2 cycles@57MHz
localparam BURST_LENGTH   = 3'b000; // 000=1, 001=2, 010=4, 011=8
localparam ACCESS_TYPE    = 1'b0;   // 0=sequential, 1=interleaved
localparam CAS_LATENCY    = 3'd3;   // 2/3 allowed
localparam OP_MODE        = 2'b00;  // only 00 (standard operation) allowed
localparam NO_WRITE_BURST = 1'b1;   // 0= write burst enabled, 1=only single access write

// 11-bit mode register: A10 reserved(0), A9 wburst, A8:A7 opmode,
// A6:A4 cas latency, A3 access type, A2:A0 burst length
localparam MODE = { 1'b0, NO_WRITE_BURST, OP_MODE, CAS_LATENCY, ACCESS_TYPE, BURST_LENGTH};


// ---------------------------------------------------------------------
// ------------------------ cycle state machine ------------------------
// ---------------------------------------------------------------------

localparam STATE_IDLE      = 3'd0;   // first state in cycle
localparam STATE_CMD_START = 3'd0;   // state in which a new command can be started
localparam STATE_CMD_CONT  = STATE_CMD_START  + RASCAS_DELAY; // 4 command can be continued
localparam STATE_LAST      = 3'd7;   // last state in cycle

// Explicit power-up value. Cyclone IV registers come out of
// configuration at 0 anyway, so this changes nothing on hardware - but
// without it the counter is X in simulation and, because every branch
// of the condition below tests q, it stays X forever and the
// controller never issues a single command.
reg [2:0] q = 3'd0;
always @(posedge clk) begin
	// 56Mhz counter synchronous to 7 Mhz clkref
   // force counter to pass state 5->6 exactly after the rising edge of clkref
	// since clkref is two clocks early
   if(((q == 0) && ( clkref == 0)) ||
		((q == 7) && ( clkref == 1)) ||
      ((q != 0) && (q != 7)))
			q <= q + 3'd1;
end

// ---------------------------------------------------------------------
// --------------------------- startup/reset ---------------------------
// ---------------------------------------------------------------------

// The chip wants 200us of nothing after power-up. 2047 q cycles are
// 287us, and the initialisation itself sits in the last of them.
reg [10:0] reset = 11'h7ff;
always @(posedge clk) begin
	if(init)	reset <= 11'h7ff;
	else if((q == STATE_LAST) && (reset != 0))
		reset <= reset - 11'd1;
	ready <= !init && (reset == 0);
end

// ---------------------------------------------------------------------
// ------------------ generate ram control signals ---------------------
// ---------------------------------------------------------------------

// all possible commands
localparam CMD_INHIBIT         = 4'b1111;
localparam CMD_NOP             = 4'b0111;
localparam CMD_ACTIVE          = 4'b0011;
localparam CMD_READ            = 4'b0101;
localparam CMD_WRITE           = 4'b0100;
localparam CMD_BURST_TERMINATE = 4'b0110;
localparam CMD_PRECHARGE       = 4'b0010;
localparam CMD_AUTO_REFRESH    = 4'b0001;
localparam CMD_LOAD_MODE       = 4'b0000;

reg [3:0] sd_cmd;   // current command sent to sd ram

// drive control signals according to current command
assign sd_cs  = sd_cmd[3];
assign sd_ras = sd_cmd[2];
assign sd_cas = sd_cmd[1];
assign sd_we  = sd_cmd[0];

reg [6:0] refresh_timer = 7'd0;
reg       refresh_due   = 1'b0;
reg       refresh_cycle = 1'b0;
reg       read_cycle    = 1'b0;

reg  b_act  = 1'b0;              // the second port has this cycle
reg  b_we_r = 1'b0;
wire b_pend = (b_req != b_done);
wire b_writing = b_act && b_we_r;   // at q==0: its WRITE has only just gone out

// drive ram data lines when writing, set them as inputs otherwise
// the eight bits are sent on both bytes ports. Which one's actually
// written depends on the state of dqm of which only one is active
// at a time when writing
// Driven only around the WRITE command at STATE_CMD_CONT, not for the
// whole cycle.
//
// The chip samples write data on the WRITE command itself, so driving
// the bus from q==0 is unnecessary - and harmful. Read data from the
// previous cycle is latched into dout_r at q==0 (below), and if this
// cycle is a write, the FPGA was already driving the bus by then, so
// dout_r captured the byte being written instead of the byte being
// read. Whoever asked for that read got the CPU's write data instead:
// content unrelated to the address requested, changing with CPU
// activity. That is what the artefacts on screen were, and the reason
// they were absent in the DivMMC browser at rest - where the CPU reads
// constantly but hardly writes - and present in BASIC, where the
// flashing cursor writes.
//
// During q==3 and q==4 for the first port, whose WRITE is out in the
// latter, and during q==0 for the second. From registers, because the
// second has one clock only and no time in it to spend on logic.
reg        sd_data_drive = 1'b0;
reg [31:0] sd_data_out;
always @(posedge clk) begin
	sd_data_drive <= (we && (q == 3'd2 || q == 3'd3)) ||
	                 (b_act && b_we_r && q == STATE_LAST);
	sd_data_out   <= (q == STATE_LAST) ? b_din : {4{din}};
end
assign sd_data = sd_data_drive ? sd_data_out : 32'bz;

// The second port's place in the cycle. The command bus is free but for
// q==0 and q==3:
//
//   after q   first port     second port
//   0         ACTIVE
//   1                        ACTIVE, bank 3
//   3         READ/WRITE
//   5                        READ, auto precharge
//   7         data taken     WRITE, auto precharge
//   0         (bus left alone)
//   1                        data taken, b_done
//
// The WRITE comes last for a reason. A write to any bank cuts short a
// read whose data is not out yet, and it used to go out at q==4, one
// clock behind the first port's READ: the machine then read whatever was
// left on the bus. Up to a third of its reads were wrong while General
// Sound was writing - on the board; the memory model did not know the
// rule until simulation/hwtest/memtest.v found it there.
//
// The empty clock in front of the second port's data matters too. The
// FPGA's registers get their clock some nanoseconds after the pin does,
// so data is taken late, when the chip has already let go of it; that
// works only because an idle bus keeps its last value. tb_sdram.v's
// +LATE is there to show it.
//
// After a read bank 3 is precharged again by the next q==0, so a refresh
// may follow at once. After a write it is not, and the refresh waits for
// the cycle after. The cycle of a refresh itself is left alone.
//
// Always whole words, never masked.
always @(posedge clk) begin
	if (q == 3'd1) begin
		if (b_act) begin
			b_dout <= sd_data;
			b_done <= b_req;
			b_act  <= 1'b0;
		end else begin
			b_act  <= b_pend && !refresh_cycle && (reset == 0);
			b_we_r <= b_we;
		end
	end
end


// READ goes out after the edge that ends q==3 and the chip takes it just
// before the next one. With a latency of three the data is then on the
// bus around the edge that ends q==7, and that is where it is taken.
//
// dout itself still changes at q==0, as it always has: the arbiter in
// tn20k_spectrum.v counts its clocks to that moment. read_cycle and
// rd_sel are reassigned at the same edge for the cycle just starting, so
// what is read of them here is still the finishing cycle's.
reg [31:0] word_r;
reg [7:0]  dout_r;
reg [1:0]  rd_sel = 2'd0;
always @(posedge clk) begin
	if (q == STATE_LAST)
		word_r <= sd_data;
	if (q == 3'd0) begin
		if (read_cycle)
			dout_r <= word_r[8*rd_sel +: 8];
		rd_sel <= addr[1:0];
	end
end
assign dout = dout_r;

// ---------------------------------------------------------------------
// ------------------------- forced refresh ----------------------------
// ---------------------------------------------------------------------
//
// AUTO_REFRESH used to be issued only on cycles where neither oe nor we
// happened to be asserted. That is fine while the bus is mostly idle,
// but the video controller reads SDRAM continuously through the whole
// active display area, so those idle cycles nearly vanish and the chip
// stops being refreshed. Its contents then decay in tens of ms - which
// is exactly the observed board behaviour: with video's SDRAM reads
// disabled the very same build booted ESXDOS through to the 48K ROM,
// and with video enabled it ran off into RAM, while the ROM image was
// verified byte-perfect (16384/16384) by a check that ran with video
// held in reset and therefore refreshing normally.
//
// So take a cycle for refresh on a fixed schedule instead of hoping for
// a gap. The part needs 4096 refreshes per 64ms.
//
// One every 32 q cycles - ~4.6us - was the first schedule here, and it
// is three to four times more often than the part asks for: it covers
// all 4096 rows in ~19ms against a 64ms requirement, and takes a
// thirty-second of the bandwidth to do it. That margin is not free. A
// refresh cycle takes a slot the CPU could have had, on a counter of
// its own that has no relation to the 224-T-state line, so the T-states
// it steals land in a different place in every line. A program stepping
// along the border with OUTs then finds the gaps between them uneven -
// which is exactly the symptom that no contention trim could reach,
// because contention has nothing to do with it.
//
// Back to 32 q cycles. Stretching it to 96 was tried to stop refresh
// stealing T-states unevenly along the line - measured afterwards, it
// steals none at all: CPU enables taken/offered came out 53760/53760 in
// the border, zero lost. So the wider margin costs nothing and is worth
// keeping: ~19ms to cover all 4096 rows against a 64ms requirement.

// The schedule above is 32 q cycles, and a q cycle is half a T-state, so
// a refresh comes every 16 T. Whether that is invisible depends entirely
// on the machine's frame length:
//
//   48K       69888 T / 16 = 4368     exact
//   Pentagon  71680 T / 16 = 4480     exact
//   128K, +3  70908 T / 16 = 4431.75  NOT exact, 12 T over
//
// Where it divides, every frame steals its cycles at the same points of
// the raster and nothing can see it. On the 128K and +3 the phase walks
// 12 T a frame - which is 4 T backwards, 8 pixels - and returns after
// four frames. A program timing its border from the interrupt then paints
// it in one of four places, and the top border jitters by 8 pixels with
// the wrong position showing more often than the right one. That is
// scroll17-128, exactly, and it is why FUSE has never shown it: FUSE has
// no DRAM to refresh.
//
// So restart the count at the top of each frame for the machines that
// need it. refresh_sync is the frame pulse, already gated by machine in
// tn20k_spectrum.v, so on the 48K and Pentagon it never arrives and their
// schedule is bit-for-bit what it always was.
reg refresh_sync_d = 1'b0;

always @(posedge clk) begin
	refresh_sync_d <= refresh_sync;

	if (refresh_sync_d == 1'b1 && refresh_sync == 1'b0) begin
		refresh_timer <= 7'd0;
	end else if (q == STATE_LAST) begin
		if (refresh_timer == 7'd31) begin
			refresh_timer <= 7'd0;
			refresh_due   <= 1'b1;
		end else begin
			refresh_timer <= refresh_timer + 7'd1;
		end
	end
	if (q == STATE_CMD_START && refresh_due && !(we || oe) && !b_writing)
		refresh_due <= 1'b0;
end

always @(posedge clk) begin
	sd_cmd <= CMD_INHIBIT;  // default: idle

	if(reset != 0) begin
		// initialization takes place at the end of the reset phase
		if(q == STATE_CMD_START) begin

			if(reset == 13) begin
				sd_cmd <= CMD_PRECHARGE;
				sd_addr[10] <= 1'b1;      // precharge all banks
			end

			// The eight refreshes the chip asks for before the mode.
			if(reset <= 11 && reset >= 4)
				sd_cmd <= CMD_AUTO_REFRESH;

			if(reset == 2) begin
				sd_cmd <= CMD_LOAD_MODE;
				sd_addr <= MODE;
				sd_ba <= 2'b00;
			end

		end
	end else begin
		// normal operation.
		//
		// The decision for the whole q cycle is taken once, at
		// STATE_CMD_START, and remembered: a refresh must suppress the
		// CAS phase too, otherwise a column access would be issued
		// against a row that was never opened.
		if(q == STATE_CMD_START) begin
			refresh_cycle <= !(we || oe) && !b_writing && (refresh_due || !b_pend);
			read_cycle    <= oe && !we;

			// Refresh only when the bus is otherwise idle. Preempting a
			// requester silently DROPS that access - the transaction is
			// suppressed but nothing tells the requester, so a write is
			// lost or a read returns stale data. With refresh every 32 q
			// cycles and accesses every 4, that lost roughly one access
			// in eight on each pass, which showed up as ~37% of a 16K
			// RAM write/read-back test failing, on all eight data bits.
			if(refresh_due && !(we || oe) && !b_writing) begin
				sd_cmd <= CMD_AUTO_REFRESH;
			end else if(we || oe) begin
				// RAS phase - 11 bit row address
				sd_cmd <= CMD_ACTIVE;
				sd_addr <= addr[20:10];
				sd_ba <= addr[22:21];
				sd_dqm <= 4'b0000;
			end else if (!b_pend && !b_writing) begin
				// bus idle anyway - may as well refresh
				sd_cmd <= CMD_AUTO_REFRESH;
			end
		end

		// CAS phase - 8 bit column address, A10 forces auto precharge
		if(q == STATE_CMD_CONT && !refresh_cycle && (we || oe)) begin
			sd_cmd <= we?CMD_WRITE:CMD_READ;
			sd_addr <= { 3'b100, addr[9:2] };  // auto precharge
			sd_ba   <= addr[22:21];
			// The byte is on all four lanes; the masks decide which is
			// written, so the neighbours sharing the word survive. The
			// chip samples them with the write command, and this is that
			// command. They go back to 0 right after it. Reads take all
			// four.
			if (we)
				sd_dqm <= ~(4'b0001 << addr[1:0]);
		end

		if (q == 3'd1 && b_pend && !b_act && !refresh_cycle) begin
			sd_cmd  <= CMD_ACTIVE;
			sd_addr <= b_addr[18:8];
			sd_ba   <= 2'b11;
		end
		if (b_act && q == (b_we_r ? STATE_LAST : 3'd5)) begin
			sd_cmd  <= b_we_r ? CMD_WRITE : CMD_READ;
			sd_addr <= { 3'b100, b_addr[7:0] };
			sd_ba   <= 2'b11;
		end
		if (q == 3'd4)
			sd_dqm <= 4'b0000;
	end
end

endmodule

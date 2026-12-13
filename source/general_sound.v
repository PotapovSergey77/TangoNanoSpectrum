// general_sound.v
//
// General Sound: a sound card with a Z80 of its own, 32K of ROM, all
// but 32K of two megabytes of RAM (see PAGES) and four 8-bit DACs, each with a 6-bit volume.
//
// The Spectrum sees two ports and nothing else:
//
//   $BB  write  command          read  status: bit 7 data, bit 0 command
//   $B3  write  data to the card read  data from the card
//
// Inside, ports 0 to $B: 0 the 32K page at $8000, 1 the command, 2 and 3
// data in and out, 4 the status, 5 clears the command flag, 6 to 9 the
// volumes, $A and $B set the flags from bits of 0 and 9. $0000 is the
// first half of the ROM, $4000 the first 16K of RAM. A DAC is loaded by
// READING $6000-$7FFF, address bits 8 and 9 choosing which - that is how
// the card's own program plays sound, 37500 times a second.
//
// The card had 12MHz without wait states. This one has 16, see CLOCK, and
// waits only when its cache misses. Pitch and tempo do not depend on it:
// they hang off the 37500Hz interrupt, which is made separately.
//
// Memory is bank 3 of the SDRAM through the controller's second port,
// behind 4K of direct-mapped, write-through cache, 32-bit lines. Page 0
// is the ROM, put there at power-up by flash_rom.v.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)

module general_sound #(
	// Memory fitted, in pages of 32K with the ROM as one. The card's
	// program tests all of it after every reset, 0.15s a page. All 64,
	// two megabytes, take nine seconds. The usual 512K card is 16 and 2s,
	// but has no room for some modules: Fountain's is 654K, and its drums
	// come last in it.
	parameter PAGES = 64,
	// The processor's clock in halves of a megahertz: CLOCK enables are
	// spread over every 57 clocks of 28.5MHz. 24 is the original 12MHz.
	parameter CLOCK = 32
) (
	input             clk,        // 28.5MHz
	input             reset_n,

	// The Spectrum's side
	input             cs,         // an IO cycle at $B3 or $BB
	input             a3,         // 1: $BB
	input             rd,
	input             wr,
	input      [7:0]  din,
	output     [7:0]  dout,

	// sdram_tn20k.v, second port
	output reg        m_req = 1'b0,
	output reg        m_we  = 1'b0,
	output reg [18:0] m_addr,
	output reg [31:0] m_dout,
	input      [31:0] m_din,
	input             m_done,

	output reg signed [14:0] left,
	output reg signed [14:0] right
);
	wire        m1_n, mreq_n, iorq_n, rd_n, wr_n;
	wire [15:0] a;
	wire [7:0]  cdo;
	wire [7:0]  cdi;
	reg         int_n = 1'b1;
	reg         ce    = 1'b0;
	reg  [5:0]  acc   = 6'd0;
	wire        stall;
	wire        cen   = ce & ~stall;

	T80se cpu (
		.RESET_n(reset_n), .CLK_n(clk), .CLKEN(cen),
		.WAIT_n(1'b1), .INT_n(int_n), .NMI_n(1'b1), .BUSRQ_n(1'b1),
		.M1_n(m1_n), .MREQ_n(mreq_n), .IORQ_n(iorq_n), .RD_n(rd_n), .WR_n(wr_n),
		.RFSH_n(), .HALT_n(), .BUSAK_n(),
		.A(a), .DI(cdi), .DO(cdo), .MC(), .TS(), .IO_CYC(), .IDLE_CYC());

	always @(posedge clk or negedge reset_n)
		if (!reset_n) begin
			ce  <= 1'b0;
			acc <= 6'd0;
		end else if (!(ce && stall)) begin
			// A stalled enable waits; the count waits with it.
			ce  <= (acc + CLOCK >= 57);
			acc <= (acc + CLOCK >= 57) ? acc + CLOCK - 57 : acc + CLOCK;
		end

	// ---- interrupt: 28.5MHz / 760 = 37500Hz, held until taken
	reg [9:0] idiv = 10'd0;
	always @(posedge clk or negedge reset_n)
		if (!reset_n) begin
			idiv  <= 10'd0;
			int_n <= 1'b1;
		end else begin
			idiv <= (idiv == 10'd759) ? 10'd0 : idiv + 10'd1;
			if (!iorq_n && !m1_n)     int_n <= 1'b1;
			else if (idiv == 10'd759) int_n <= 1'b0;
		end

	// ---- ports
	reg  [5:0] page = 6'd0;
	reg  [7:0] cmd = 8'd0, dat_in = 8'd0, dat_out = 8'd0;
	reg        f_dat = 1'b0, f_cmd = 1'b0;
	reg  [5:0] vol [0:3];

	// The Spectrum's accesses once each: writes as they begin, when the
	// byte is already there; reads as they end, so that the flag cannot
	// invite the next byte in before this one has been taken.
	reg  wr_d = 1'b0, rd_d = 1'b0;
	wire zx_wr  = cs & wr & ~wr_d;
	wire zx_rde = rd_d & ~(cs & rd & ~a3);
	wire io_rd  = !iorq_n && m1_n && !rd_n && cen;
	wire io_wr  = !iorq_n && m1_n && !wr_n && cen;
	wire io     = io_rd | io_wr;

	always @(posedge clk or negedge reset_n)
		if (!reset_n) begin
			wr_d    <= 1'b0;
			rd_d    <= 1'b0;
			page    <= 6'd0;
			cmd     <= 8'd0;
			dat_in  <= 8'd0;
			dat_out <= 8'd0;
			f_dat   <= 1'b0;
			f_cmd   <= 1'b0;
			vol[0]  <= 6'd0;
			vol[1]  <= 6'd0;
			vol[2]  <= 6'd0;
			vol[3]  <= 6'd0;
		end else begin
			wr_d <= cs & wr;
			rd_d <= cs & rd & ~a3;

			if (io) case (a[3:0])
				4'h2: f_dat <= 1'b0;
				4'h3: f_dat <= 1'b1;
				4'h5: f_cmd <= 1'b0;
				4'ha: f_dat <= ~page[0];
				4'hb: f_cmd <= vol[3][5];
				default: ;
			endcase
			if (io_wr) case (a[3:0])
				4'h0: page    <= cdo[5:0];
				4'h3: dat_out <= cdo;
				4'h6: vol[0]  <= cdo[5:0];
				4'h7: vol[1]  <= cdo[5:0];
				4'h8: vol[2]  <= cdo[5:0];
				4'h9: vol[3]  <= cdo[5:0];
				default: ;
			endcase

			// Last, so that a fresh byte from the Spectrum is never lost
			// to the card finishing with the one before.
			if (zx_rde && !(io_wr && a[3:0] == 4'h3)) f_dat <= 1'b0;
			if (zx_wr) begin
				if (a3) begin cmd    <= din; f_cmd <= 1'b1; end
				else    begin dat_in <= din; f_dat <= 1'b1; end
			end
		end

	assign dout = a3 ? {f_dat, 6'b111111, f_cmd} : dat_out;

	// ---- memory. Byte address: page, offset in 32K.
	wire [5:0]  pg  = a[15] ? page : {5'd0, a[14]};
	wire [20:0] ma  = {pg, a[15] & a[14], a[13:0]};
	wire        rom = (pg == 6'd0);
	wire        none = ({1'b0, pg} >= PAGES);

	// Cache: word index ma[11:2], tag ma[20:12]. Both memories are read
	// every clock; what comes out belongs to seen, if nothing was
	// written meanwhile.
	reg  [31:0] c_data [0:1023];
	reg  [9:0]  c_tag  [0:1023];       // valid, tag
	integer i;
	initial for (i = 0; i < 1024; i = i + 1) c_tag[i] = 10'd0;
	reg  [31:0] q_data;
	reg  [9:0]  q_tag;
	reg  [18:0] seen  = 19'd0;
	reg         fresh = 1'b0;
	reg         c_we;
	reg  [31:0] c_din;

	always @(posedge clk) begin
		q_data <= c_data[ma[11:2]];
		if (c_we) c_data[m_addr[9:0]] <= c_din;
	end
	always @(posedge clk) begin
		q_tag <= c_tag[ma[11:2]];
		if (c_we) c_tag[m_addr[9:0]] <= {1'b1, m_addr[18:10]};
	end

	wire look = fresh && (seen == ma[20:2]);
	wire hit  = look && (q_tag == {1'b1, ma[20:12]});
	wire miss = look && !hit;

	wire rd_go = !mreq_n && !rd_n && !none;
	wire wr_go = !mreq_n && !wr_n && !rom && !none;
	reg  wr_ok = 1'b0;                 // this write has been taken
	reg  fill  = 1'b0;                 // a line is on its way
	wire busy  = (m_req != m_done);

	assign stall = (rd_go & ~hit) | (wr_go & ~wr_ok);

	wire [7:0] byte_q = q_data[8*ma[1:0] +: 8];
	reg [31:0] merged;
	always @* begin
		merged = q_data;
		merged[8*ma[1:0] +: 8] = cdo;
	end

	always @(posedge clk)
		if (!reset_n) begin
			wr_ok <= 1'b0;
			fresh <= 1'b0;
			c_we  <= 1'b0;
			// An access in flight finishes by itself, and a line that
			// comes back to nobody is simply not kept.
			fill  <= 1'b0;
		end else begin
			seen  <= ma[20:2];
			fresh <= ~c_we;
			c_we  <= 1'b0;
			if (!wr_go) wr_ok <= 1'b0;

			if (fill) begin
				if (!busy) begin
					fill  <= 1'b0;
					c_we  <= 1'b1;
					c_din <= m_din;
					fresh <= 1'b0;
				end
			end else if (!busy && !c_we) begin
				if ((rd_go || (wr_go && !wr_ok)) && miss) begin
					m_req  <= ~m_req;
					m_we   <= 1'b0;
					m_addr <= ma[20:2];
					fill   <= 1'b1;
				end else if (wr_go && !wr_ok && hit) begin
					m_req  <= ~m_req;
					m_we   <= 1'b1;
					m_addr <= ma[20:2];
					m_dout <= merged;
					c_we   <= 1'b1;
					c_din  <= merged;
					fresh  <= 1'b0;
					wr_ok  <= 1'b1;
				end
			end
		end

	assign cdi = !mreq_n ? (none ? 8'hff : byte_q) :
	             (!iorq_n && m1_n) ? (a[3:0] == 4'h1 ? cmd :
	                                  a[3:0] == 4'h2 ? dat_in :
	                                  a[3:0] == 4'h4 ? {f_dat, 6'b111111, f_cmd} : 8'hff)
	             : 8'hff;

	// ---- DACs. Samples are unsigned with $80 for silence.
	reg signed [7:0] dac [0:3];
	always @(posedge clk or negedge reset_n)
		if (!reset_n) begin
			dac[0] <= 8'sd0;
			dac[1] <= 8'sd0;
			dac[2] <= 8'sd0;
			dac[3] <= 8'sd0;
		end else if (rd_go && cen && a[15:13] == 3'b011)
			dac[a[9:8]] <= {~byte_q[7], byte_q[6:0]};

	// One multiplier for the four, taken in turn.
	reg  [1:0] ch = 2'd0;
	reg signed [14:0] prod = 15'sd0, first = 15'sd0;
	always @(posedge clk) begin
		ch   <= ch + 2'd1;
		prod <= dac[ch] * $signed({1'b0, vol[ch]});
		case (ch)                      // prod is of the channel before
			2'd1, 2'd3: first <= prod;
			2'd2: left  <= first + prod;
			2'd0: right <= first + prod;
		endcase
	end
endmodule

// flash_rom.v
//
// The ROMs that are not in the bitstream, out of the board's
// configuration flash and into SDRAM, once after power-up. Two images,
// past anything a bitstream takes, made by tools/romimage.py:
//
//   $100000  "GS01", General Sound's 32K; to the SDRAM's second port in
//            words, as the card has its memory there
//   $110000  "ZX01", 192K laid out as rom_addr is in tn20k_spectrum.v;
//            to the first port, in bytes:
//              $00000  128K, 32K         $10000  Pentagon, 64K
//              $08000  48K, 16K          $20000  +2A/+3, 64K
//              $0C000  ESXDOS, 8K
//
// and after each the 16-bit sum of its bytes, low first. An image that
// is not there, or is not whole, leaves its ok low: no card in the
// machine, or no machine.
//
// ESXDOS does not stay at $0C000 but goes where DivMMC looks for it, and
// to two places: the fixed one, $C0000, and bank 3, $E6000, which is
// what appears instead once MAPRAM is set. Real ESXDOS copies itself
// there and switches as part of its start, to patch itself; without the
// second copy it would find the place empty and run garbage the moment
// it switched, whether there is a card or not.
//
// The second waits for rom_go, because the memory's first port is busy
// with the DivMMC pages until then.
//
// The flash is only ever read.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)

module flash_rom #(
	parameter ROM_LEN = 196608    // less only to keep a simulation short
) (
	input             clk,        // 28.5MHz, 14.25 to the flash
	input             go,         // the SDRAM is ready

	output reg        f_cs = 1'b1,
	output reg        f_sck = 1'b0,
	output            f_si,
	input             f_so,

	output reg        m_req = 1'b0,
	output reg [12:0] m_addr = 13'd0,
	output reg [31:0] m_dout = 32'd0,
	output reg        done = 1'b0,
	output reg        ok = 1'b0,

	// A byte every sixteen clocks, which is several SDRAM cycles;
	// rom_ack takes the request down, or has the second copy's address
	// follow.
	input             rom_go,
	output reg        rom_req = 1'b0,
	input             rom_ack,
	output reg [19:0] rom_addr = 20'd0,
	output reg [7:0]  rom_dout = 8'd0,
	output reg        rom_done = 1'b0,
	output reg        rom_ok = 1'b0
);
	// 32 bits of command, then 4 + length + 2 bytes.
	reg  [31:0] out  = {8'h03, 24'h100000};
	reg  [5:0]  cmd  = 6'd32;
	reg  [2:0]  bitn = 3'd0;
	reg  [17:0] n    = 18'd0;          // byte
	reg  [6:0]  sh   = 7'd0;
	reg  [23:0] w    = 24'd0;
	reg  [15:0] sum  = 16'd0;
	reg         good = 1'b1;
	reg  [7:0]  wait_n = 8'd0;

	assign f_si = out[31];
	wire [7:0]  b    = {sh, f_so};
	wire [17:0] at   = n - 18'd4;
	wire [17:0] tail = done ? ROM_LEN[17:0] + 18'd4 : 18'd32772;
	wire        run  = go && !rom_done && (!done || rom_go);

	wire        esx  = (at[17:13] == 5'b00110);   // $0C000
	reg         twice = 1'b0;

	reg  [7:0] magic;
	always @* case (n[1:0])
		2'd0: magic = done ? "Z" : "G";
		2'd1: magic = done ? "X" : "S";
		2'd2: magic = "0";
		default: magic = "1";
	endcase

	always @(posedge clk) begin
		if (rom_ack && rom_req) begin
			if (twice) rom_addr[19:13] <= 7'b1110011;
			else       rom_req <= 1'b0;
			twice <= 1'b0;
		end

		if (!go && !rom_done) begin
			// The clocks went away: from the top. The request line back at
			// 0 may read as one more write of the last word, no harm.
			f_cs   <= 1'b1;
			f_sck  <= 1'b0;
			m_req  <= 1'b0;
			rom_req <= 1'b0;
			twice  <= 1'b0;
			done   <= 1'b0;
			ok     <= 1'b0;
			out    <= {8'h03, 24'h100000};
			cmd    <= 6'd32;
			bitn   <= 3'd0;
			n      <= 18'd0;
			sum    <= 16'd0;
			good   <= 1'b1;
			wait_n <= 8'd0;
		end else if (!run)
			f_sck <= 1'b0;
		else if (wait_n != 8'hff)
			wait_n <= wait_n + 8'd1;
		else if (f_cs)
			f_cs <= 1'b0;
		else begin
			f_sck <= ~f_sck;
			if (f_sck) begin                // falling
				if (cmd != 6'd0) begin
					out <= {out[30:0], 1'b0};
					cmd <= cmd - 6'd1;
				end else begin
					// Taken here, half a period after the edge the flash
					// looks at and just before it changes the bit.
					sh   <= b[6:0];
					bitn <= bitn + 3'd1;
					if (bitn == 3'd7) begin
						n <= n + 18'd1;
						w <= {b, w[23:8]};
						if (n < 18'd4) begin
							if (b != magic) good <= 1'b0;
						end else if (n < tail) begin
							sum <= sum + {8'd0, b};
							if (done) begin
								rom_addr <= esx ? {7'b1100000, at[12:0]} : {2'b00, at};
								twice    <= esx;
								rom_dout <= b;
								rom_req  <= 1'b1;
							end else if (at[1:0] == 2'd3) begin
								m_addr <= at[14:2];
								m_dout <= {b, w};
								m_req  <= ~m_req;
							end
						end else if (n == tail) begin
							if (b != sum[7:0]) good <= 1'b0;
						end else begin
							if (done) begin
								rom_ok   <= good && (b == sum[15:8]);
								rom_done <= 1'b1;
							end else begin
								ok   <= good && (b == sum[15:8]);
								done <= 1'b1;
							end
							f_cs   <= 1'b1;
							f_sck  <= 1'b0;
							// and round again for the second image
							out    <= {8'h03, 24'h110000};
							cmd    <= 6'd32;
							n      <= 18'd0;
							sum    <= 16'd0;
							good   <= 1'b1;
							wait_n <= 8'd0;
						end
					end
				end
			end
		end
	end
endmodule

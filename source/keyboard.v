// ZX Spectrum for Altera DE1
//
// Copyright (c) 2009-2011 Mike Stirling
//
// Modifications copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
//
// Changes:
//   - Every addressed keyboard row is now combined, instead of a
//     priority chain that returned row 0 alone when a program selected
//     all eight rows at once - the usual way software scans the whole
//     keyboard.
//   - Host function keys F1..F12 brought out for CPU speed, machine
//     model, contention mode, NMI and reset.
//   - PC Shift tracked separately, so the number row can send SYMBOL
//     SHIFT combinations when shifted and plain digits when not.
//   - ROW_ANY diagnostic output, one bit per row, for finding a key
//     stuck down.
//   - USB usage codes from usb_keys.v in place of PS/2 scancodes. What is
//     held is kept as a bit for each key, and the matrix made from that.
//
// All rights reserved
//
// Redistribution and use in source and synthezised forms, with or without
// modification, are permitted provided that the following conditions are met:
//
// * Redistributions of source code must retain the above copyright notice,
//   this list of conditions and the following disclaimer.
//
// * Redistributions in synthesized form must reproduce the above copyright
//   notice, this list of conditions and the following disclaimer in the
//   documentation and/or other materials provided with the distribution.
//
// * Neither the name of the author nor the names of other contributors may
//   be used to endorse or promote products derived from this software without
//   specific prior written agreement from the author.
//
// * License is granted for non-commercial use only.  A fee may not be charged
//   for redistributions as source code or in synthesized/hardware form without
//   specific prior written agreement from the author.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
// THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE AUTHOR OR CONTRIBUTORS BE
// LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
// POSSIBILITY OF SUCH DAMAGE.
//

// USB usage codes to the Spectrum matrix
module keyboard (
	input             CLK,
	input             nRESET,

	// One key going down or up, from usb_keys.v
	input             VALID,
	input             UP,
	input      [6:0]  CODE,
	// The board's buttons, when they are keys: btn_keys.v
	input             DOWN, ENTER,

	// CPU address bus (row), and the columns to the ULA
	input      [15:0] A,
	output reg [4:0]  KEYB,

	// Held keys, for the machine around the Spectrum
	output reg        F1, F2, F3, F4, F5, F6, F7, F8, F9, F10, F11,
	// NMI: F12. FPGA Companion as released keeps that key to itself, the
	// one on this board's BL616 is patched: tools/companion_f12.py.
	output reg        NMI,
	// Print Screen: shows the on-screen line without changing anything.
	output reg        PRTSCR,
	output reg        SCROLL,
	// Space, brought out so a reset can be told to forget the loaded
	// slots and let DivMMC come back up.
	output reg        SPACEKEY,
	// Per-row 'something is held in this row', for finding a stuck bit
	output     [7:0]  ROW_ANY
);
	reg  [127:0] h = 128'd0;

	wire shift = h[7'h69] | h[7'h6D];
	wire ctrl  = h[7'h68] | h[7'h6C];

	// 1, 2, 3 and = with Shift are "!", "@", "#" and "+" as on a PC: SYMBOL
	// SHIFT in place of CAPS SHIFT. Which of the two it is gets decided
	// when the key goes down and holds until it is up, so that letting go
	// of Shift first does not turn the one into the other.
	reg  [3:0] sym = 4'd0;

	always @(posedge CLK or negedge nRESET)
		if (nRESET == 1'b0) begin
			h   <= 128'd0;
			sym <= 4'd0;
		end else if (VALID == 1'b1) begin
			h[CODE] <= ~UP;
			case (CODE)
				7'h1E: sym[0] <= shift & ~UP;
				7'h1F: sym[1] <= shift & ~UP;
				7'h20: sym[2] <= shift & ~UP;
				7'h2E: sym[3] <= shift & ~UP;
				default: ;
			endcase
		end

	// Keys that are a combination on the Spectrum. The keypad's arrows
	// work as arrows, whatever Num Lock says.
	wire left  = h[7'h50] | h[7'h5C];   // CAPS 5
	wire down  = h[7'h51] | h[7'h5A] | DOWN;   // CAPS 6
	wire up    = h[7'h52] | h[7'h60];   // CAPS 7
	wire right = h[7'h4F] | h[7'h5E];   // CAPS 8
	wire bksp  = h[7'h2A];              // CAPS 0
	wire graph = h[7'h39];              // Caps Lock: GRAPHICS, CAPS 9
	wire edit  = h[7'h29];              // Esc: EDIT, CAPS 1
	wire ext   = h[7'h2B];              // Tab: EXTEND MODE, both shifts
	wire minus = h[7'h2D];              // SYMBOL J
	wire equal = h[7'h2E] & ~sym[3];    // SYMBOL L
	wire plus  = h[7'h2E] &  sym[3];    // SYMBOL K
	wire semi  = h[7'h33];              // SYMBOL O
	wire quote = h[7'h34];              // SYMBOL P, there is no ' to a key
	wire comma = h[7'h36];              // SYMBOL N
	wire dot   = h[7'h37];              // SYMBOL M
	wire slash = h[7'h38] | h[7'h54];   // SYMBOL V

	wire caps   = (shift & ~|sym) | left | down | up | right | bksp | graph | edit | ext;
	wire symbol = ctrl | (|sym) | ext | minus | equal | semi | quote
	            | comma | dot | slash;

	// Active low, as the matrix reads
	reg [4:0] keys [0:7];
	always @(posedge CLK) begin
		keys[0] <= ~{h[7'h19] | slash, h[7'h06], h[7'h1B], h[7'h1D], caps};      // V C X Z CAPS
		keys[1] <= ~{h[7'h0A], h[7'h09], h[7'h07], h[7'h16], h[7'h04]};          // G F D S A
		keys[2] <= ~{h[7'h17], h[7'h15], h[7'h08], h[7'h1A], h[7'h14]};          // T R E W Q
		keys[3] <= ~{h[7'h22] | left, h[7'h21], h[7'h20], h[7'h1F], h[7'h1E] | edit};      // 5 4 3 2 1
		keys[4] <= ~{h[7'h23] | down, h[7'h24] | up, h[7'h25] | right, h[7'h26] | graph,
		             h[7'h27] | bksp};                                           // 6 7 8 9 0
		keys[5] <= ~{h[7'h1C], h[7'h18], h[7'h0C], h[7'h12] | semi, h[7'h13] | quote};     // Y U I O P
		keys[6] <= ~{h[7'h0B], h[7'h0D] | minus, h[7'h0E] | plus, h[7'h0F] | equal,
		             h[7'h28] | h[7'h58] | ENTER};                                       // H J K L ENTER
		keys[7] <= ~{h[7'h05], h[7'h11] | comma, h[7'h10] | dot, symbol, h[7'h2C]};        // B N M SYMBOL SPACE

		{F8, F7, F6, F5, F4, F3, F2, F1} <= h[7'h41:7'h3A];
		F9       <= h[7'h42];
		F10      <= h[7'h43];
		F11      <= h[7'h44];
		PRTSCR   <= h[7'h46];
		SCROLL   <= h[7'h47];
		NMI      <= h[7'h45];
		SPACEKEY <= h[7'h2C];
	end

	assign ROW_ANY = {~&keys[7], ~&keys[6], ~&keys[5], ~&keys[4],
	                  ~&keys[3], ~&keys[2], ~&keys[1], ~&keys[0]};

	// Output the addressed rows to the ULA.
	//
	// Every row whose address line is low is selected, and all of them
	// are combined - a key held in any selected row pulls its column
	// low. Programs commonly read the whole keyboard at once by putting
	// zero in the address high byte, which selects all eight.
	//
	// This used to be a priority chain of else-ifs, so a read of all
	// rows returned row 0 alone - CAPS SHIFT, Z, X, C, V - and every
	// other key was invisible to that kind of scan. It is why the
	// welcome screen of Test 4.3 would move on for X but not for SPACE,
	// which lives in row 7.
	always @(*) begin
		KEYB = 5'b11111;
		if (A[8]  == 1'b0) KEYB = KEYB & keys[0];
		if (A[9]  == 1'b0) KEYB = KEYB & keys[1];
		if (A[10] == 1'b0) KEYB = KEYB & keys[2];
		if (A[11] == 1'b0) KEYB = KEYB & keys[3];
		if (A[12] == 1'b0) KEYB = KEYB & keys[4];
		if (A[13] == 1'b0) KEYB = KEYB & keys[5];
		if (A[14] == 1'b0) KEYB = KEYB & keys[6];
		if (A[15] == 1'b0) KEYB = KEYB & keys[7];
	end
endmodule

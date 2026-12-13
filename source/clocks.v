// ZX Spectrum for Altera DE1
//
// Copyright (c) 2009-2011 Mike Stirling
//
// Modifications copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
//
// Changes:
//   - CPU clock enable divided from the same counter for 3.5, 7, 14 and
//     28 MHz, selected by SPEED, with every speed keeping the phase that
//     puts the CPU's MREQ on an SDRAM arbiter boundary.
//   - The MREQ term no longer withholds the CPU enable. It was a blanket
//     wait state on every memory and IO access, costing enough T-states
//     to stop Pentagon-timed demos working; the CPU is now held only
//     when its data has genuinely not arrived, through WAIT_n.
//   - CLKEN_SLOT added, one tick per SDRAM cycle boundary, for the
//     CPU/video arbiter.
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

module clocks (
	// 28.5 MHz master clock, 28 or 28.375 effective - see HOLD
	CLK,
	// Master reset
	nRESET,
	// cpu requests bus
	MREQ,
	// CPU speed: 0 = 3.5 MHz, 1 = 7, 2 = 14, 3 = 28
	SPEED,

	// 1.75 MHz clock enable for sound
	CLKEN_PSG,
	// CPU clock enable, 1 in 8 at 3.5 MHz up to every clock at 28
	CLKEN_CPU,
	// 3.5 MHz clock enable (1 in 8) for cpu memory access
	CLKEN_MEM,
	// 1.75 MHz clock enable (1 in 8) for data_io
	CLKEN_DIO,
	// 14 MHz clock enable (out of phase with CPU)
	CLKEN_VID,
	// reference to sync video memory access to
	VID_MEM_SYNC,
	// clock reference for sdram to sync onto
	CLK_REF,
	// one tick per SDRAM cycle boundary, for the CPU/video arbiter
	CLKEN_SLOT,
	// 1 for the 128K family's slightly faster clock, 0 for the 14MHz one
	RATE128,
	// high for the four clocks during which every enable is withheld
	HOLD,
	// one tick per SDRAM cycle boundary including the dropped ones
	CLKEN_SLOT_ALL
);

	input           CLK;
	input           nRESET;
	input           MREQ;
	input   [1:0]   SPEED;

	output reg      CLKEN_PSG;
	output reg      CLKEN_CPU;
	output reg      CLKEN_MEM;
	output reg      CLKEN_DIO;
	output reg      CLKEN_VID;
	output reg      VID_MEM_SYNC;
	output reg      CLK_REF;
	output reg      CLKEN_SLOT;
	input           RATE128;
	output reg      HOLD = 1'b0;
	output reg      CLKEN_SLOT_ALL = 1'b0;

	// Bringing 28.5MHz down to what the machines run at.
	//
	// The PLL cannot make 28 or 28.375 (see pll_tn20k.v), so it makes
	// 28.5 and now and then one slot - four clocks - is dropped: time
	// passes outside and nothing moves inside, every enable below being
	// withheld together. One slot in 57 leaves 28.5 * 56/57 = 28MHz
	// exactly; one in 228 leaves 28.375MHz, which is what the 128K and
	// +3 were given before.
	//
	// The machine cannot see it. All its counters - T-states, raster,
	// interrupt, contention - step on these enables and stop together.
	// Outside it is 140ns of jitter, and HDMI does not see that either,
	// having a framebuffer in between.
	//
	// A whole slot, not a clock, because the SDRAM controller runs in
	// eight-step cycles that keep going regardless. It turns one extra
	// cycle, which tn20k_spectrum.v leaves idle.
	//
	// The low two bits of the counter never stop: they are the
	// controller's phase reference. Holding the upper two for exactly
	// four clocks keeps the whole in step.
	reg     [3:0]   counter;
	reg     [7:0]   slot_cnt = 8'd0;
	reg             stall    = 1'b0;
	wire            drop = (slot_cnt >= (RATE128 ? 8'd226 : 8'd55));

	always @(posedge CLK) begin
		if (counter[1] == 1'b1)
			CLK_REF <= 1'b1;
		else
			CLK_REF <= 1'b0;
	end

	always @(negedge CLK or negedge nRESET) begin
		if (nRESET == 1'b0) begin
			counter <= 4'b0000;
		end else begin
			counter[1:0] <= counter[1:0] + 1'b1;
			if (counter[1:0] == 2'b11) begin
				if (stall == 1'b0 && drop == 1'b1) begin
					stall    <= 1'b1;
					slot_cnt <= 8'd0;
				end else begin
					stall        <= 1'b0;
					counter[3:2] <= counter[3:2] + 1'b1;
					// The slot after a dropped one starts the count.
					if (stall == 1'b0)
						slot_cnt <= slot_cnt + 1'b1;
				end
			end
			HOLD           <= stall;
			CLKEN_SLOT_ALL <= (counter[1:0] == 2'b11);

			if (counter[0] == 1'b1)
				CLKEN_VID <= 1'b1;
			else
				CLKEN_VID <= 1'b0;

			if (counter == 4'b1000)
				CLKEN_PSG <= 1'b1;
			else
				CLKEN_PSG <= 1'b0;

			if (counter == 4'b1011 || counter == 4'b1100 || counter == 4'b1101)
				CLKEN_DIO <= 1'b1;
			else
				CLKEN_DIO <= 1'b0;

			if (counter == 4'b0111 || counter == 4'b1000 || counter == 4'b1001)
				CLKEN_MEM <= 1'b1;
			else
				CLKEN_MEM <= 1'b0;

			if (counter == 4'b1111)
				VID_MEM_SYNC <= 1'b1;
			else
				VID_MEM_SYNC <= 1'b0;

			// One tick per SDRAM cycle boundary. The four cycles in a
			// window run over counters 1-4, 5-8, 9-12 and 13-0, so the
			// arbiter's grant register has to update entering 1, 5, 9
			// and 13 - which means this must be high during 0, 4, 8, 12.
			if (counter[1:0] == 2'b11)
				CLKEN_SLOT <= 1'b1;
			else
				CLKEN_SLOT <= 1'b0;

			// Unconditional. The MREQ term used to withhold this enable
			// whenever the CPU was touching memory or IO, which is a
			// blanket wait state on every access: measured at 7 lost
			// enables in 5006, matching the 71456-against-71680 T-state
			// shortfall that stopped Pentagon-timed demos working.
			// The CPU is now held only when its data genuinely has not
			// arrived, through WAIT_n off the arbiter in tn20k_spectrum.v.
			// Asserted one clock earlier than the obvious 7/15 so that
			// the CPU's MREQ lands exactly on an arbiter boundary. The
			// CPU updates its outputs on the enable, so an enable
			// during counter 8 only makes the request visible during 9
			// - one clock past the boundary at 8, which costs a whole
			// slot and shows up as a wait state on most accesses (82%
			// of full speed when measured). Enabling during 7 and 15
			// puts the request on the boundary at 8 and 0, and the byte
			// then comes back exactly at the next enable.
			// Turbo divides this down from the same counter, so every
			// speed keeps the phase the 3.5 MHz case was tuned to -
			// the enables stay on the even counts that put MREQ on an
			// arbiter boundary.
			//
			//   3.5 MHz  counts 6 and 14          2 of 16
			//   7   MHz  counts 2, 6, 10, 14      4 of 16
			//   14  MHz  every even count         8 of 16
			//   28  MHz  every count             16 of 16
			//
			// Above 3.5 the SDRAM cannot keep up - one slot every four
			// clocks is 7M accesses a second, and video takes its share
			// of those - so the CPU spends the difference in wait
			// states off the arbiter. It runs, just not at the full
			// multiple.
			case (SPEED)
			2'd0:    CLKEN_CPU <= (counter[2:0] == 3'd6);
			2'd1:    CLKEN_CPU <= (counter[1:0] == 2'd2);
			2'd2:    CLKEN_CPU <= (counter[0]   == 1'b0);
			default: CLKEN_CPU <= 1'b1;
			endcase

			// Last, so that it wins over everything above.
			if (stall == 1'b1) begin
				CLKEN_VID    <= 1'b0;
				CLKEN_PSG    <= 1'b0;
				CLKEN_DIO    <= 1'b0;
				CLKEN_MEM    <= 1'b0;
				VID_MEM_SYNC <= 1'b0;
				CLKEN_SLOT   <= 1'b0;
				CLKEN_CPU    <= 1'b0;
			end
		end
	end

endmodule

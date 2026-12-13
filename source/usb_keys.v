// USB keyboard, by way of the board's BL616
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
//
// The BL616 is the USB host, with FPGA Companion on it
// (github.com/MiSTle-Dev/FPGA-Companion). It is the SPI master: mode 1,
// asked for 20MHz and gets nearer 27. A key is a message of three bytes:
// target 1 (HID), command 1 (keyboard), then bit 7 set for a release and
// seven bits of USB usage code, the modifiers at $68-$6F.
//
// Nothing is ever answered, and that is deliberate. A core that answers
// the status request is asked for its menu next, and then F12 opens that
// menu and the keyboard stops reaching the core. A core that does not is
// asked again four times a second for ever, and gets the keys meanwhile.
//
// SCK is too close to half of CLK to be sampled, so it clocks the shift
// register itself. The register and the bit count stand still between
// messages, which is when CLK looks at them. Counting the bits, rather
// than resetting on CSN, means a message with a lost or an extra clock is
// dropped whole; the next one starts from a fresh count.
module usb_keys (
	input            CLK,
	input            CSN, SCK, MOSI,
	output reg       VALID = 1'b0,  // one clock
	output reg       UP    = 1'b0,
	output reg [6:0] CODE  = 7'd0
);
	reg [23:0] sh   = 24'd0;
	reg [5:0]  bits = 6'd0;
	always @(negedge SCK) begin
		sh   <= {sh[22:0], MOSI};
		bits <= bits + 6'd1;
	end

	reg [2:0] cs    = 3'b111;
	reg [5:0] start = 6'd0;
	always @(posedge CLK) begin
		cs    <= {cs[1:0], CSN};
		VALID <= 1'b0;
		if (cs[2:1] == 2'b01) begin
			start <= bits;
			VALID <= (bits - start == 6'd24) & (sh[23:8] == 16'h0101);
			{UP, CODE} <= sh[7:0];
		end
	end
endmodule

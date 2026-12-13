// FPGA Companion on the BL616, as far as a keyboard needs it: the SPI
// master of its mcu_hw.c, with the messages of its sysctrl.c and hid.c.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
`timescale 1ns/1fs

module companion_model (output reg csn = 1, output reg sck = 0, output reg mosi = 0);
	real half = 18.75;        // 26.7MHz is what its 20 come to
	real gap  = 300;          // CSN high between messages, at least
	real skew = 0;            // MOSI later than SCK by this
	task bits(input [7:0] b, input integer n);
		integer i;
		for (i = 0; i < n; i = i + 1) begin
			sck = 1; mosi <= #(skew) b[7 - i % 8]; #(half);
			sck = 0; #(half);
		end
	endtask
	task open;  begin csn = 0; #100; end endtask
	task close; begin #10 csn = 1; #(gap); end endtask
	task key(input [7:0] b); begin open; bits(1, 8); bits(1, 8); bits(b, 8); close; end endtask
	// what it asks four times a second while nothing answers
	task status; begin open; bits(0, 8); bits(0, 8); bits(0, 40); close; end endtask
endmodule

// The configuration flash, as far as flash_rom.v uses it: command 03h,
// with the ROM images at $100000. Data changes 7ns after SCK falls.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
`timescale 1ns/1fs
module flash_model (input cs, sck, si, output reg so = 1);
	reg [7:0] mem [0:262149];
	reg [31:0] c = 0; integer n = 0, a, bad = 0;
	always @(posedge cs) n = 0;
	always @(posedge sck) if (!cs) begin
		if (n < 32) c = {c[30:0], si};
		n = n + 1;
		if (n == 32 && c[31:24] != 8'h03) begin bad = bad + 1; $display("flash: command %h", c); end
	end
	always @(negedge sck) if (!cs && n >= 32) begin
		a = c[23:0] - 24'h100000 + (n - 32) / 8;
		so <= #7 (a >= 0 && a < 262150) ? mem[a][7 - (n % 8)] : 1'b1;
	end
endmodule

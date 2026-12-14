// The configuration flash, as far as the board uses it: command 03h for
// flash_rom.v, with the ROM images at $100000, and BBh for midi_synth.v, two
// bits at a time, with no instruments there. Data changes 7ns after SCK falls.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
`timescale 1ns/1fs
module flash_model (input cs, sck, inout si, so);
	reg [7:0] mem [0:262149];
	reg [31:0] c = 0; integer n = 0, a, bad = 0, dual = 0;
	reg [1:0] q = 3; reg on = 0;
	wire two = (n >= 8 && c[31:24] == 8'hbb);
	assign so = !on ? 1'bz : two ? q[1] : q[0];
	assign si = (on && two) ? q[0] : 1'bz;
	always @(posedge cs) begin n = 0; on <= #7 0; end
	always @(posedge sck) if (!cs) begin
		if (two) begin
			// the address, and mode bits that must not ask to stay in this
			if (n < 20) c[23:0] = {c[21:0], so, si};
			else if (n < 22 && {so, si} !== 2'b11) begin bad = bad + 1; $display("flash: mode bits"); end
		end else if (n < 32) c = (n < 8) ? {c[30:24], si, 24'd0} : {c[31:24], c[22:0], si};
		n = n + 1;
		if (n == 8 && c[31:24] == 8'hbb) dual = dual + 1;
		if (n == 32 && c[31:24] != 8'h03 && !two) begin bad = bad + 1; $display("flash: command %h", c); end
	end
	always @(negedge sck) if (!cs) begin
		if (two) begin
			if (n >= 24) begin
				a = c[23:0] - 24'h100000 + (n - 24) / 4;
				on <= #7 1;
				q  <= #7 (a >= 0 && a < 262150) ? mem[a] >> (6 - 2 * (n % 4)) : 2'b11;
			end
		end else if (n >= 32) begin
			a = c[23:0] - 24'h100000 + (n - 32) / 8;
			on <= #7 1;
			q  <= #7 (a >= 0 && a < 262150) ? mem[a] >> (7 - (n % 8)) : 2'b11;
		end
	end
endmodule

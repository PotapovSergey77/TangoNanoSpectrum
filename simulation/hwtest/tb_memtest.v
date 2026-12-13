`timescale 1ns/1fs
module tb_memtest;
	reg c = 0; always #(500.0/27.0) c = ~c;
	wire tx, sck, cke, cs, cas, ras, wen; wire [3:0] dqm; wire [10:0] a; wire [1:0] ba; wire [31:0] dq;
	memtest #(.N(12)) dut (c, tx, sck, cke, cs, cas, ras, wen, dqm, a, ba, dq);
	reg sckd = 0; always @(sck) sckd <= #(1000.0/57.0 - 4.0) sck;
	reg [31:0] keep = 0; always @(dq) if (^dq !== 1'bx) keep = dq;
	assign (weak0, weak1) dq = keep;
	sdram32_model ram (.dq(dq), .a(a), .dqm(dqm), .ba(ba), .cs_n(cs), .ras_n(ras), .cas_n(cas), .we_n(wen), .cke(cke), .clk(sckd));
	reg [7:0] b; integer i;
	always @(negedge tx) begin #(13000) for (i = 0; i < 8; i = i + 1) begin b[i] = tx; #(8667); end $write("%c", b); end
	initial begin for (i = 0; i < 2097152; i = i + 1) ram.mem[i] = 0; #60000000 $display("model errors %0d", ram.errors); $finish; end
endmodule

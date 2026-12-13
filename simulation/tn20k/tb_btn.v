// The buttons as keys. Time is in ticks of 4.6ms.
`timescale 1ns/1fs
module tb_btn;
	reg clk = 0; always #5 clk = ~clk;
	reg s1 = 0, s2 = 0; wire down, enter, nmi, reset;
	btn_keys dut (.clk(clk), .tick(1'b1), .s1(s1), .s2(s2), .down(down), .enter(enter), .nmi(nmi), .reset(reset));
	integer nd = 0, ne = 0, nn = 0, nr = 0, bad = 0; reg [3:0] d = 0;
	always @(posedge clk) begin
		nd <= nd + (down & ~d[0]); ne <= ne + (enter & ~d[1]); nn <= nn + (nmi & ~d[2]); nr <= nr + (reset & ~d[3]);
		d <= {reset, nmi, enter, down};
	end
	task push(input a, b, input integer t); begin {s1, s2} = {a, b}; repeat (t) @(negedge clk); end endtask
	task chk(input integer wd, we, wn, wr, input [159:0] what);
		begin
			push(0, 0, 60);
			if (nd != wd || ne != we || nn != wn || nr != wr || down | enter | nmi | reset) begin
				bad = bad + 1; $display("%0s: down %0d enter %0d nmi %0d reset %0d", what, nd, ne, nn, nr);
			end
			nd = 0; ne = 0; nn = 0; nr = 0;
		end
	endtask
	initial begin
		push(0, 0, 10);
		push(1, 0, 5);   chk(1, 0, 0, 0, "S1");
		push(1, 0, 600); chk(1, 0, 0, 0, "S1 held");
		push(0, 1, 1);   chk(0, 1, 0, 0, "S2 briefest");
		push(0, 1, 200); chk(0, 1, 0, 0, "S2 tap");
		push(0, 1, 900); chk(0, 0, 1, 0, "S2 held");
		push(1, 0, 3); push(1, 1, 50); push(0, 1, 400); chk(1, 0, 0, 1, "both, S1 up first");
		push(0, 1, 3); push(1, 1, 50); push(1, 0, 50);  chk(0, 0, 0, 1, "both, S2 up first");
		$display("buttons: %0d wrong", bad); $finish;
	end
endmodule

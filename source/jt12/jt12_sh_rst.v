/*  This file is part of JT12.

    JT12 is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version.

    JT12 is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
    GNU General Public License for more details.

    You should have received a copy of the GNU General Public License
    along with JT12.  If not, see <http://www.gnu.org/licenses/>.

	Author: Jose Tejada Gomez. Twitter: @topapate
	Version: 1.0
	Date: 1-31-2017
	*/


// stages must be greater than 2
module jt12_sh_rst #(parameter width=5, stages=32, rstval=1'b0 )
(
	input					rst,	
	input 					clk,
	input					clk_en /* synthesis direct_enable */,
	input		[width-1:0]	din,
   	output		[width-1:0]	drop
);

wire [width-1:0] din_mx = rst ? {width{rstval[0]}} : din;
// Modified for TangoNanoSpectrum, 2026-12-14, Sergey Potapov: the wide and
// long ones go round in distributed RAM instead of flip-flops, which in this
// FPGA cost a whole cell each. What was read is replaced by what comes in,
// and is behind a register, the last of the stages. Reset has to last
// a whole turn, as it had to before.
generate
	if (width >= 3 && stages >= 6) begin: ring
		(* ram_style = "distributed" *)
		reg [width-1:0] mem [0:(stages > 17 ? 31 : 15)];
		reg [width-1:0] last = {width{1'b0}};
		reg [4:0]       at   = 5'd0;
		always @(posedge clk) if (clk_en) begin
			mem[at] <= din_mx;
			last    <= mem[at];
			at      <= (at == stages-2) ? 5'd0 : at + 5'd1;
		end
		assign drop = last;
	end else begin: chain
		reg [stages-1:0] bits[width-1:0];
		genvar i;
		for (i=0; i < width; i=i+1) begin: bit_shifter
			always @(posedge clk) if(clk_en) begin
				bits[i] <= {bits[i][stages-2:0], din_mx[i]};
			end
			assign drop[i] = bits[i][stages-1];
		end
	end
endgenerate

endmodule

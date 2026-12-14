// flash_dual.v
//
// Reads runs of 16-bit words out of the configuration flash, low byte first,
// two bits a clock both ways: command $BB, 28.5MHz. 26 clocks and then 8 a
// word. How long the way there and back takes depends on where the logic
// ended up in the FPGA, so what comes is looked at either a whole clock after
// it was asked for or, late, one and a half: firmware.c tries both. The mode bits never ask for the flash's continuous read: left in
// that, it would not answer whoever wants to write it next.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)

module flash_dual (
	input             clk,
	input             reset_n,
	input             late,
	input             go,         // a pulse, when not busy
	input      [21:0] addr,       // in words
	input      [4:0]  len,        // words, 1 to 16
	output            busy,
	output reg        valid = 1'b0,
	output reg [15:0] data  = 16'd0,

	output reg        f_cs  = 1'b1,
	output            f_sck,
	output     [1:0]  f_o,        // SO, SI
	output reg        f_oe_si = 1'b0,
	output reg        f_oe_so = 1'b0,
	input      [1:0]  f_i
);
	// The clock falls as the data changes and rises half way between. Two
	// flip-flops, one to each edge, and their XOR: it cannot glitch, for
	// only one of them ever changes at a time.
	reg  run = 1'b0, sa = 1'b0, sb = 1'b0;
	always @(posedge clk) sa <= sb;
	always @(negedge clk) sb <= run ? ~sa : sa;
	assign f_sck = sa ^ sb;

	reg  [1:0]  i_on = 2'd0, i_late = 2'd0;
	always @(posedge clk) i_on   <= f_i;
	always @(negedge clk) i_late <= f_i;
	wire [1:0]  i = late ? i_late : i_on;

	reg  [1:0]  st  = 2'd0;       // 0 idle, 1 command and address, 2 data, 3 CS high
	reg  [4:0]  n   = 5'd0;
	reg  [4:0]  left = 5'd0;
	reg  [31:0] sh  = 32'd0;
	reg  [7:0]  cmd = 8'd0;
	reg  [13:0] in  = 14'd0;
	assign busy = (st != 2'd0);
	assign f_o  = (n < 5'd8) ? {1'b1, cmd[7]} : sh[31:30];

	always @(posedge clk or negedge reset_n)
		if (!reset_n) begin
			st <= 2'd0; run <= 1'b0; f_cs <= 1'b1; valid <= 1'b0;
			f_oe_si <= 1'b0; f_oe_so <= 1'b0; n <= 5'd0;
		end else begin
			valid <= 1'b0;
			case (st)
				2'd0: if (go) begin
					st   <= 2'd1;
					f_cs <= 1'b0;
					run  <= 1'b1;
					f_oe_si <= 1'b1;
					f_oe_so <= 1'b0;
					n    <= 5'd0;
					cmd  <= 8'hbb;
					sh   <= {1'b0, addr, 1'b0, 8'hff};
					left <= len;
				end
				2'd1: begin
					n   <= n + 5'd1;
					cmd <= {cmd[6:0], 1'b1};
					if (n >= 5'd8) sh <= {sh[29:0], 2'b11};
					if (n == 5'd7) f_oe_so <= 1'b1;
					// 12 clocks of address, 4 of mode; the flash turns the
					// lines round at the end of them, so be gone by half way
					if (n == 5'd21) begin f_oe_si <= 1'b0; f_oe_so <= 1'b0; end
					if (n == 5'd24) begin st <= 2'd2; n <= 5'd0; end
				end
				2'd2: begin
					n  <= n + 5'd1;
					in <= {in[11:0], i};
					if (n[2:0] == 3'd7) begin
						data  <= {in[5:0], i, in[13:6]};
						valid <= 1'b1;
						left  <= left - 5'd1;
						if (left == 5'd1) begin
							st   <= 2'd3;
							run  <= 1'b0;
							f_cs <= 1'b1;
							n    <= 5'd0;
						end
					end
				end
				2'd3: begin
					n <= n + 5'd1;
					if (n[1:0] == 2'd1) st <= 2'd0;
				end
			endcase
		end
endmodule

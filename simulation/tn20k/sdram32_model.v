// The SDRAM inside the GW2AR-18: 2M x 32, four banks of 2048 rows by 256
// columns. Checks what the controller could get wrong - a row opened
// twice, a command too soon after the last, refresh with a bank open,
// the mode word - and puts read data on the bus only for the time a real
// part holds it, x either side.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
`timescale 1ns/1fs

module sdram32_model (
	inout  [31:0] dq,
	input  [10:0] a,
	input  [3:0]  dqm,
	input  [1:0]  ba,
	input         cs_n, ras_n, cas_n, we_n, cke, clk
);
	localparam real T_AC = 5.4, T_OH = 2.5;
	localparam real T_RCD = 18, T_RP = 18, T_RC = 60, T_WR = 35;

	reg [31:0] mem [0:2097151];
	reg [10:0] row [0:3];
	reg [3:0]  open = 0;
	real       t_act [0:3], t_pre [0:3], t_ref = -1000;
	reg        ready = 0;
	integer    errors = 0, reads = 0, writes = 0, refreshes = 0, i;

	initial for (i = 0; i < 4; i = i + 1) begin t_act[i] = -1000; t_pre[i] = -1000; end

	task bad(input [40*8:1] what);
		begin
			errors = errors + 1;
			if (errors < 20) $display("[%0t] SDRAM: %0s", $realtime, what);
		end
	endtask

	// Latency three: taken at edge n, driven from just after edge n+2
	// until just after edge n+3.
	reg [31:0] p0, p1, out;
	reg        v0 = 0, v1 = 0, drive = 0;
	assign dq = drive ? out : 32'bz;

	wire [20:0] at = {ba, row[ba], a[7:0]};
	reg  [31:0] w;
	always @(posedge clk) if (cke) begin
		v0 <= 0; v1 <= v0; p1 <= p0;
		// The old word stays for T_OH. Then either the next one is on its
		// way, and until T_AC it may be anything, or the chip lets go.
		if (v1) begin
			if (drive) out <= #(T_OH) 32'bx;
			if ({cs_n, ras_n, cas_n, we_n} != 4'b0100) begin
				out <= #(T_AC) p1; drive <= #(T_AC) 1;
			end
		end else drive <= #(T_OH) 0;
		case ({cs_n, ras_n, cas_n, we_n})
		4'b0011: begin
			if (open[ba]) bad("ACTIVE on an open bank");
			if ($realtime - t_pre[ba] < T_RP) bad("tRP");
			if ($realtime - t_act[ba] < T_RC) bad("tRC");
			if ($realtime - t_ref < T_RC) bad("ACTIVE inside refresh");
			if (!ready) bad("ACTIVE before the mode is set");
			open[ba] <= 1; row[ba] <= a; t_act[ba] = $realtime;
		end
		4'b0101, 4'b0100: begin
			if (!open[ba]) bad("column command on a closed bank");
			if ($realtime - t_act[ba] < T_RCD) bad("tRCD");
			if (!a[10]) bad("no auto precharge");
			open[ba] <= 0;
			if (we_n) begin
				reads = reads + 1;
				if (dqm != 0) bad("read with lanes masked");
				p0 <= mem[at]; v0 <= 1;
				t_pre[ba] = $realtime;
			end else begin
				writes = writes + 1;
				// A WRITE to any bank cuts short a read still on its way.
				// The chip lets go of the bus and the word never comes.
				if (v0 || v1) bad("WRITE before a read's data is out");
				v1 <= 0; if (v1) begin drive <= #(T_OH) 0; end
				w = mem[at];
				for (i = 0; i < 4; i = i + 1) if (!dqm[i]) w[8*i +: 8] = dq[8*i +: 8];
				if (^w === 1'bx) bad("x written");
				mem[at] <= w;
				t_pre[ba] = $realtime + T_WR;
			end
		end
		4'b0001: begin
			refreshes = refreshes + 1;
			if (open != 0) bad("refresh with a bank open");
			if ($realtime - t_ref < T_RC) bad("refresh too soon");
			t_ref = $realtime;
		end
		4'b0010: if (a[10]) open <= 0; else open[ba] <= 0;
		4'b0000: begin
			if (a !== 11'b0_1_00_011_0_000 || ba !== 0) bad("mode word");
			if (refreshes < 2) bad("mode before two refreshes");
			if ($realtime < 200000) bad("mode inside the 200us");
			ready <= 1;
		end
		default: ;
		endcase
	end
endmodule

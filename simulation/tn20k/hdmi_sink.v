// An HDMI receiver for the benches: takes the three TMDS words apart the
// way a sink does and complains about everything that is out of place.
// Written from the format, not from hdmi_out.v.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
`timescale 1ns/1fs

module hdmi_sink (
	input            clk,
	input      [9:0] t0, t1, t2,
	output reg       de = 0, hs = 1, vs = 1,
	output reg [23:0] rgb = 0
);
	integer errors = 0, packets = 0, nulls = 0, acrs = 0, avis = 0, auds = 0, samples = 0;
	integer n_l = 0, longest = 0;
	integer pkt_f = 0, pcm_f = 0;      // set by the bench to get dumps
	reg [19:0] n_val = 0, cts_val = 0;

	function [2:0] ctl(input [9:0] q);   // {is, c1, c0}
		case (q)
			10'b1101010100: ctl = 3'b100;
			10'b0010101011: ctl = 3'b101;
			10'b0101010100: ctl = 3'b110;
			10'b1010101011: ctl = 3'b111;
			default:        ctl = 3'b000;
		endcase
	endfunction
	function [4:0] terc(input [9:0] q);  // {is, d}
		case (q)
			10'b1010011100: terc = 5'h10; 10'b1001100011: terc = 5'h11;
			10'b1011100100: terc = 5'h12; 10'b1011100010: terc = 5'h13;
			10'b0101110001: terc = 5'h14; 10'b0100011110: terc = 5'h15;
			10'b0110001110: terc = 5'h16; 10'b0100111100: terc = 5'h17;
			10'b1011001100: terc = 5'h18; 10'b0100111001: terc = 5'h19;
			10'b0110011100: terc = 5'h1a; 10'b1011000110: terc = 5'h1b;
			10'b1010001110: terc = 5'h1c; 10'b1001110001: terc = 5'h1d;
			10'b0101100011: terc = 5'h1e; 10'b1011000011: terc = 5'h1f;
			default:        terc = 5'h00;
		endcase
	endfunction
	function [7:0] dec(input [9:0] q);
		reg [7:0] m;
		begin
			m = q[9] ? ~q[7:0] : q[7:0];
			dec = {m[7:1] ^ m[6:0] ^ {7{~q[8]}}, m[0]};
		end
	endfunction
	localparam G = 10'b0100110011, GV = 10'b1011001100;

	task bad(input [319:0] what);
		begin
			errors = errors + 1;
			if (errors < 20) $display("HDMI ERROR at %0.3f us: %0s", $realtime / 1e3, what);
		end
	endtask

	// x^8 + x^7 + x^6 + 1 over the whole block, check bits included: what
	// is left must be nothing.
	function [7:0] rem(input [63:0] b, input integer len);
		integer i;
		begin
			rem = 0;
			for (i = 0; i < len; i = i + 1)
				rem = {1'b0, rem[7:1]} ^ ((rem[0] ^ b[i]) ? 8'h83 : 8'h00);
		end
	endfunction

	localparam CTL = 0, VG = 1, VID = 2, IG = 3, ISL = 4, IGT = 5;
	integer st = CTL, run = 0, pv = 0, pi = 0, bitn = 0, i;
	reg        started = 0;
	reg [31:0] hd;
	reg [63:0] sb [0:3];
	integer    fr = -1;
	reg [191:0] csl = 0, csr = 0;
	reg [7:0]  sum;

	wire [2:0] c0 = ctl(t0), c1 = ctl(t1), c2 = ctl(t2);
	wire       isc = c0[2] & c1[2] & c2[2];
	wire [4:0] n0 = terc(t0), n1 = terc(t1), n2 = terc(t2);

	task packet;
		begin
			packets = packets + 1;
			if (pkt_f) $fwrite(pkt_f, "%h %h %h %h %h\n", hd, sb[0], sb[1], sb[2], sb[3]);
			if (rem(hd, 32)) bad("header check bits");
			for (i = 0; i < 4; i = i + 1) if (rem(sb[i], 64)) bad("subpacket check bits");
			sum = hd[7:0] + hd[15:8] + hd[23:16];
			for (i = 0; i < 28; i = i + 1) sum = sum + sb[i / 7][8 * (i % 7) +: 8];
			case (hd[7:0])
				8'h00: nulls = nulls + 1;
				8'h01: begin
					acrs = acrs + 1;
					cts_val = {sb[0][11:8], sb[0][23:16], sb[0][31:24]};
					n_val   = {sb[0][35:32], sb[0][47:40], sb[0][55:48]};
					for (i = 1; i < 4; i = i + 1) if (sb[i] != sb[0]) bad("ACR subpackets differ");
				end
				8'h82: begin avis = avis + 1; if (sum) bad("AVI checksum"); end
				8'h84: begin auds = auds + 1; if (sum) bad("audio InfoFrame checksum"); end
				8'h02: for (i = 0; i < 4; i = i + 1) if (hd[8 + i]) begin
					samples = samples + 1;
					if (^sb[i][23:0] ^ ^sb[i][51:48]) bad("left parity");
					if (^sb[i][47:24] ^ ^sb[i][55:52]) bad("right parity");
					if (hd[20 + i]) begin
						if (fr != -1 && fr != 191) bad("block length");
						fr = 0;
					end else if (fr != -1) fr = fr + 1;
					if (fr > 191) bad("block start missing");
					else if (fr != -1) begin csl[fr] = sb[i][50]; csr[fr] = sb[i][54]; end
					if (pcm_f) $fwrite(pcm_f, "%0d %0d\n", $signed(sb[i][23:8]), $signed(sb[i][47:32]));
				end else if (hd[20 + i]) bad("block start on an absent sample");
				default: bad("unknown packet");
			endcase
		end
	endtask

	always @(posedge clk) begin
		de <= 0;
		if (isc) begin
			{vs, hs} <= c0[1:0];
			if (st == VG || st == IG || st == ISL || (st == IGT && bitn != 2)) bad("period cut short");
			run = (st == CTL) ? run + 1 : 1;
			if (run > longest) longest = run;
			pv = (c1[1:0] == 2'b01 && c2[1:0] == 2'b00) ? pv + 1 : 0;
			pi = (c1[1:0] == 2'b01 && c2[1:0] == 2'b01) ? pi + 1 : 0;
			if (run > 64) started = 1;
			st = CTL;
		end else if (started) case (st)
			CTL: begin
				if (run < 12) bad("control period under 12");
				if (pv == 8) begin
					if (t0 != GV || t1 != G || t2 != GV) bad("video guard");
					st = VG;
				end else if (pi == 8) begin
					if (t0 !== t0 || n0[4:2] != 3'b111 || t1 != G || t2 != G) bad("island guard");
					{vs, hs} <= n0[1:0];
					st = IG;
				end else begin bad("no preamble"); st = VID; end
				pv = 0; pi = 0;
			end
			VG: begin
				if (t0 != GV || t1 != G || t2 != GV) bad("video guard");
				st = VID;
			end
			VID: begin de <= 1; rgb <= {dec(t2), dec(t1), dec(t0)}; end
			IG: begin
				if (n0[4:2] != 3'b111 || t1 != G || t2 != G) bad("island guard");
				{vs, hs} <= n0[1:0];
				st = ISL; bitn = 0; n_l = 0;
			end
			ISL: begin
				{vs, hs} <= n0[1:0];
				if (bitn == 0 && t1 == G && t2 == G) begin
					if (n_l == 0) bad("empty island");
					if (n0[4:2] != 3'b111) bad("trailing guard");
					st = IGT; bitn = 1;
				end else begin
					if (!n0[4] || !n1[4] || !n2[4]) bad("not a TERC4 code");
					if (n0[3] != !(n_l == 0 && bitn == 0)) bad("first-clock bit");
					hd[bitn] = n0[2];
					for (i = 0; i < 4; i = i + 1) begin
						sb[i][2 * bitn]     = n1[i];
						sb[i][2 * bitn + 1] = n2[i];
					end
					bitn = bitn + 1;
					if (bitn == 32) begin packet; bitn = 0; n_l = n_l + 1; end
				end
			end
			IGT: begin
				{vs, hs} <= n0[1:0];
				if (bitn == 2 || n0[4:2] != 3'b111 || t1 != G || t2 != G) bad("trailing guard");
				bitn = 2;
			end
		endcase
	end
endmodule

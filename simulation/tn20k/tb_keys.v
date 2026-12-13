// The USB keyboard from the BL616's SPI to the matrix: every code, the
// combinations, and messages that are not keys or arrive damaged.
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
`timescale 1ns/1fs

module tb_keys;
	real per = 1000.0 / 28.5;
	reg clk = 0; always #(per / 2) clk = ~clk;
	reg nreset = 0;
	wire csn, sck, mosi, valid, up; wire [6:0] code;
	companion_model mcu (.csn(csn), .sck(sck), .mosi(mosi));
	usb_keys usb (.CLK(clk), .CSN(csn), .SCK(sck), .MOSI(mosi), .VALID(valid), .UP(up), .CODE(code));
	wire [4:0] keyb; wire [7:0] any; reg [15:0] a = 16'hffff;
	wire f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, nmi, prt, scr, spc;
	keyboard kb (.CLK(clk), .nRESET(nreset), .VALID(valid), .UP(up), .CODE(code), .DOWN(1'b0), .ENTER(1'b0), .A(a), .KEYB(keyb),
		.F1(f1), .F2(f2), .F3(f3), .F4(f4), .F5(f5), .F6(f6), .F7(f7), .F8(f8), .F9(f9), .F10(f10),
		.F11(f11), .NMI(nmi), .PRTSCR(prt), .SCROLL(scr), .SPACEKEY(spc), .ROW_ANY(any));

	integer n = 0, got = 0, bad = 0, i, j, seed = 1;
	always @(posedge clk) if (valid) got = got + 1;

	// Held keys as 40 bits, row 0 (CAPS SHIFT first) at the bottom, read the
	// way the ULA port does; above them the keys that are not the Spectrum's.
	reg [39:0] m;
	wire [13:0] fn = {scr, prt, nmi, f11, f10, f9, f8, f7, f6, f5, f4, f3, f2, f1};
	task chk(input [39:0] want, input [13:0] wf, input [255:0] what);
		begin
			#(per * 6);
			for (j = 0; j < 8; j = j + 1) begin a = ~(16'h0100 << j); #1 m[5 * j +: 5] = ~keyb; end
			a = 16'h00ff; #1;
			n = n + 1;
			if (m !== want || fn !== wf || keyb !== ~(want[4:0] | want[9:5] | want[14:10] | want[19:15]
			    | want[24:20] | want[29:25] | want[34:30] | want[39:35])) begin
				bad = bad + 1;
				$display("%0s: matrix %h, want %h; others %h, want %h", what, m, want, fn, wf);
			end
		end
	endtask
	// Where a character is on the Spectrum
	function [39:0] at(input [7:0] c);
		reg [319:0] order; integer k;
		begin
			order = "^ZXCVASDFGQWERT1234509876POIUY\nLKJH $MNB"; at = 0;
			for (k = 0; k < 40; k = k + 1) if (order[8 * (39 - k) +: 8] == c) at = 40'd1 << k;
		end
	endfunction
	// What each code is to give: one or two characters of the above, or a
	// function key's number.
	reg [15:0] tab [0:127]; reg [13:0] tf [0:127]; reg [15:0] sh [0:127];
	task press(input [6:0] c);   mcu.key({1'b0, c}); endtask
	task release_(input [6:0] c); mcu.key({1'b1, c}); endtask
	function [39:0] two(input [15:0] s); two = (s[15:8] ? at(s[15:8]) : 40'd0) | (s[7:0] ? at(s[7:0]) : 40'd0); endfunction

	reg [8*26-1:0] abc; reg [8*10-1:0] dig;
	initial begin
		abc = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"; dig = "1234567890";
		for (i = 0; i < 128; i = i + 1) begin tab[i] = 0; tf[i] = 0; end
		for (i = 0; i < 26; i = i + 1) tab[4 + i]  = abc[8 * (25 - i) +: 8];
		for (i = 0; i < 10; i = i + 1) tab[30 + i] = dig[8 * (9 - i) +: 8];
		tab['h28] = "\n"; tab['h58] = "\n"; tab['h2C] = " ";
		tab['h29] = "^1"; tab['h2A] = "^0"; tab['h2B] = "^$"; tab['h39] = "^9";
		tab['h2D] = "$J"; tab['h2E] = "$L"; tab['h33] = "$O"; tab['h34] = "$P";
		tab['h36] = "$N"; tab['h37] = "$M"; tab['h38] = "$V"; tab['h54] = "$V";
		tab['h50] = "^5"; tab['h51] = "^6"; tab['h52] = "^7"; tab['h4F] = "^8";
		tab['h5C] = "^5"; tab['h5A] = "^6"; tab['h60] = "^7"; tab['h5E] = "^8";
		tab['h68] = "$";  tab['h6C] = "$";  tab['h69] = "^";  tab['h6D] = "^";
		for (i = 0; i < 11; i = i + 1) tf['h3A + i] = 14'd1 << i;
		tf['h48] = 14'h800; tf['h49] = 14'h800; tf['h46] = 14'h1000; tf['h47] = 14'h2000;

		#100 nreset = 1; #200;
		for (j = 0; j < 4; j = j + 1) begin : speeds
			integer c, s;
			// its clock as it is, slower, and MOSI late or early to SCK
			mcu.half = (j == 1) ? 50 : 18.75; mcu.skew = (j == 2) ? 10 : (j == 3) ? 3 : 0;
			s = j;
			for (c = 0; c < 128; c = c + 1) begin
				#($urandom(seed) % 100);
				if (c % 7 == 0) mcu.status;
				press(c);    chk(two(tab[c]), tf[c], "down");
				release_(c); chk(0, 0, "up");
				// and with Shift down first, let go of last, then first
				if (c != 'h69 && c != 'h6D) begin : shifted
					reg [39:0] w;
					w = two(tab[c]) | at("^");
					if (c == 'h1E || c == 'h1F || c == 'h20) w = two(tab[c]) | at("$");
					if (c == 'h2E) w = at("$") | at("K");
					press('h69); press(c); chk(w, tf[c], "Shift+key");
					release_(c); chk(at("^"), 0, "Shift left");
					press(c); release_('h69);
					chk((c >= 'h1E && c <= 'h20) || c == 'h2E ? w : two(tab[c]), tf[c], "Shift gone first");
					release_(c); chk(0, 0, "all up");
				end
			end
			j = s;
		end
		// many at once, and nothing lost between messages that follow closely
		mcu.half = 18.75; mcu.skew = 0; mcu.gap = 150;
		press('h04); press('h16); press('h07); press('h2C); press('h68);
		chk(at("A") | at("S") | at("D") | at(" ") | at("$"), 0, "five held");
		release_('h04); release_('h16); release_('h07); release_('h2C); release_('h68);
		chk(0, 0, "five let go");
		got = 0;
		// not keys: other targets and commands, and a clock too few or many
		mcu.open; mcu.bits(0, 8); mcu.bits(1, 8); mcu.bits(4, 8); mcu.close;
		mcu.open; mcu.bits(1, 8); mcu.bits(2, 8); mcu.bits(4, 8); mcu.close;
		mcu.open; mcu.bits(1, 8); mcu.bits(3, 8); mcu.bits(0, 8); mcu.bits(1, 8); mcu.bits(1, 8); mcu.bits(4, 8); mcu.close;
		mcu.open; mcu.bits(1, 8); mcu.bits(1, 8); mcu.bits(4, 7); mcu.close;
		mcu.open; mcu.bits(1, 8); mcu.bits(1, 8); mcu.bits(4, 9); mcu.close;
		chk(0, 0, "not keys");
		if (got != 0) begin bad = bad + 1; $display("%0d keys out of nothing", got); end
		press('h04); chk(at("A"), 0, "a key after them"); release_('h04); chk(0, 0, "and up");
		$display("keys: %0d checks, %0d wrong", n, bad);
		$finish;
	end
endmodule

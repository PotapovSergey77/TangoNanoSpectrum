// The whole design against a model of the SDRAM, for Icarus Verilog.
// run.sh builds and runs it from the project root.
//
//   +ROM=<file>    $readmemh image in place of the 48K ROM, with DivMMC
//                  off; needs +ROMS as well; without it ESXDOS starts as on the board
//   +NODIV         DivMMC off with the 48K ROM
//   +MACHINE=0..3  48K, 128K, +3, Pentagon (default)
//   +SPEED=0..3    3.5, 7, 14, 28MHz
//   +GENLOCK
//   +LATE=<ns>     clock skew at the SDRAM, a board has a few
//   +MS=<n>        length of the run
//   +ROMS=<file>   the ROM images in the flash, $readmemh. The design
//                  takes 2K of the machines' here, see ROM_LEN; the bench
//                  puts the rest in memory itself
//   +RESET=<ms>    a reset then, as by S1: up on the machine's own ROM
//   +KEY=<hex>     this USB code goes down in the last 2ms, sent by the BL616
//   +PPM=<file>    the last whole frame, off the TMDS words or, with LCD
//                  defined (LCD=1 run.sh), the panel's pins
//
// Copyright (c) 2026 Sergey Potapov (potapov.sergey.77@gmail.com)
`timescale 1ns/1fs

module tb_tn20k;
	reg clk27 = 0;
	always #(500.0/27.0) clk27 = ~clk27;

	wire [5:0] LED;
	wire tcp, tcn; wire [2:0] tdp, tdn;
	wire lclk, lhs, lvs, lde; wire [4:0] lr, lb; wire [5:0] lg;
	wire sck, cke, cs, cas, ras, wen; wire [3:0] dqm; wire [10:0] a; wire [1:0] ba; wire [31:0] dq;
	wire fcs, fsck, fsi, fso;
	wire bck, ws, din, pa, sdcs, sdsck, sdmosi, sdmiso;

	wire ucs, usck, umosi;
	tn20k_spectrum #(.SIM(1)) dut (
		.CLK_27(clk27), .BTN_S1(1'b0), .BTN_S2(1'b0), .LED(LED),
`ifdef LCD
		.LCD_CLK(lclk), .LCD_HS(lhs), .LCD_VS(lvs), .LCD_DE(lde), .LCD_BL(), .LCD_R(lr), .LCD_G(lg), .LCD_B(lb),
`else
		.tmds_clk_p(tcp), .tmds_clk_n(tcn), .tmds_d_p(tdp), .tmds_d_n(tdn),
`endif
		.O_sdram_clk(sck), .O_sdram_cke(cke), .O_sdram_cs_n(cs), .O_sdram_cas_n(cas),
		.O_sdram_ras_n(ras), .O_sdram_wen_n(wen), .O_sdram_dqm(dqm), .O_sdram_addr(a),
		.O_sdram_ba(ba), .IO_sdram_dq(dq),
		.USB_CSN(ucs), .USB_SCK(usck), .USB_MOSI(umosi), .USB_MISO(), .USB_IRQN(),
		.HP_BCK(bck), .HP_WS(ws), .HP_DIN(din), .PA_EN(pa),
		.SD_CS(sdcs), .SD_SCK(sdsck), .SD_MOSI(sdmosi), .SD_MISO(sdmiso),
		.FLASH_CS(fcs), .FLASH_SCK(fsck), .FLASH_SI(fsi), .FLASH_SO(fso), .FLASH_WP(), .FLASH_HOLD());
	companion_model bl616 (.csn(ucs), .sck(usck), .mosi(umosi));
	flash_model flash (.cs(fcs), .sck(fsck), .si(fsi), .so(fso));

	integer i;
	// The FPGA's clock this much later than its pin: see tb_sdram.v
	real late = 0; reg sckd = 0;
	initial i = $value$plusargs("LATE=%f", late);
	always @(sck) sckd <= #(1000.0 / 57.0 - late) sck;
	reg [31:0] keep = 0;
	always @(dq) if (^dq !== 1'bx) keep = dq;
	assign (weak0, weak1) dq = keep;
	sdram32_model ram (.dq(dq), .a(a), .dqm(dqm), .ba(ba), .cs_n(cs), .ras_n(ras),
		.cas_n(cas), .we_n(wen), .cke(cke), .clk(sckd));
	sd_model card (.clk_sys(clk27), .sd_cs(sdcs), .sd_sck(sdsck), .sd_mosi(sdmosi), .sd_miso(sdmiso));

	// A byte of the second image where flash_rom.v would put it
	reg [7:0] sub [0:16383];
	task put(input integer i, input [7:0] b);
		integer j;
		if (i >= 'hc000 && i < 'he000) begin
			j = 'h1c0000 + i - 'hc000; ram.mem[j / 4][8 * (j % 4) +: 8] = b;
			j = 'h1e6000 + i - 'hc000; ram.mem[j / 4][8 * (j % 4) +: 8] = b;
		end else begin
			j = 'h100000 + i; ram.mem[j / 4][8 * (j % 4) +: 8] = b;
		end
	endtask
	integer gsb, ms = 60, mach = 3, spd = 0, f;
	reg [1023:0] name; reg [15:0] rsum; real rst = 0;
	initial begin
		for (i = 0; i < 2097152; i = i + 1) ram.mem[i] = 32'h0;
		for (i = 0; i < 8; i = i + 1) begin
			dut.cpu.u0.Regs.RegsH[i] = 0; dut.cpu.u0.Regs.RegsL[i] = 0;
		end
		for (i = 0; i < 262150; i = i + 1) flash.mem[i] = 8'hff;
		if ($value$plusargs("ROMS=%s", name)) begin
			$readmemh(name, flash.mem);
			rsum = 0;
			for (i = 0; i < 196608; i = i + 1)
				if (i < 2048) rsum = rsum + flash.mem[65540 + i];
				else begin put(i, flash.mem[65540 + i]); end
			// the sum of what it will take, where it will look for it
			flash.mem[65540 + 2048] = rsum[7:0]; flash.mem[65540 + 2049] = rsum[15:8];
		end
		i = $value$plusargs("MS=%d", ms);
		i = $value$plusargs("MACHINE=%d", mach);
		i = $value$plusargs("SPEED=%d", spd);
		dut.machine = mach; dut.cpu_speed_req = spd;
		dut.reset_cnt = 1000;
		if ($test$plusargs("GENLOCK")) dut.genlock = 1;
		if ($value$plusargs("ROM=%s", name)) begin
			#1 $readmemh(name, sub);
			for (i = 0; i < 16384; i = i + 1) put(32768 + i, sub[i]);
			force dut.divmmc_armed = 0;
		end else if ($test$plusargs("NODIV")) force dut.divmmc_armed = 0;
	end
	always @(posedge dut.clock) if (dut.reset_cnt > 1000) dut.reset_cnt = 1000;
	initial begin
		#2 if ($value$plusargs("RESET=%f", rst)) begin
			#(rst * 1.0e6) force dut.btn_s1 = 1; #20000 release dut.btn_s1;
			#100 dut.btn_s1 = 0;
		end
	end

	// ---- the machine's frame, in real time and in its own T-states
	real t_irq = 0, d_irq = 0; integer tst = 0, d_tst = 0, vt = 0;
	always @(posedge dut.clock) begin
		if (dut.clken.CLKEN_VID) vt = vt + 1;      // four to a T-state
	end
	always @(negedge dut.vid_irq_n) begin
		d_irq = $realtime - t_irq; t_irq = $realtime; d_tst = vt; vt = 0;
	end

`ifdef LCD
	// ---- the panel: what its clock's rising edge finds, frame by frame
	reg [23:0] pic [0:130559], done [0:130559];
	integer px = 0, frames = 0, lcd_bad = 0, k;
	reg vs1 = 1;
	always @(posedge lclk) begin
		vs1 <= lvs;
		if (lde) begin if (px < 130560) pic[px] = {lr, lr[4:2], lg, lg[5:4], lb, lb[4:2]}; px = px + 1; end
		if (vs1 && !lvs) begin
			if (frames > 1 && px != 130560) lcd_bad = lcd_bad + 1;
			for (k = 0; k < 130560; k = k + 1) done[k] = pic[k];
			frames = frames + 1; px = 0;
		end
	end
	localparam PW = 480, PH = 272;
`else
	// ---- HDMI: back into pixels, see hdmi_sink.v
	wire hde, hs, vs; wire [23:0] hrgb;
	hdmi_sink sink (.clk(dut.clk_pix), .t0(dut.hdmi.t0), .t1(dut.hdmi.t1), .t2(dut.hdmi.t2),
		.de(hde), .hs(hs), .vs(vs), .rgb(hrgb));
	reg [23:0] pic [0:414719], done [0:414719];
	integer px = 0, lines = 0, wid = 0, act = 0, frames = 0, bad_w = 0, k;
	reg hs1 = 1, vs1 = 1; real t_vs = 0, d_vs = 0;
	always @(posedge dut.clk_pix) begin
		hs1 <= hs; vs1 <= vs;
		if (hde) begin
			if (px < 414720) pic[px] = hrgb;
			px = px + 1; wid = wid + 1;
		end
		if (hs1 && !hs) begin
			lines = lines + 1;
			if (wid != 0) begin act = act + 1; if (wid != 720) bad_w = bad_w + 1; end
			wid = 0;
		end
		if (vs1 && !vs) begin
			d_vs = $realtime - t_vs; t_vs = $realtime; frames = frames + 1;
			if (frames > 1)
				$display("[%0.3f ms] HDMI frame %0.3f ms, %0d lines, %0d active; machine frame %0.4f ms, %0.2f T",
					$realtime/1e6, d_vs/1e6, lines, act, d_irq/1e6, d_tst/4.0);
			if (px == 414720) for (k = 0; k < 414720; k = k + 1) done[k] = pic[k];
			px = 0; act = 0; lines = 0;
		end
	end

	localparam PW = 720, PH = 576;
`endif

	// A key by the whole way: the BL616's pins, the matrix, the ULA's port
	reg [6:0] key;
	initial #2 if ($value$plusargs("KEY=%h", key)) begin
		#((ms - 2) * 1.0e6) bl616.status; bl616.key(key); #1000;
		$display("key %h down: rows held %b, function keys %b, NMI %b",
			key, dut.kb_row_any, {dut.key_f11, dut.key_f10, dut.key_f9, dut.key_f8, dut.key_f7,
			dut.key_f6, dut.key_f5, dut.key_f4, dut.key_f3, dut.key_f2, dut.key_f1}, dut.key_nmi);
	end

	initial begin
		#1; #(ms * 1.0e6);
		$display("SDRAM: %0d reads %0d writes %0d refreshes, %0d errors",
			ram.reads, ram.writes, ram.refreshes, ram.errors);
		$display("PC=%h  passes=%0d failures=%0d", dut.cpu_a,
			ram.mem[21'h2000][15:0], ram.mem[21'h2000][31:16]);
		gsb = 0;
		for (i = 0; i < 32768; i = i + 1)
			if (ram.mem[21'h180000 + i / 4][8 * (i % 4) +: 8] !== flash.mem[i + 4]) gsb = gsb + 1;
		$display("GS: present %b, %0d ROM bytes wrong, its PC %h; seen from the Spectrum: idle %h, command sent %h, taken %h",
			dut.gs_present, gsb, dut.gs.a, ram.mem[21'h2001][7:0], ram.mem[21'h2001][15:8], ram.mem[21'h2001][23:16]);
		gsb = 0;
		for (i = 0; i < 2048; i = i + 1)
			if (ram.mem[21'h40000 + i / 4][8 * (i % 4) +: 8] !== flash.mem[65540 + i]) gsb = gsb + 1;
		$display("ROMs: whole %b, slots %b, %0d of the loaded bytes wrong, running from a slot %b",
			dut.from_ok, dut.rom_slot_filled, gsb, dut.rom_from_sd);
`ifdef LCD
		$display("LCD: %0d frames, %0d of a wrong size", frames, lcd_bad);
`else
		$display("HDMI: %0d packets, %0d samples, %0d errors, %0d lines of a wrong width", sink.packets, sink.samples, sink.errors, bad_w);
`endif
		if ($value$plusargs("PPM=%s", name)) begin
			f = $fopen(name, "wb");
			$fwrite(f, "P6\n%0d %0d\n255\n", PW, PH);
			for (i = 0; i < PW * PH; i = i + 1)
				$fwrite(f, "%c%c%c", done[i][23:16], done[i][15:8], done[i][7:0]);
			$fclose(f);
		end
		$display("flash: %0d commands wrong, the MIDI synthesizer read it %0d times", flash.bad, flash.dual);
		$finish;
	end
endmodule

// General Sound and its ROM loader as tn20k_spectrum.v wires them, for
// the simulator; tb_gs.cpp is the flash, the memory and the Spectrum.
module gs_top #(parameter PAGES = 16, CLOCK = 32) (
	input         clk, go, reset_n,
	output        f_cs, f_sck, f_si,
	input         f_so,
	input         cs, a3, rd, wr,
	input   [7:0] din,
	output  [7:0] dout,
	output        m_req, m_we,
	output [18:0] m_addr,
	output [31:0] m_wdata,
	input  [31:0] m_rdata,
	input         m_done,
	output        loaded, present,
	output signed [14:0] left, right,
	output        stall, cen, m1_n,
	output [15:0] pc
);
	wire lr, gr, gw;
	wire [12:0] la; wire [18:0] ga; wire [31:0] ld, gd;
	flash_rom l (.clk(clk), .go(go), .f_cs(f_cs), .f_sck(f_sck), .f_si(f_si), .f_so(f_so),
		.m_req(lr), .m_addr(la), .m_dout(ld), .done(loaded), .ok(present),
		.rom_go(1'b0), .rom_ack(1'b0));
	assign m_req = lr ^ gr;
	assign m_we = loaded ? gw : 1'b1;
	assign m_addr = loaded ? ga : {6'd0, la};
	assign m_wdata = loaded ? gd : ld;
	general_sound #(.PAGES(PAGES), .CLOCK(CLOCK)) g (.clk(clk), .reset_n(reset_n & present), .cs(cs), .a3(a3), .rd(rd), .wr(wr),
		.din(din), .dout(dout), .m_req(gr), .m_we(gw), .m_addr(ga), .m_dout(gd),
		.m_din(m_rdata), .m_done(m_done), .left(left), .right(right));
	assign stall = g.stall;
	assign cen = g.cen;
	assign m1_n = g.m1_n;
	assign pc = g.a;
endmodule

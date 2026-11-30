// chip_tile.v - one tile of the chip, as it is placed in the grid (D-033)
//
// Plain language: the tile (tile_v4.v: engine, vector unit, local memory,
// data mover) plus its network interface (tile_ni.v) and its two routers
// (node_routers.v). Its only connections are the clock, reset, its grid
// position and the network links on its four sides, so copies placed edge
// to edge make a chip: everything a tile needs (its work, its program, the
// answers it reads) arrives over the network.
// DRAIN = 1 uses the engine as laid out (results handed down, D-031).
// VUMC = 5: each vector-unit instruction takes 5 ticks, a lane max
// VUMCR = 20, a lane sum 5 passes of VUSPT = 6 (same results).
module chip_tile #(
    parameter N   = 4,
    parameter G   = 16,
    parameter SAW = 10,
    parameter EAW = 20,
    parameter DRAIN = 1,
    parameter VUMC = 5,          // ticks per vector-unit instruction: a lane
                                 // takes 4.0 ns laid out, plus about 1.2 ns of
                                 // wires across the unit (vu_v2.v MC)
    parameter VUMCR = 20,        // ticks for a lane max (MCR)
    parameter VUSPT = 6,         // ticks per pass of a lane sum: 16 adders
                                 // used 5 times, 30 ticks in all (SPT)
    parameter XW  = 5, YW = 5, TW = 7, CAW = 26, D = 4
) (
    input  wire               clk,
    input  wire               rst,
    input  wire [XW-1:0]      my_x,
    input  wire [YW-1:0]      my_y,
    output wire [3:0]         rq_o_v,
    output wire [4*FW-1:0]    rq_o_flit,
    input  wire [3:0]         rq_o_credit,
    input  wire [3:0]         rq_i_v,
    input  wire [4*FW-1:0]    rq_i_flit,
    output wire [3:0]         rq_i_credit,
    output wire [3:0]         an_o_v,
    output wire [3:0]         an_o_vc,
    output wire [4*FW-1:0]    an_o_flit,
    input  wire [7:0]         an_o_credit,
    input  wire [3:0]         an_i_v,
    input  wire [3:0]         an_i_vc,
    input  wire [4*FW-1:0]    an_i_flit,
    output wire [7:0]         an_i_credit
);
    localparam DW = N * 8;
    localparam PW = 1 + XW + YW + TW + CAW + DW;
    localparam FW = XW + YW + PW;

    // tile <-> network interface
    wire mem_req, mem_we, mem_ready, mem_rvalid;
    wire [EAW-1:0] mem_addr;
    wire [DW-1:0] mem_wdata, mem_rdata;
    wire cmd_we, start, busy, done, vi_we, vc_we, vv_we;
    wire [3:0] cmd_idx;
    wire [223:0] cmd_data;
    wire [4:0] n_cmds;
    wire [9:0] vi_a; wire [31:0] vi_d;
    wire [5:0] vc_a; wire [31:0] vc_d;
    wire [7:0] vv_a; wire [N*32-1:0] vv_d;
    wire [31:0] t_busy, t_eng, t_post;
    tile_v4 #(.N(N), .G(G), .SAW(SAW), .EAW(EAW), .DRAIN(DRAIN), .VUMC(VUMC), .VUMCR(VUMCR), .VUSPT(VUSPT)) u_tile (
        .clk(clk), .rst(rst), .cmd_we(cmd_we), .cmd_idx(cmd_idx), .cmd_data(cmd_data),
        .n_cmds(n_cmds), .start(start), .busy(busy), .done(done),
        .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_wdata(mem_wdata),
        .mem_ready(mem_ready), .mem_rvalid(mem_rvalid), .mem_rdata(mem_rdata),
        .vu_imem_we(vi_we), .vu_imem_addr(vi_a), .vu_imem_data(vi_d),
        .vu_cmem_we(vc_we), .vu_cmem_addr(vc_a), .vu_cmem_data(vc_d),
        .vu_vmem_we(vv_we), .vu_vmem_addr(vv_a), .vu_vmem_wdata(vv_d),
        .ticks_busy(t_busy), .ticks_engine(t_eng), .ticks_post(t_post));

    // network interface <-> local router ports
    wire rq_lv, rq_lc, rq_ov, rq_oc, an_lv, an_lvc, an_ov, an_ovc;
    wire [1:0] an_lc, an_oc;
    wire [FW-1:0] rq_lf, rq_of, an_lf, an_of;
    tile_ni #(.N(N), .XW(XW), .YW(YW), .TW(TW), .CAW(CAW), .EAW(EAW), .D(D)) u_ni (
        .clk(clk), .rst(rst), .my_x(my_x), .my_y(my_y),
        .t_req(mem_req), .t_we(mem_we), .t_addr(mem_addr), .t_wdata(mem_wdata),
        .t_ready(mem_ready), .t_rvalid(mem_rvalid), .t_rdata(mem_rdata),
        .cmd_we(cmd_we), .cmd_idx(cmd_idx), .cmd_data(cmd_data), .n_cmds(n_cmds), .start(start),
        .busy(busy), .done(done), .ticks_busy(t_busy), .ticks_engine(t_eng), .ticks_post(t_post),
        .vu_imem_we(vi_we), .vu_imem_addr(vi_a), .vu_imem_data(vi_d),
        .vu_cmem_we(vc_we), .vu_cmem_addr(vc_a), .vu_cmem_data(vc_d),
        .vu_vmem_we(vv_we), .vu_vmem_addr(vv_a), .vu_vmem_wdata(vv_d),
        .rq_o_v(rq_lv), .rq_o_flit(rq_lf), .rq_o_credit(rq_lc),
        .rq_i_v(rq_ov), .rq_i_flit(rq_of), .rq_i_credit(rq_oc),
        .an_o_v(an_lv), .an_o_vc(an_lvc), .an_o_flit(an_lf), .an_o_credit(an_lc),
        .an_i_v(an_ov), .an_i_vc(an_ovc), .an_i_flit(an_of), .an_i_credit(an_oc));

    node_routers #(.XW(XW), .YW(YW), .PW(PW), .D(D)) u_r (
        .clk(clk), .rst(rst), .my_x(my_x), .my_y(my_y),
        .rq_l_in_v(rq_lv), .rq_l_in_flit(rq_lf), .rq_l_in_credit(rq_lc),
        .rq_l_out_v(rq_ov), .rq_l_out_flit(rq_of), .rq_l_out_credit(rq_oc),
        .an_l_in_v(an_lv), .an_l_in_vc(an_lvc), .an_l_in_flit(an_lf), .an_l_in_credit(an_lc),
        .an_l_out_v(an_ov), .an_l_out_vc(an_ovc), .an_l_out_flit(an_of), .an_l_out_credit(an_oc),
        .rq_o_v(rq_o_v), .rq_o_flit(rq_o_flit), .rq_o_credit(rq_o_credit),
        .rq_i_v(rq_i_v), .rq_i_flit(rq_i_flit), .rq_i_credit(rq_i_credit),
        .an_o_v(an_o_v), .an_o_vc(an_o_vc), .an_o_flit(an_o_flit), .an_o_credit(an_o_credit),
        .an_i_v(an_i_v), .an_i_vc(an_i_vc), .an_i_flit(an_i_flit), .an_i_credit(an_i_credit));
endmodule

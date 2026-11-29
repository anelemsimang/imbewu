// chip_mc.v - an HBM memory controller as it is placed in the chip's grid
// (D-033): mc_node.v plus its two routers (node_routers.v), with the same
// four-sided network links as a tile, so it sits edge to edge with them.
// Controllers sit on the top and bottom rows; LANE = 1 sends their answers
// in the Y-first lane, straight into the chip (D-032).
module chip_mc #(
    parameter XW = 5, YW = 5, TW = 7, CAW = 26, DW = 32, D = 4,
    parameter CB = 5, BB = 4, RB = 6, Q = 16,
    parameter LANE = 1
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
    output wire [7:0]         an_i_credit,
    // DRAM side (to the licensed HBM interface; a model in simulation)
    output wire               d_act, d_pre, d_ref, d_rd, d_wr,
    output wire [BB-1:0]      d_rbank, d_cbank,
    output wire [RB-1:0]      d_row,
    output wire [CB-1:0]      d_col,
    output wire [DW-1:0]      d_wdata,
    input  wire               d_rvalid,
    input  wire [DW-1:0]      d_rdata
);
    localparam PW = 1 + XW + YW + TW + CAW + DW;
    localparam FW = XW + YW + PW;
    wire rq_ov, rq_oc, an_lv, an_lc_l;
    wire [1:0] an_lc;
    wire [FW-1:0] rq_of, an_lf;
    wire [31:0] n_col, n_act, n_ref;
    mc_node #(.XW(XW), .YW(YW), .TW(TW), .AW(CAW), .DW(DW), .D(D), .CB(CB), .BB(BB), .RB(RB), .Q(Q)) u_mc (
        .clk(clk), .rst(rst),
        .in_v(rq_ov), .in_flit(rq_of), .in_credit(rq_oc),
        .out_v(an_lv), .out_flit(an_lf), .out_credit(an_lc[LANE]),
        .d_act(d_act), .d_pre(d_pre), .d_ref(d_ref), .d_rd(d_rd), .d_wr(d_wr),
        .d_rbank(d_rbank), .d_cbank(d_cbank), .d_row(d_row), .d_col(d_col), .d_wdata(d_wdata),
        .d_rvalid(d_rvalid), .d_rdata(d_rdata), .n_col(n_col), .n_act(n_act), .n_ref(n_ref));
    wire rq_lc_unused;
    node_routers #(.XW(XW), .YW(YW), .PW(PW), .D(D)) u_r (
        .clk(clk), .rst(rst), .my_x(my_x), .my_y(my_y),
        // a controller sends no requests
        .rq_l_in_v(1'b0), .rq_l_in_flit({FW{1'b0}}), .rq_l_in_credit(rq_lc_unused),
        .rq_l_out_v(rq_ov), .rq_l_out_flit(rq_of), .rq_l_out_credit(rq_oc),
        .an_l_in_v(an_lv), .an_l_in_vc(LANE[0]), .an_l_in_flit(an_lf), .an_l_in_credit(an_lc),
        // and receives no answers
        .an_l_out_v(), .an_l_out_vc(), .an_l_out_flit(), .an_l_out_credit(2'b00),
        .rq_o_v(rq_o_v), .rq_o_flit(rq_o_flit), .rq_o_credit(rq_o_credit),
        .rq_i_v(rq_i_v), .rq_i_flit(rq_i_flit), .rq_i_credit(rq_i_credit),
        .an_o_v(an_o_v), .an_o_vc(an_o_vc), .an_o_flit(an_o_flit), .an_o_credit(an_o_credit),
        .an_i_v(an_i_v), .an_i_vc(an_i_vc), .an_i_flit(an_i_flit), .an_i_credit(an_i_credit));
endmodule

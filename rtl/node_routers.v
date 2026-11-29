// node_routers.v - the two routers of one grid position on the chip (D-033)
//
// Plain language: every place in the chip's grid (a tile, or a memory
// controller on the top or bottom row) has two routers: one for requests
// (one lane, X first; noc_router.v) and one for answers (two lanes, X first
// and Y first; noc_router_vc.v, D-032). Their links to the four neighbours
// come out as ports, one bundle per side, so that grid positions can be
// placed edge to edge and joined by wire straight across (abutment).
// Side s = 0 north (y - 1), 1 east, 2 south, 3 west (router port s + 1).
// Each side's bundle: requests out (valid, flit; credit back in), requests
// in (valid, flit; credit back out), the same for answers with a lane bit
// and a credit per lane (bit 2s + lane).
module node_routers #(
    parameter XW = 5, YW = 5, PW = 64, D = 4
) (
    input  wire               clk,
    input  wire               rst,
    input  wire [XW-1:0]      my_x,
    input  wire [YW-1:0]      my_y,
    // local port, requests
    input  wire               rq_l_in_v,
    input  wire [FW-1:0]      rq_l_in_flit,
    output wire               rq_l_in_credit,
    output wire               rq_l_out_v,
    output wire [FW-1:0]      rq_l_out_flit,
    input  wire               rq_l_out_credit,
    // local port, answers
    input  wire               an_l_in_v,
    input  wire               an_l_in_vc,
    input  wire [FW-1:0]      an_l_in_flit,
    output wire [1:0]         an_l_in_credit,
    output wire               an_l_out_v,
    output wire               an_l_out_vc,
    output wire [FW-1:0]      an_l_out_flit,
    input  wire [1:0]         an_l_out_credit,
    // the four sides, requests
    output wire [3:0]         rq_o_v,
    output wire [4*FW-1:0]    rq_o_flit,
    input  wire [3:0]         rq_o_credit,
    input  wire [3:0]         rq_i_v,
    input  wire [4*FW-1:0]    rq_i_flit,
    output wire [3:0]         rq_i_credit,
    // the four sides, answers
    output wire [3:0]         an_o_v,
    output wire [3:0]         an_o_vc,
    output wire [4*FW-1:0]    an_o_flit,
    input  wire [7:0]         an_o_credit,
    input  wire [3:0]         an_i_v,
    input  wire [3:0]         an_i_vc,
    input  wire [4*FW-1:0]    an_i_flit,
    output wire [7:0]         an_i_credit
);
    localparam FW = XW + YW + PW;
    wire [4:0] q_ov, q_ic;
    wire [5*FW-1:0] q_of;
    noc_router #(.XW(XW), .YW(YW), .PW(PW), .D(D)) u_rq (
        .clk(clk), .rst(rst), .my_x(my_x), .my_y(my_y),
        .in_v({rq_i_v, rq_l_in_v}), .in_flit({rq_i_flit, rq_l_in_flit}), .in_credit(q_ic),
        .out_v(q_ov), .out_flit(q_of), .out_credit({rq_o_credit, rq_l_out_credit}));
    assign rq_l_in_credit = q_ic[0];
    assign rq_i_credit    = q_ic[4:1];
    assign rq_l_out_v     = q_ov[0];
    assign rq_o_v         = q_ov[4:1];
    assign rq_l_out_flit  = q_of[FW-1:0];
    assign rq_o_flit      = q_of[5*FW-1:FW];

    wire [4:0] a_ov, a_ovc;
    wire [9:0] a_ic;
    wire [5*FW-1:0] a_of;
    noc_router_vc #(.XW(XW), .YW(YW), .PW(PW), .D(D)) u_an (
        .clk(clk), .rst(rst), .my_x(my_x), .my_y(my_y),
        .in_v({an_i_v, an_l_in_v}), .in_vc({an_i_vc, an_l_in_vc}), .in_flit({an_i_flit, an_l_in_flit}),
        .in_credit(a_ic), .out_v(a_ov), .out_vc(a_ovc), .out_flit(a_of),
        .out_credit({an_o_credit, an_l_out_credit}));
    assign an_l_in_credit = a_ic[1:0];
    assign an_i_credit    = a_ic[9:2];
    assign an_l_out_v     = a_ov[0];
    assign an_l_out_vc    = a_ovc[0];
    assign an_o_v         = a_ov[4:1];
    assign an_o_vc        = a_ovc[4:1];
    assign an_l_out_flit  = a_of[FW-1:0];
    assign an_o_flit      = a_of[5*FW-1:FW];
endmodule

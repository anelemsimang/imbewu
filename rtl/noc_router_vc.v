// noc_router_vc.v - network router with two lanes: XY and YX (D-032)
//
// Plain language: the same router as noc_router.v, but every link carries
// two separate lanes, each with its own queues and its own credits.
//   lane 0: east/west first, then north/south ("XY", as noc_router.v)
//   lane 1: north/south first, then east/west ("YX")
// The sender picks a flit's lane when it enters the network, and the flit
// never changes lane. Memory controllers on the top and bottom edges send
// their answers in lane 1, so the answers go straight into the chip instead
// of crowding the edge rows (the whole-chip model, docs/RESULTS.md
// 2026-11-28: 0.73 TB/s with XY only, 2.5 TB/s like this).
//
// Why it cannot deadlock: in lane 0 a flit only turns from X to Y, in lane 1
// only from Y to X, so neither lane alone has a circle of flits waiting on
// each other; and a flit in one lane never waits for a place in the other
// lane (separate queues, separate credits, and an output only offers a turn
// to a flit whose lane has credit). Waits never cross lanes, so there is no
// circle across them either.
//
// Ports as noc_router.v: 0 local, 1 north (y - 1), 2 east, 3 south, 4 west.
// Queue q = 2 * port + lane. Credits: in_credit[2p + l] frees one place in
// lane l of input p; out_credit[2p + l] is the next router freeing one.
module noc_router_vc #(
    parameter XW = 5,
    parameter YW = 5,
    parameter PW = 64,
    parameter D  = 4              // places in each lane's queue (>= 2)
) (
    input  wire                   clk,
    input  wire                   rst,
    input  wire [XW-1:0]          my_x,
    input  wire [YW-1:0]          my_y,
    input  wire [4:0]             in_v,
    input  wire [4:0]             in_vc,       // lane of each arriving flit
    input  wire [5*FW-1:0]        in_flit,
    output reg  [9:0]             in_credit,
    output reg  [4:0]             out_v,
    output reg  [4:0]             out_vc,
    output reg  [5*FW-1:0]        out_flit,
    input  wire [9:0]             out_credit
`ifdef FORMAL
    , output wire [10*CW-1:0]     f_cred,      // per output and lane
    output wire [10*QW-1:0]       f_cnt,       // per queue
    output wire [49:0]            f_want,      // f_want[q*5+o]: queue q's head wants output o
    output wire [49:0]            f_elig,      // ... and that lane has credit at o
    output wire [49:0]            f_gnt,
    output wire [4:0]             f_send,
    output wire [19:0]            f_last       // last[o] at bits 4o+3:4o
`endif
);
    localparam FW = XW + YW + PW;
    localparam QW = $clog2(D + 1);
    localparam CW = $clog2(D + 1);
    localparam AW = (D > 1) ? $clog2(D) : 1;

    // ---- queues: 5 inputs x 2 lanes ----------------------------------------
    reg [FW-1:0] q    [0:10*D-1];
    reg [AW-1:0] q_rd [0:9];
    reg [AW-1:0] q_wr [0:9];
    reg [QW-1:0] q_n  [0:9];
    wire [9:0]   pop;
    wire [FW-1:0] head [0:9];
    wire [4:0]    want [0:9];
    genvar i, o;
    generate
        for (i = 0; i < 10; i = i + 1) begin : inq
            assign head[i] = q[i*D + q_rd[i]];
            wire [XW-1:0] dx = head[i][FW-1 -: XW];
            wire [YW-1:0] dy = head[i][FW-XW-1 -: YW];
            wire here = (dx == my_x) && (dy == my_y);
            wire go_e, go_w, go_s, go_n;
            if (i % 2 == 0) begin : xy        // lane 0: X first
                assign go_e = dx > my_x;
                assign go_w = dx < my_x;
                assign go_s = (dx == my_x) && (dy > my_y);
                assign go_n = (dx == my_x) && (dy < my_y);
            end else begin : yx               // lane 1: Y first
                assign go_s = dy > my_y;
                assign go_n = dy < my_y;
                assign go_e = (dy == my_y) && (dx > my_x);
                assign go_w = (dy == my_y) && (dx < my_x);
            end
            assign want[i] = (q_n[i] == 0) ? 5'd0 : {go_w, go_s, go_e, go_n, here};
        end
    endgenerate

    // ---- outputs: per-lane credits, round robin over the 10 queues ----------
    reg  [CW-1:0] cred [0:9];                  // cred[2o + l]
    reg  [3:0]    last [0:4];
    wire [9:0]    gnt  [0:4];                  // gnt[o][q]
    wire [9:0]    elig [0:4];
    wire [3:0]    sel  [0:4];
    wire [4:0]    send;
    generate
        for (o = 0; o < 5; o = o + 1) begin : outp
            for (i = 0; i < 10; i = i + 1) begin : el
                assign elig[o][i] = want[i][o] && (cred[2*o + i%2] != 0);
            end
            reg [3:0] pick;
            reg       any;
            reg [4:0] c;                       // (last + k) mod 10, kept narrow
            integer k;
            always @(*) begin
                pick = 4'd0; any = 1'b0;
                for (k = 10; k >= 1; k = k - 1) begin
                    c = last[o] + k;
                    if (c >= 10) c = c - 10;
                    if (elig[o][c[3:0]]) begin pick = c[3:0]; any = 1'b1; end
                end
            end
            assign send[o] = any;
            assign sel[o]  = pick;
            assign gnt[o]  = send[o] ? (10'd1 << pick) : 10'd0;
        end
        for (i = 0; i < 10; i = i + 1) begin : popi
            assign pop[i] = gnt[0][i] | gnt[1][i] | gnt[2][i] | gnt[3][i] | gnt[4][i];
        end
    endgenerate

    integer p, l;
    always @(posedge clk) begin
        for (p = 0; p < 5; p = p + 1) begin
            out_flit[p*FW +: FW] <= head[sel[p]];
            if (rst) begin
                last[p] <= 4'd9;
                out_v[p] <= 1'b0; out_vc[p] <= 1'b0;
            end else begin
                out_v[p]  <= send[p];
                out_vc[p] <= sel[p][0];
                if (send[p]) last[p] <= sel[p];
            end
        end
        for (p = 0; p < 10; p = p + 1) begin
            // queue p = input p/2, lane p%2
            if (in_v[p/2] && in_vc[p/2] == p % 2)
                q[p*D + q_wr[p]] <= in_flit[(p/2)*FW +: FW];
            if (rst) begin
                q_rd[p] <= 0; q_wr[p] <= 0; q_n[p] <= 0;
                cred[p] <= D; in_credit[p] <= 1'b0;
            end else begin
                if (in_v[p/2] && in_vc[p/2] == p % 2)
                    q_wr[p] <= (q_wr[p] == D - 1) ? 0 : q_wr[p] + 1'b1;
                if (pop[p]) q_rd[p] <= (q_rd[p] == D - 1) ? 0 : q_rd[p] + 1'b1;
                q_n[p] <= q_n[p] + (in_v[p/2] && in_vc[p/2] == p % 2) - pop[p];
                in_credit[p] <= pop[p];
                // output p/2, lane p%2
                cred[p] <= cred[p] - (send[p/2] && sel[p/2][0] == p % 2) + out_credit[p];
            end
        end
    end

`ifdef FORMAL
    generate
        for (i = 0; i < 10; i = i + 1) begin : fq
            assign f_cred[i*CW +: CW] = cred[i];
            assign f_cnt[i*QW +: QW]  = q_n[i];
            for (o = 0; o < 5; o = o + 1) begin : fo
                assign f_want[i*5 + o] = want[i][o];
                assign f_elig[i*5 + o] = elig[o][i];
                assign f_gnt[i*5 + o]  = gnt[o][i];
            end
        end
        assign f_send = send;
        for (o = 0; o < 5; o = o + 1) begin : fl
            assign f_last[4*o +: 4] = last[o];
        end
    endgenerate
`endif
endmodule

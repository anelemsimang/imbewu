// fv_noc_router_vc.v - formal checks of the two-lane router (rtl/noc_router_vc.v,
// D-032) for any traffic in both lanes, any router position and any
// downstream behaviour. The checks of fv_noc_router.v, lane by lane:
//   N1  no lane's queue overflows: its flits + credits on the way back + the
//       upstream neighbour's credits for that lane = D;
//   N2  no credit is lost or made up: for each output and lane, the router's
//       credits + that lane's flit on the link + flits in the next router's
//       queue for that lane = D;
//   N3  every flit leaves by the port its lane's routing calls for (lane 0:
//       east/west first; lane 1: north/south first; local when it arrived)
//       and in the lane it came in;
//   N4  flits are not created or lost inside the router;
//   N6  no flit is stuck: the front flit of a queue asks for exactly one output;
//   N5  fairness: while a queue's head wants output o and its lane has a
//       credit there, o sends at most 9 other flits before it (round robin
//       over the 10 queues). A lane without credit never holds up the other
//       lane: an output only offers turns to flits whose lane can move.
// Assumptions: neighbours send only with credit for that lane; flits arrive
// only from directions their lane's routing allows; the next routers free
// places in their queues whenever they like.
// FO picks which fairness counters are kept, so the proof can be split into
// small parts that run side by side: -1 all outputs, 0..4 that output only,
// 5 none (N1-N4 only).
module fv_noc_router_vc #(parameter D = 2, parameter FO = -1) (
    input wire        clk,
    input wire [4:0]  in_v,
    input wire [4:0]  in_vc,
    input wire [5*FW-1:0] in_flit,
    input wire [9:0]  ds_pop,          // next router takes a flit from lane l of its queue
    input wire [1:0]  my_x, my_y
);
    localparam XW = 2, YW = 2, PW = 3, FW = XW + YW + PW;
    localparam CW = $clog2(D + 1), QW = $clog2(D + 1);
    reg init = 1'b1;
    always @(posedge clk) init <= 1'b0;
    wire rst = init;

    (* anyconst *) reg [1:0] kx, ky;
    always @(*) assume(my_x == kx && my_y == ky);

    wire [9:0] in_credit, out_credit;
    wire [4:0] out_v, out_vc;
    wire [5*FW-1:0] out_flit;
    wire [10*CW-1:0] f_cred;
    wire [10*QW-1:0] f_cnt;
    wire [49:0] f_want, f_elig, f_gnt;
    wire [4:0]  f_send;
    wire [19:0] f_last;
    noc_router_vc #(.XW(XW), .YW(YW), .PW(PW), .D(D)) dut (.clk(clk), .rst(rst),
        .my_x(my_x), .my_y(my_y), .in_v(in_v), .in_vc(in_vc), .in_flit(in_flit),
        .in_credit(in_credit), .out_v(out_v), .out_vc(out_vc), .out_flit(out_flit),
        .out_credit(out_credit), .f_cred(f_cred), .f_cnt(f_cnt), .f_want(f_want),
        .f_elig(f_elig), .f_gnt(f_gnt), .f_send(f_send), .f_last(f_last));

    // per queue q = 2 * port + lane: upstream credits and downstream queue fill
    reg [CW:0] up [0:9];
    reg [CW:0] dn [0:9];
    integer i;
    initial for (i = 0; i < 10; i = i + 1) begin up[i] = D; dn[i] = 0; end
    assign out_credit = ds_pop;
    wire [9:0] arr, dep;                       // a flit arrives in / leaves on queue q's lane
    genvar g;
    generate for (g = 0; g < 10; g = g + 1) begin : ad
        assign arr[g] = in_v[g/2] && in_vc[g/2] == g % 2;
        assign dep[g] = out_v[g/2] && out_vc[g/2] == g % 2;
    end endgenerate
    always @(posedge clk)
        for (i = 0; i < 10; i = i + 1) begin
            up[i] <= rst ? D : up[i] - arr[i] + in_credit[i];
            dn[i] <= rst ? 0 : dn[i] + dep[i] - ds_pop[i];
        end
    always @(*) for (i = 0; i < 10; i = i + 1) begin
        if (!rst && arr[i]) assume(up[i] > 0);
        if (!rst && ds_pop[i]) assume(dn[i] > 0);
        if (rst) assume(arr[i] == 0 && ds_pop[i] == 0);
    end

    // the output a flit must take in its lane
    function [2:0] route;
        input [FW-1:0] f;
        input          lane;
        reg [1:0] dx, dy;
        begin
            dx = f[FW-1 -: XW]; dy = f[FW-XW-1 -: YW];
            if (!lane) begin
                if (dx > kx) route = 3'd2; else if (dx < kx) route = 3'd4;
                else if (dy > ky) route = 3'd3; else if (dy < ky) route = 3'd1;
                else route = 3'd0;
            end else begin
                if (dy > ky) route = 3'd3; else if (dy < ky) route = 3'd1;
                else if (dx > kx) route = 3'd2; else if (dx < kx) route = 3'd4;
                else route = 3'd0;
            end
        end
    endfunction
    // what each lane's routing upstream guarantees about arriving flits
    reg [1:0] adx, ady;
    always @(*) for (i = 1; i < 5; i = i + 1)
        if (in_v[i]) begin
            adx = in_flit[i*FW + FW - 1 -: XW];
            ady = in_flit[i*FW + FW - XW - 1 -: YW];
            if (!in_vc[i]) begin                       // lane 0: X first
                if (i == 1 || i == 3) assume(adx == kx);
                if (i == 1) assume(ady >= ky);
                if (i == 3) assume(ady <= ky);
                if (i == 2) assume(adx <= kx);
                if (i == 4) assume(adx >= kx);
            end else begin                             // lane 1: Y first
                if (i == 2 || i == 4) assume(ady == ky);
                if (i == 2) assume(adx <= kx);
                if (i == 4) assume(adx >= kx);
                if (i == 1) assume(ady >= ky);
                if (i == 3) assume(ady <= ky);
            end
        end

    integer o;
    always @(*) if (!init) begin
        for (o = 0; o < 10; o = o + 1) begin
            assert(f_cnt[o*QW +: QW] + in_credit[o] + up[o] == D);       // N1
            assert(f_cnt[o*QW +: QW] <= D);
            assert(f_cred[o*CW +: CW] + dep[o] + dn[o] == D);            // N2
        end
        for (o = 0; o < 5; o = o + 1)
            if (out_v[o]) assert(route(out_flit[o*FW +: FW], out_vc[o]) == o);   // N3
    end
    // N6: no flit is stuck: the flit at the front of a queue always asks for
    // exactly one output (and an empty queue asks for none). With N3 and N5
    // this means every flit leaves, by the right port, once its lane has room.
    reg [4:0] w;
    always @(*) if (!init) for (a = 0; a < 10; a = a + 1) begin
        w = f_want[a*5 +: 5];
        if (f_cnt[a*QW +: QW] != 0) assert(w != 0 && (w & (w - 1)) == 0);
        else assert(w == 0);
    end
    // N3 (lane kept): a flit leaving in lane l came from a lane-l queue
    reg [3:0] sel_q [0:4];
    integer a, b;
    always @(*) for (b = 0; b < 5; b = b + 1) begin
        sel_q[b] = 0;
        for (a = 0; a < 10; a = a + 1) if (f_gnt[a*5+b]) sel_q[b] = a;
    end
    reg [4:0] sent_lane;
    always @(posedge clk)
        for (b = 0; b < 5; b = b + 1) sent_lane[b] <= sel_q[b][0];
    always @(*) if (!init) for (b = 0; b < 5; b = b + 1)
        if (out_v[b]) assert(out_vc[b] == sent_lane[b]);
    // N4, queue by queue (a sum over all 10 queues and 5 links at once was
    // too hard for the solver): gq[q] counts flits that arrived in queue q
    // minus flits from q that the next router has taken off the link; it must
    // equal the flits still in q plus the one from q on a link, if any.
    // Adding this up over the queues gives: flits in = flits out + on the
    // links + held, so no flit is created or lost.
    reg [3:0] lq [0:4];                        // which queue each link's flit came from
    always @(posedge clk) for (b = 0; b < 5; b = b + 1) lq[b] <= sel_q[b];
    reg [QW+1:0] gq [0:9];
    reg [2:0] onl [0:9];
    always @(*) for (a = 0; a < 10; a = a + 1) begin
        onl[a] = 0;
        for (b = 0; b < 5; b = b + 1) onl[a] = onl[a] + (out_v[b] && lq[b] == a);
    end
    always @(posedge clk) for (a = 0; a < 10; a = a + 1)
        gq[a] <= rst ? 0 : gq[a] + arr[a] - onl[a];
    always @(*) if (!init) for (a = 0; a < 10; a = a + 1) begin
        assert(onl[a] <= 1);
        assert(gq[a] == f_cnt[a*QW +: QW] + onl[a]);                    // N4
    end
    // N4 one step at a time (keeps the induction small): a queue is granted to
    // at most one output per tick (no flit copied), an output sends exactly
    // when it granted a queue, and every send is on the link the next tick
    reg [4:0] sent;
    always @(posedge clk) sent <= rst ? 5'd0 : f_send;
    integer c1, c2;
    always @(*) if (!init) begin
        for (a = 0; a < 10; a = a + 1)
            for (c1 = 0; c1 < 5; c1 = c1 + 1)
                for (c2 = c1 + 1; c2 < 5; c2 = c2 + 1)
                    assert(!(f_gnt[a*5+c1] && f_gnt[a*5+c2]));
        for (c1 = 0; c1 < 5; c1 = c1 + 1) begin
            assert(f_send[c1] == |{f_gnt[c1], f_gnt[5+c1], f_gnt[10+c1], f_gnt[15+c1],
                f_gnt[20+c1], f_gnt[25+c1], f_gnt[30+c1], f_gnt[35+c1], f_gnt[40+c1], f_gnt[45+c1]});
            assert(out_v[c1] == sent[c1]);
        end
    end
    // N5: ovt[q][o] counts flits o sent while queue q's head could move to o
    reg [3:0] ovt [0:49];
    initial for (a = 0; a < 50; a = a + 1) ovt[a] = 0;
    always @(posedge clk)
        for (a = 0; a < 10; a = a + 1)
            for (b = 0; b < 5; b = b + 1)
                if (rst || !f_elig[a*5+b] || f_gnt[a*5+b] || (FO >= 0 && b != FO)) ovt[a*5+b] <= 0;
                else if (f_send[b]) ovt[a*5+b] <= ovt[a*5+b] + 1;
    // turns before queue q at output o: (q - last[o] - 1) mod 10, kept narrow
    reg [4:0] dist [0:49];
    always @(*) for (a = 0; a < 50; a = a + 1) begin
        dist[a] = a / 5 + 9 - f_last[4*(a%5) +: 4];
        if (dist[a] >= 10) dist[a] = dist[a] - 10;
    end
    always @(*) if (!init)
        for (a = 0; a < 50; a = a + 1) if (FO < 0 || a % 5 == FO) begin
            assert(ovt[a] <= 9);                                       // N5
            if (f_elig[a]) assert(ovt[a] + dist[a] <= 9);
            assert(f_last[4*(a%5) +: 4] <= 9);
        end
    // both lanes busy on one output in a row, and two outputs at once
    always @(*) cover(!init && out_v[2] && out_v[3] && out_vc[2] != out_vc[3]);
endmodule

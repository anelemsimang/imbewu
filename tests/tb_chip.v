// tb_chip.v - a small chip: tiles and memory controllers placed in a grid,
// joined only by their edge links (D-033). The grid is X x Y: the top and
// bottom rows are HBM controllers (chip_mc.v, answers in the Y-first lane),
// the rows between are tiles (chip_tile.v). The top-left place is the host:
// it loads every tile over the network (program, commands, base address,
// channel table), starts them all at once, and polls their status. Every
// tile runs the same three-layer job (tools/gen_tile_v4_vectors.py) in its
// own window of main memory; afterwards every intermediate and final word
// of every tile is checked in the HBM models.
// Settings: -DGRID_N=4 -DMX=4 -DMY=4   plusargs: +PRE=<prefix>
`timescale 1ns/1ps
`ifndef GRID_N
`define GRID_N 4
`endif
`ifndef MX
`define MX 4
`endif
`ifndef MY
`define MY 4
`endif
module tb_chip;
    localparam N = `GRID_N, X = `MX, Y = `MY, NN = X * Y;
    localparam XW = 5, YW = 5, TW = 7, CAW = 26, D = 4, EAW = 20;
    localparam DW = N * 8, PW = 1 + XW + YW + TW + CAW + DW, FW = XW + YW + PW;
    localparam CB = 5, BB = 4, RB = 10, MAW = RB + BB + CB;
    localparam LCH = 2, NCH = 1 << LCH;      // channels used
    localparam WIN = 32'h40000;              // each tile's window of main memory
    localparam NT = X * (Y - 2);             // tiles
    localparam CP = (224 + DW - 1) / DW, VP = N * 32 / DW;

    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    // ---- per place: the side bundles ----------------------------------------
    wire [3:0]      rqov [0:NN-1], rqoc [0:NN-1], rqiv [0:NN-1], rqic [0:NN-1];
    wire [4*FW-1:0] rqof [0:NN-1], rqif [0:NN-1];
    wire [3:0]      anov [0:NN-1], anovc [0:NN-1], aniv [0:NN-1], anivc [0:NN-1];
    wire [7:0]      anoc [0:NN-1], anic [0:NN-1];
    wire [4*FW-1:0] anof [0:NN-1], anif [0:NN-1];

    // channel c is the controller at chan_x[c], chan_y[c]
    function integer chan_node; input integer c;
        chan_node = (c < 2) ? (1 + c) : ((Y - 1) * X + 1 + (c - 2));
    endfunction
    function integer kind; input integer n;        // 0 tile, 1 controller, 2 host
        kind = (n == 0) ? 2 : (n < X || n >= (Y - 1) * X) ? 1 : 0;
    endfunction

    // host's local ports
    reg            h_rq_v = 0;
    reg [FW-1:0]   h_rq_f = 0;
    wire           h_rq_c;
    wire           h_an_v, h_an_vc;
    wire [FW-1:0]  h_an_f;
    reg  [1:0]     h_an_c = 0;
    wire           h_unused_v, h_unused_vc; wire [FW-1:0] h_unused_f; wire [1:0] h_unused_c;

    // HBM models' errors (rule breaks), one per place
    integer derr [0:NN-1];

    genvar gx, gy;
    generate for (gy = 0; gy < Y; gy = gy + 1) begin : row
        for (gx = 0; gx < X; gx = gx + 1) begin : col
            localparam n = gy * X + gx;
            localparam [XW-1:0] PX = gx;
            localparam [YW-1:0] PY = gy;
            // side inputs from the neighbours (tied off at the edge)
            if (gy > 0) begin : sn
                assign rqiv[n][0] = rqov[n-X][2]; assign rqif[n][0*FW +: FW] = rqof[n-X][2*FW +: FW];
                assign rqoc[n][0] = rqic[n-X][2];
                assign aniv[n][0] = anov[n-X][2]; assign anivc[n][0] = anovc[n-X][2];
                assign anif[n][0*FW +: FW] = anof[n-X][2*FW +: FW]; assign anoc[n][1:0] = anic[n-X][5:4];
            end else begin : tn
                assign rqiv[n][0] = 0; assign rqif[n][0*FW +: FW] = 0; assign rqoc[n][0] = 0;
                assign aniv[n][0] = 0; assign anivc[n][0] = 0; assign anif[n][0*FW +: FW] = 0; assign anoc[n][1:0] = 0;
            end
            if (gx < X - 1) begin : se
                assign rqiv[n][1] = rqov[n+1][3]; assign rqif[n][1*FW +: FW] = rqof[n+1][3*FW +: FW];
                assign rqoc[n][1] = rqic[n+1][3];
                assign aniv[n][1] = anov[n+1][3]; assign anivc[n][1] = anovc[n+1][3];
                assign anif[n][1*FW +: FW] = anof[n+1][3*FW +: FW]; assign anoc[n][3:2] = anic[n+1][7:6];
            end else begin : te
                assign rqiv[n][1] = 0; assign rqif[n][1*FW +: FW] = 0; assign rqoc[n][1] = 0;
                assign aniv[n][1] = 0; assign anivc[n][1] = 0; assign anif[n][1*FW +: FW] = 0; assign anoc[n][3:2] = 0;
            end
            if (gy < Y - 1) begin : ss
                assign rqiv[n][2] = rqov[n+X][0]; assign rqif[n][2*FW +: FW] = rqof[n+X][0*FW +: FW];
                assign rqoc[n][2] = rqic[n+X][0];
                assign aniv[n][2] = anov[n+X][0]; assign anivc[n][2] = anovc[n+X][0];
                assign anif[n][2*FW +: FW] = anof[n+X][0*FW +: FW]; assign anoc[n][5:4] = anic[n+X][1:0];
            end else begin : ts
                assign rqiv[n][2] = 0; assign rqif[n][2*FW +: FW] = 0; assign rqoc[n][2] = 0;
                assign aniv[n][2] = 0; assign anivc[n][2] = 0; assign anif[n][2*FW +: FW] = 0; assign anoc[n][5:4] = 0;
            end
            if (gx > 0) begin : sw
                assign rqiv[n][3] = rqov[n-1][1]; assign rqif[n][3*FW +: FW] = rqof[n-1][1*FW +: FW];
                assign rqoc[n][3] = rqic[n-1][1];
                assign aniv[n][3] = anov[n-1][1]; assign anivc[n][3] = anovc[n-1][1];
                assign anif[n][3*FW +: FW] = anof[n-1][1*FW +: FW]; assign anoc[n][7:6] = anic[n-1][3:2];
            end else begin : tw
                assign rqiv[n][3] = 0; assign rqif[n][3*FW +: FW] = 0; assign rqoc[n][3] = 0;
                assign aniv[n][3] = 0; assign anivc[n][3] = 0; assign anif[n][3*FW +: FW] = 0; assign anoc[n][7:6] = 0;
            end

            if (n == 0) begin : host
                node_routers #(.XW(XW), .YW(YW), .PW(PW), .D(D)) u (
                    .clk(clk), .rst(rst), .my_x(PX), .my_y(PY),
                    .rq_l_in_v(h_rq_v), .rq_l_in_flit(h_rq_f), .rq_l_in_credit(h_rq_c),
                    .rq_l_out_v(h_unused_v), .rq_l_out_flit(h_unused_f), .rq_l_out_credit(1'b0),
                    .an_l_in_v(1'b0), .an_l_in_vc(1'b0), .an_l_in_flit({FW{1'b0}}), .an_l_in_credit(h_unused_c),
                    .an_l_out_v(h_an_v), .an_l_out_vc(h_an_vc), .an_l_out_flit(h_an_f), .an_l_out_credit(h_an_c),
                    .rq_o_v(rqov[n]), .rq_o_flit(rqof[n]), .rq_o_credit(rqoc[n]),
                    .rq_i_v(rqiv[n]), .rq_i_flit(rqif[n]), .rq_i_credit(rqic[n]),
                    .an_o_v(anov[n]), .an_o_vc(anovc[n]), .an_o_flit(anof[n]), .an_o_credit(anoc[n]),
                    .an_i_v(aniv[n]), .an_i_vc(anivc[n]), .an_i_flit(anif[n]), .an_i_credit(anic[n]));
                initial derr[n] = 0;
            end else if (gy == 0 || gy == Y - 1) begin : mc
                wire act, pre, rf, rd, wr, rv;
                wire [BB-1:0] rb, cbk; wire [RB-1:0] rw; wire [CB-1:0] cl; wire [DW-1:0] wd, rdd;
                chip_mc #(.XW(XW), .YW(YW), .TW(TW), .CAW(CAW), .DW(DW), .D(D), .CB(CB), .BB(BB), .RB(RB), .LANE(1)) u (
                    .clk(clk), .rst(rst), .my_x(PX), .my_y(PY),
                    .rq_o_v(rqov[n]), .rq_o_flit(rqof[n]), .rq_o_credit(rqoc[n]),
                    .rq_i_v(rqiv[n]), .rq_i_flit(rqif[n]), .rq_i_credit(rqic[n]),
                    .an_o_v(anov[n]), .an_o_vc(anovc[n]), .an_o_flit(anof[n]), .an_o_credit(anoc[n]),
                    .an_i_v(aniv[n]), .an_i_vc(anivc[n]), .an_i_flit(anif[n]), .an_i_credit(anic[n]),
                    .d_act(act), .d_pre(pre), .d_ref(rf), .d_rd(rd), .d_wr(wr), .d_rbank(rb), .d_cbank(cbk),
                    .d_row(rw), .d_col(cl), .d_wdata(wd), .d_rvalid(rv), .d_rdata(rdd));
                hbm_dram_model #(.DW(DW), .CB(CB), .BB(BB), .RB(RB)) u_d (
                    .clk(clk), .rst(rst), .d_act(act), .d_pre(pre), .d_ref(rf), .d_rbank(rb), .d_row(rw),
                    .d_rd(rd), .d_wr(wr), .d_cbank(cbk), .d_col(cl), .d_wdata(wd), .d_rvalid(rv), .d_rdata(rdd));
                always @(*) derr[n] = u_d.errors;
            end else begin : tile
                chip_tile #(.N(N), .EAW(EAW), .DRAIN(1), .XW(XW), .YW(YW), .TW(TW), .CAW(CAW), .D(D)) u (
                    .clk(clk), .rst(rst), .my_x(PX), .my_y(PY),
                    .rq_o_v(rqov[n]), .rq_o_flit(rqof[n]), .rq_o_credit(rqoc[n]),
                    .rq_i_v(rqiv[n]), .rq_i_flit(rqif[n]), .rq_i_credit(rqic[n]),
                    .an_o_v(anov[n]), .an_o_vc(anovc[n]), .an_o_flit(anof[n]), .an_o_credit(anoc[n]),
                    .an_i_v(aniv[n]), .an_i_vc(anivc[n]), .an_i_flit(anif[n]), .an_i_credit(anic[n]));
                initial derr[n] = 0;
            end
        end
    end endgenerate

    // ---- the job (one image; every tile runs it in its own window) ----------
    reg [223:0] cmds [0:15];
    reg [31:0] vui [0:1023], vuc [0:63];
    reg [8+N*32-1:0] vuv [0:255];
    reg [EAW+DW-1:0] expv [0:65535];
    reg [DW-1:0] img [0:65535];
    reg [31:0] meta [0:6];
    reg [1023:0] pre;
    initial begin
        if (!$value$plusargs("PRE=%s", pre)) begin $display("need +PRE="); $finish; end
        $readmemh({pre, "_meta.hex"}, meta);
        $readmemh({pre, "_mem.hex"}, img, 0, meta[1] - 1);
        $readmemh({pre, "_cmd.hex"}, cmds, 0, meta[0] - 1);
        $readmemh({pre, "_exp.hex"}, expv, 0, meta[2] - 1);
        $readmemh({pre, "_vui.hex"}, vui, 0, meta[4] - 1);
        $readmemh({pre, "_vuc.hex"}, vuc, 0, meta[5] - 1);
        if (meta[6] > 0) $readmemh({pre, "_vuv.hex"}, vuv, 0, meta[6] - 1);
    end
    // the HBM model stores user word a at a with its bank bits shuffled
    function [MAW-1:0] phys; input [MAW-1:0] a;
        phys = a ^ (((a >> (CB + BB)) % (1 << BB)) << 2);
    endfunction
    // load and check: per channel (the model's memory is reached by name)
    integer errors = 0, checked = 0;
    event load_ev, check_ev;
    generate for (gx = 0; gx < NCH; gx = gx + 1) begin : chk
        localparam cn = chan_node(gx);
        integer t, a; reg [CAW-1:0] ca;
        always @(load_ev)
            for (t = 0; t < NT; t = t + 1)
                for (a = 0; a < meta[1]; a = a + 1) begin
                    ca = t * WIN + a;
                    if (ca[LCH-1:0] == gx) row[cn / X].col[cn % X].mc.u_d.mem[phys(ca >> LCH)] = img[a];
                end
        always @(check_ev)
            for (t = 0; t < NT; t = t + 1)
                for (a = 0; a < meta[2]; a = a + 1) begin
                    ca = t * WIN + expv[a][EAW+DW-1:DW];
                    if (ca[LCH-1:0] == gx) begin
                        checked = checked + 1;
                        if (row[cn / X].col[cn % X].mc.u_d.mem[phys(ca >> LCH)] !== expv[a][DW-1:0]) begin
                            errors = errors + 1;
                            if (errors < 6) $display("MISMATCH tile %0d word %h: got %h want %h", t,
                                expv[a][EAW+DW-1:DW], row[cn / X].col[cn % X].mc.u_d.mem[phys(ca >> LCH)], expv[a][DW-1:0]);
                        end
                    end
                end
    end endgenerate

    // ---- host: requests out, answers in ---------------------------------------
    integer hcred = D;
    reg [63:0] st [0:NN-1];
    reg [NN-1:0] st_new;
    always @(posedge clk) begin
        h_an_c <= 2'b00;
        if (!rst) hcred <= hcred - h_rq_v + h_rq_c;
        if (h_an_v) begin
            h_an_c <= h_an_vc ? 2'b10 : 2'b01;
            st[h_an_f[DW + CAW +: TW]] <= h_an_f[DW-1:0];         // tag = which tile asked
            st_new[h_an_f[DW + CAW +: TW]] <= 1'b1;
        end
    end
    // a request from the host (at x = 0, y = 0) to place `node`; tag = node
    task send; input integer node; input we; input [CAW-1:0] addr; input [DW-1:0] data;
        reg [XW-1:0] dx; reg [YW-1:0] dy; reg [TW-1:0] tg; begin
        dx = node % X; dy = node / X; tg = node;
        while (hcred == 0) @(posedge clk);
        #1 h_rq_v = 1;
        h_rq_f = {dx, dy, we, {XW{1'b0}}, {YW{1'b0}}, tg, addr, data};
        @(posedge clk); #1 h_rq_v = 0;
    end endtask
    function [CAW-1:0] cfg; input [3:0] region; input [11:0] low; cfg = {region, low}; endfunction

    integer n, t, k, p, c, t0, tdone, left, cx;
    reg [XW-1:0] px; reg [YW-1:0] py;
    reg [NN-1:0] done_v;
    reg [CP*DW-1:0] cw;
    reg [N*32-1:0] vw;
    initial begin
        st_new = 0; done_v = 0;
        #1; -> load_ev;
        repeat (3) @(posedge clk); #1 rst = 0;
        // load every tile over the network
        t = 0;
        for (n = 0; n < NN; n = n + 1) if (kind(n) == 0) begin
            send(n, 1, cfg(1, 2), LCH);
            for (c = 0; c < NCH; c = c + 1) begin
                cx = chan_node(c); px = cx % X; py = cx / X;
                send(n, 1, cfg(2, c), {px, py});
            end
            send(n, 1, cfg(1, 1), t * WIN);
            for (k = 0; k < meta[4]; k = k + 1) send(n, 1, cfg(3, k), vui[k]);
            for (k = 0; k < meta[5]; k = k + 1) send(n, 1, cfg(4, k), vuc[k]);
            for (k = 0; k < meta[6]; k = k + 1) begin
                vw = vuv[k][N*32-1:0];
                for (p = 0; p < VP; p = p + 1) send(n, 1, cfg(5, {vuv[k][8+N*32-1 -: 8], p[1:0]}), vw[p*DW +: DW]);
            end
            for (k = 0; k < meta[0]; k = k + 1) begin
                cw = cmds[k];
                for (p = 0; p < CP; p = p + 1) send(n, 1, cfg(0, {p[4:0], k[3:0]}), cw[p*DW +: DW]);
            end
            send(n, 1, cfg(1, 0), meta[0]);
            t = t + 1;
        end
        // start them all, then poll until every tile is done
        t0 = cyc;
        for (n = 0; n < NN; n = n + 1) if (kind(n) == 0) send(n, 1, cfg(1, 0), meta[0] | 32'h100);
        left = NT;
        while (left > 0) begin
            for (n = 0; n < NN; n = n + 1) if (kind(n) == 0 && !done_v[n]) begin
                st_new[n] = 0;
                send(n, 0, cfg(1, 0), 0);
                while (!st_new[n]) @(posedge clk);
                if (st[n][1]) begin done_v[n] = 1; left = left - 1; end
            end
            if (cyc - t0 > 400000) begin $display("TIMEOUT: %0d tiles not done", left); $display("FAIL"); $finish; end
        end
        tdone = cyc - t0;
        repeat (20) @(posedge clk);
        -> check_ev; #1;
        for (n = 0; n < NN; n = n + 1) errors = errors + derr[n];
        $display("CHIP %0dx%0d grid, %0d tiles of %0dx%0d, %0d HBM channels used: %0d words checked, %0d errors",
                 X, Y, NT, N, N, NCH, checked, errors);
        $display("CHIP all tiles done %0d ticks after the start (one tile's engine is fed %0d ticks)", tdone, meta[3]);
        if (errors == 0 && checked == NT * meta[2]) $display("PASS"); else $display("FAIL");
        $finish;
    end
endmodule

// tile_ni.v - a tile's network interface (the chip tile, D-033)
//
// Plain language: the tile (tile_v4.v) has one simple main-memory port and
// expects read answers back in the order it asked. On the chip, main
// memory is many HBM channels at the edges of the network (D-030), and
// their answers come back in any order. This block sits between the two:
//   * each memory request becomes a request flit to the channel that holds
//     that word: words are spread over 2^lch channels in turn (chip word
//     address = base + tile address; channel = its low lch bits; the
//     channel's grid position comes from a table);
//   * read answers carry a tag (their place in a reorder buffer) and are
//     handed to the tile in the order it asked;
//   * write answers (the controller confirms every write) are counted, so
//     the tile only reports "done" once all its writes have landed;
//   * the tile is set up over the network too: requests addressed to the
//     tile itself write its command list, vector-unit program, base address
//     and channel table, start it, or read its status. So a tile needs no
//     wires besides its network links, and tiles can be placed edge to edge.
//
// Flits as mc_node.v (request and answer networks have the same format):
//   {dst_x, dst_y, we, src_x, src_y, tag, addr, data}
// Set-up addresses (the addr of a request to this tile):
//   addr[15:12] = 0  command: addr[3:0] = index, addr[8:4] = piece of
//                    CDW/DW (the last piece writes the command)
//                 1  control: addr[3:0] = 0: data[4:0] = commands, data[8]
//                    = start; 1: base address; 2: lch (channels = 2^lch);
//                    a read of control returns the status word
//                 2  channel table: addr[5:0] = channel, data = {x, y}
//                 3  vector-unit program word: addr[9:0]
//                 4  vector-unit constant: addr[5:0]
//                 5  vector-unit data: addr[9:2] = vector address, addr[1:0]
//                    = piece of N*32/DW (the last piece writes the word)
// Status word: {ticks_post, ticks_engine, ticks_busy, writes in flight
// (16 bits), done, busy} in the low bits of data (cut to DW).
module tile_ni #(
    parameter N   = 4,
    parameter XW  = 5, YW = 5,
    parameter TW  = 7,            // tag bits: 2^TW reads in flight
    parameter CAW = 26,           // chip word address bits (= flit addr field)
    parameter EAW = 20,           // tile address bits
    parameter D   = 4             // router queue depth (credits)
) (
    input  wire                 clk,
    input  wire                 rst,
    input  wire [XW-1:0]        my_x,
    input  wire [YW-1:0]        my_y,
    // tile memory port
    input  wire                 t_req,
    input  wire                 t_we,
    input  wire [EAW-1:0]       t_addr,
    input  wire [DW-1:0]        t_wdata,
    output wire                 t_ready,
    output reg                  t_rvalid,
    output wire [DW-1:0]        t_rdata,
    // tile set-up and status
    output reg                  cmd_we,
    output reg  [3:0]           cmd_idx,
    output reg  [CDW-1:0]       cmd_data,
    output reg  [4:0]           n_cmds,
    output reg                  start,
    input  wire                 busy,
    input  wire                 done,
    input  wire [31:0]          ticks_busy, ticks_engine, ticks_post,
    output reg                  vu_imem_we,
    output reg  [9:0]           vu_imem_addr,
    output reg  [31:0]          vu_imem_data,
    output reg                  vu_cmem_we,
    output reg  [5:0]           vu_cmem_addr,
    output reg  [31:0]          vu_cmem_data,
    output reg                  vu_vmem_we,
    output reg  [7:0]           vu_vmem_addr,
    output reg  [N*32-1:0]      vu_vmem_wdata,
    // request network, local port of this tile's request router
    output reg                  rq_o_v,          // tile -> network
    output reg  [FW-1:0]        rq_o_flit,
    input  wire                 rq_o_credit,
    input  wire                 rq_i_v,          // network -> tile (set-up)
    input  wire [FW-1:0]        rq_i_flit,
    output reg                  rq_i_credit,
    // answer network (two lanes), local port of this tile's answer router
    output reg                  an_o_v,          // status answers, lane 0
    output wire                 an_o_vc,
    output reg  [FW-1:0]        an_o_flit,
    input  wire [1:0]           an_o_credit,
    input  wire                 an_i_v,          // memory answers
    input  wire                 an_i_vc,
    input  wire [FW-1:0]        an_i_flit,
    output reg  [1:0]           an_i_credit
);
    localparam DW  = N * 8;
    localparam CDW = 224;
    localparam HT  = XW + YW + TW;
    localparam PW  = 1 + HT + CAW + DW;
    localparam FW  = XW + YW + PW;
    localparam CP  = (CDW + DW - 1) / DW;      // pieces per command
    localparam VP  = N * 32 / DW;              // pieces per vector-unit data word (4)
    localparam CW  = $clog2(D + 1);
    localparam RN  = 1 << TW;

    // ---- set-up registers ----------------------------------------------------
    reg [CAW-1:0]     base;
    reg [2:0]         lch;
    reg [XW+YW-1:0]   chan [0:63];
    reg               done_seen;
    reg [15:0]        wr_out;                  // writes sent, not yet confirmed

    // ---- tile -> network: requests -----------------------------------------
    reg [CW-1:0]  rq_cred;
    reg [TW:0]    rob_n;                       // reads issued, not yet handed to the tile
    reg [TW-1:0]  rob_w, rob_r;
    wire          rob_room = rob_n < RN;
    assign t_ready = (rq_cred != 0) && (t_we || rob_room);
    wire          t_go = t_req && t_ready;
    wire [CAW-1:0] ca = base + t_addr;
    wire [5:0]    ch = ca[5:0] & ((6'd1 << lch) - 1'b1);
    wire [CAW-1:0] cw = ca >> lch;
    always @(posedge clk) begin
        rq_o_v <= 1'b0;
        if (t_go)
            rq_o_flit <= {chan[ch], t_we, my_x, my_y, t_we ? {TW{1'b0}} : rob_w, cw, t_wdata};
        if (rst) begin
            rq_cred <= D;
        end else begin
            rq_o_v  <= t_go;
            rq_cred <= rq_cred - t_go + rq_o_credit;
        end
    end

    // ---- network -> tile: answers into the reorder buffer --------------------
    wire          a_we  = an_i_flit[PW-1];
    wire [TW-1:0] a_tag = an_i_flit[DW + CAW +: TW];
    wire [DW-1:0] a_dat = an_i_flit[DW-1:0];
    wire          a_rd  = an_i_v && !a_we;
    reg  [RN-1:0] rv;                          // entry has its answer
    wire          give = rv[rob_r];
    // the buffer's data: a memory block (one read, one write per tick)
    sram_1r1w #(DW, TW) u_rob (clk, rob_r, t_rdata, a_rd, a_tag, a_dat);
    always @(posedge clk) begin
        an_i_credit <= 2'b00;
        t_rvalid <= 1'b0;
        if (rst) begin
            rv <= 0; rob_w <= 0; rob_r <= 0; rob_n <= 0; wr_out <= 0;
        end else begin
            an_i_credit <= {an_i_v && an_i_vc, an_i_v && !an_i_vc};
            rv <= (rv | (a_rd ? ({{(RN-1){1'b0}}, 1'b1} << a_tag) : {RN{1'b0}}))
                  & ~(give ? ({{(RN-1){1'b0}}, 1'b1} << rob_r) : {RN{1'b0}});
            if (give) rob_r <= rob_r + 1'b1;
            t_rvalid <= give;                  // data comes out of the block next tick
            if (t_go && !t_we) rob_w <= rob_w + 1'b1;
            rob_n <= rob_n + (t_go && !t_we) - give;
            wr_out <= wr_out + (t_go && t_we) - (an_i_v && a_we);
        end
    end

    // ---- network -> tile: set-up requests (queue of D) -----------------------
    reg [FW-1:0]          sq [0:D-1];
    reg [$clog2(D)-1:0]   sq_r, sq_w;
    reg [$clog2(D):0]     sq_n;
    reg [CW-1:0]          an_cred;
    wire [FW-1:0] s  = sq[sq_r];
    wire          s_we = s[PW-1];
    wire [HT-1:0] s_ht = s[PW-2 -: HT];
    wire [CAW-1:0] s_a = s[DW +: CAW];
    wire [DW-1:0] s_d = s[DW-1:0];
    wire [3:0]    s_rg = s_a[15:12];
    // a status read waits for answer credit; writes go at once
    wire          s_go = (sq_n != 0) && (s_we || an_cred != 0);
    assign an_o_vc = 1'b0;
    // pieces are shifted in from the top: after CP of them, piece k sits at
    // bits k*DW (the command is the low CDW bits)
    reg  [CP*DW-1:0] cstage;
    wire [CP*DW-1:0] cshift = {s_d, cstage} >> DW;
    reg  [N*32-1:0] vstage;
    wire [DW+96+16-1:0] st_word = {ticks_post, ticks_engine, ticks_busy, wr_out, done_seen && wr_out == 0, busy};
    integer k;
    always @(posedge clk) begin
        if (rq_i_v) sq[sq_w] <= rq_i_flit;
        cmd_we <= 1'b0; start <= 1'b0; vu_imem_we <= 1'b0; vu_cmem_we <= 1'b0; vu_vmem_we <= 1'b0;
        an_o_v <= 1'b0; rq_i_credit <= 1'b0;
        if (s_go && !s_we)
            an_o_flit <= {s_ht[HT-1 -: XW + YW], 1'b0, s_ht, {CAW{1'b0}}, st_word[DW-1:0]};
        if (rst) begin
            sq_r <= 0; sq_w <= 0; sq_n <= 0; an_cred <= D;
            base <= 0; lch <= 0; n_cmds <= 0; done_seen <= 1'b0;
            for (k = 0; k < 64; k = k + 1) chan[k] <= 0;
        end else begin
            if (rq_i_v) sq_w <= sq_w + 1'b1;
            if (s_go) sq_r <= sq_r + 1'b1;
            sq_n <= sq_n + rq_i_v - s_go;
            rq_i_credit <= s_go;
            an_o_v <= s_go && !s_we;
            an_cred <= an_cred - (s_go && !s_we) + an_o_credit[0];
            if (done) done_seen <= 1'b1;
            if (s_go && s_we) case (s_rg)
                4'd0: begin
                    // pieces arrive in order 0, 1, ...: shift each one in
                    cstage <= cshift;
                    if (s_a[8:4] == CP - 1) begin
                        cmd_we <= 1'b1; cmd_idx <= s_a[3:0]; cmd_data <= cshift[CDW-1:0];
                    end
                end
                4'd1: case (s_a[3:0])
                    4'd0: begin
                        n_cmds <= s_d[4:0];
                        if (s_d[8]) begin start <= 1'b1; done_seen <= 1'b0; end
                    end
                    4'd1: base <= s_d[CAW-1:0];
                    4'd2: lch  <= s_d[2:0];
                    default: ;
                endcase
                4'd2: chan[s_a[5:0]] <= s_d[XW+YW-1:0];
                4'd3: begin vu_imem_we <= 1'b1; vu_imem_addr <= s_a[9:0]; vu_imem_data <= s_d[31:0]; end
                4'd4: begin vu_cmem_we <= 1'b1; vu_cmem_addr <= s_a[5:0]; vu_cmem_data <= s_d[31:0]; end
                4'd5: begin
                    vstage <= {s_d, vstage[N*32-1:DW]};
                    if (s_a[1:0] == VP - 1) begin
                        vu_vmem_we <= 1'b1; vu_vmem_addr <= s_a[9:2]; vu_vmem_wdata <= {s_d, vstage[N*32-1:DW]};
                    end
                end
                default: ;
            endcase
        end
    end
endmodule

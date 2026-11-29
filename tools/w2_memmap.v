// w2_memmap.v - Yosys techmap: the chip tile's memories onto the stand-in
// memory blocks of tools/w2_mem.py (D-033). A memory is matched by its size,
// word width and read ports: each read port is read either a tick after its
// address (clocked: an SRAM port) or in the same tick (a register-file port);
// the block's name says which (imb_sram_WxB: clocked ports only; imb_rf_WxB_P:
// P lists the ports, s clocked, a same tick). Any other memory is left
// (_TECHMAP_FAIL_) and becomes flip-flops.
// Every matched memory in the RTL writes whole words, so the write enable of
// bit 0 is the word's write enable. The blocks return the old word when a
// clocked port reads the address being written in the same tick; where the
// RTL's port returns the new word instead (transparent), a bypass register
// here gives exactly that.
module \$mem_v2 (RD_CLK, RD_EN, RD_ARST, RD_SRST, RD_ADDR, RD_DATA, WR_CLK, WR_EN, WR_ADDR, WR_DATA);
    parameter MEMID = "";
    parameter signed SIZE = 4;
    parameter signed OFFSET = 0;
    parameter signed ABITS = 2;
    parameter signed WIDTH = 8;
    parameter signed INIT = 1'bx;
    parameter signed RD_PORTS = 1;
    parameter RD_WIDE_CONTINUATION = 1'b0;
    parameter RD_CLK_ENABLE = 1'b1;
    parameter RD_CLK_POLARITY = 1'b1;
    parameter RD_TRANSPARENCY_MASK = 1'b0;
    parameter RD_COLLISION_X_MASK = 1'b0;
    parameter RD_CE_OVER_SRST = 1'b0;
    parameter RD_INIT_VALUE = 1'bx;
    parameter RD_ARST_VALUE = 1'bx;
    parameter RD_SRST_VALUE = 1'bx;
    parameter signed WR_PORTS = 1;
    parameter WR_WIDE_CONTINUATION = 1'b0;
    parameter WR_CLK_ENABLE = 1'b1;
    parameter WR_CLK_POLARITY = 1'b1;
    parameter WR_PRIORITY_MASK = 1'b0;
    input  [RD_PORTS-1:0] RD_CLK, RD_EN, RD_ARST, RD_SRST;
    input  [RD_PORTS*ABITS-1:0] RD_ADDR;
    output [RD_PORTS*WIDTH-1:0] RD_DATA;
    input  [WR_PORTS-1:0] WR_CLK;
    input  [WR_PORTS*WIDTH-1:0] WR_EN;
    input  [WR_PORTS*ABITS-1:0] WR_ADDR;
    input  [WR_PORTS*WIDTH-1:0] WR_DATA;

    localparam A = (SIZE <= 2) ? 1 : $clog2(SIZE);
    localparam OK = WR_PORTS == 1 && OFFSET == 0 && RD_PORTS >= 1 && RD_PORTS <= 2;
    // port kinds: bit k of RD_CLK_ENABLE = port k clocked
    localparam K0 = RD_CLK_ENABLE[0];
    localparam K1 = (RD_PORTS == 2) ? RD_CLK_ENABLE[1] : 1'b0;
    localparam KEY = (RD_PORTS == 1) ? (K0 ? "s" : "a") : (K0 ? (K1 ? "ss" : "sa") : (K1 ? "as" : "aa"));
    // the blocks in the tile (tools/w2_tile.sh makes the same list)
    localparam KNOWN =
        (SIZE == 1024 && WIDTH == 1024 && KEY == "s")  ||
        (SIZE == 1024 && WIDTH == 256  && KEY == "s")  ||
        (SIZE == 1088 && WIDTH == 256  && KEY == "s")  ||
        (SIZE == 128  && WIDTH == 256  && KEY == "s")  ||
        (SIZE == 64   && WIDTH == 256  && KEY == "s")  ||
        (SIZE == 64   && WIDTH == 256  && KEY == "a")  ||
        (SIZE == 1024 && WIDTH == 32   && KEY == "s")  ||
        (SIZE == 256  && WIDTH == 1024 && KEY == "aa") ||
        (SIZE == 256  && WIDTH == 1024 && KEY == "as");

    wire          we = WR_EN[0];
    wire [A-1:0]  wa = WR_ADDR[A-1:0];
    wire [A-1:0]  ra0 = RD_ADDR[A-1:0];
    wire [A-1:0]  ra1 = RD_ADDR[ABITS +: A];
    wire [WIDTH-1:0] q0, q1;

    // transparent clocked port k: when it reads the word being written, the
    // RTL gives the new word; the block gives the old one, so remember it
    genvar k;
    generate
        for (k = 0; k < RD_PORTS; k = k + 1) begin : byp
            wire [WIDTH-1:0] q = (k == 0) ? q0 : q1;
            wire [A-1:0] ra = (k == 0) ? ra0 : ra1;
            if (RD_CLK_ENABLE[k] && RD_TRANSPARENCY_MASK[k]) begin : t
                reg hit; reg [WIDTH-1:0] wd;
                always @(posedge RD_CLK[k]) if (RD_EN[k]) begin
                    hit <= we && wa == ra; wd <= WR_DATA[WIDTH-1:0];
                end
                assign RD_DATA[k*WIDTH +: WIDTH] = hit ? wd : q;
            end else begin : n
                assign RD_DATA[k*WIDTH +: WIDTH] = q;
            end
        end
    endgenerate

`define S1(NAME) NAME m (.clk(WR_CLK[0]), .we(we), .waddr(wa), .wdata(WR_DATA), .raddr0(ra0), .rdata0(q0), .re0(RD_EN[0]));
    generate
        if (!OK || !KNOWN) begin : fail
            wire _TECHMAP_FAIL_ = 1'b1;
        end else if (SIZE == 1024 && WIDTH == 1024) begin : b0 `S1(imb_sram_1024x1024) end
        else if (SIZE == 1024 && WIDTH == 256) begin : b1 `S1(imb_sram_1024x256) end
        else if (SIZE == 1088 && WIDTH == 256) begin : b2 `S1(imb_sram_1088x256) end
        else if (SIZE == 128 && WIDTH == 256) begin : b3 `S1(imb_sram_128x256) end
        else if (SIZE == 64 && WIDTH == 256 && KEY == "s") begin : b4 `S1(imb_sram_64x256) end
        else if (SIZE == 64 && WIDTH == 256) begin : b5
            imb_rf_64x256_a m (.clk(WR_CLK[0]), .we(we), .waddr(wa), .wdata(WR_DATA), .raddr0(ra0), .rdata0(q0));
        end
        else if (SIZE == 1024 && WIDTH == 32) begin : b6 `S1(imb_sram_1024x32) end
        else if (KEY == "aa") begin : b7
            imb_rf_256x1024_aa m (.clk(WR_CLK[0]), .we(we), .waddr(wa), .wdata(WR_DATA),
                .raddr0(ra0), .rdata0(q0), .raddr1(ra1), .rdata1(q1));
        end
        else begin : b8
            imb_rf_256x1024_as m (.clk(WR_CLK[0]), .we(we), .waddr(wa), .wdata(WR_DATA),
                .raddr0(ra0), .rdata0(q0), .raddr1(ra1), .rdata1(q1), .re1(RD_EN[1]));
        end
    endgenerate
`undef S1
endmodule

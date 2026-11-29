// w2_memmap.v - Yosys techmap: the chip tile's memories onto the stand-in
// memory blocks of tools/w2_mem.py (D-033). A memory is matched by its size,
// word width and read ports (one tick later = clocked, or the same tick);
// any other memory is left (_TECHMAP_FAIL_) and becomes flip-flops.
// Every matched memory in the RTL writes whole words, so the write enable of
// bit 0 is the word's write enable. Reads never pass a word being written in
// the same tick (old data), as the blocks do.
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
    // one write port, no read reset, no read transparency
    localparam PLAIN = WR_PORTS == 1 && RD_TRANSPARENCY_MASK == 0 && OFFSET == 0;
    localparam S1 = PLAIN && RD_PORTS == 1 && RD_CLK_ENABLE == 1'b1;
`define BLK(NAME, WORDS, BITS, A) \
    if (S1 && SIZE == WORDS && WIDTH == BITS) begin \
        NAME m (.clk(WR_CLK[0]), .we(WR_EN[0]), .waddr(WR_ADDR[A-1:0]), .wdata(WR_DATA), \
                .raddr0(RD_ADDR[A-1:0]), .rdata0(RD_DATA), .re0(RD_EN[0])); \
    end else
    generate
        `BLK(imb_sram_1024x1024, 1024, 1024, 10)
        `BLK(imb_sram_1024x256, 1024, 256, 10)
        `BLK(imb_sram_1088x256, 1088, 256, 11)
        `BLK(imb_sram_128x256, 128, 256, 7)
        `BLK(imb_sram_64x256, 64, 256, 6)
        `BLK(imb_sram_1024x32, 1024, 32, 10)
        if (PLAIN && RD_PORTS == 2 && RD_CLK_ENABLE == 2'b10 && SIZE == 256 && WIDTH == 1024) begin
            // vector-unit data: port 0 read in the same tick, port 1 a tick later
            imb_rf_256x1024 m (.clk(WR_CLK[0]), .we(WR_EN[0]), .waddr(WR_ADDR[7:0]), .wdata(WR_DATA),
                .raddr0(RD_ADDR[7:0]), .rdata0(RD_DATA[1023:0]),
                .raddr1(RD_ADDR[ABITS +: 8]), .rdata1(RD_DATA[2047:1024]), .re1(RD_EN[1]));
        end else begin
            wire _TECHMAP_FAIL_ = 1'b1;
        end
    endgenerate
`undef BLK
endmodule

// vu_v2.v - the Imbewu vector unit, version 2 (goal G4; decision D-024)
//
// Version 1 plus: one-instruction 2^x and 1/x in every lane (a "special
// function unit", as GPUs have), and instructions that take a constant
// directly. SiLU drops from 50 to 7 instructions per vector, softmax from
// 41 to 11. The two functions are defined exactly as integer steps in
// tools/vu_asm.py (ex2_bits, rcp_bits); their tables come from there
// (rtl/vu_v2_tables.vh), so hardware and emulator agree bit for bit.
//  15 EX2   vd = 2^va (va clamped to -126..127), relative error < 2^-21
//  16 RCP   vd = 1/va, relative error < 2^-22 (zero -> infinity; results
//           below the normal range -> zero)
//  17 ADDC  vd = va + cmem[imm]    18 SUBC  vd = va - cmem[imm]
//  19 MULC  vd = va * cmem[imm]    20 MAXC  21 MINC  (max / min with cmem[imm])
// Each still takes one tick (the special functions are long paths; a real
// chip would pipeline them over a few ticks).
// ---------------------------------------------------------------------------
// (Description of version 1 follows.)
// vu_v1.v - the Imbewu vector unit, version 1 (Phase 2; goal G4)
//
// Plain language: besides matrix multiplies, a language model needs smaller
// steps on whole rows of numbers: softmax (in attention), normalisation
// between layers, and activation functions such as SiLU. This unit does
// them in FP32, one lane per engine column, so it can work directly on the
// engine's output rows. It runs a short program of simple vector
// instructions; exp, reciprocal and square root are built from them in
// software (fw/ is not needed: programs come from tools/vu_asm.py).
//
// Memories (written from outside before start):
//   imem: 1,024 instructions    cmem: 64 FP32 constants
//   vmem: 256 vectors of L FP32 lanes (data in and results out)
// Registers: v0..v7, each L lanes.
//
// Instruction (32 bits): op[31:26] vd[25:23] va[22:20] vb[19:17] imm[16:0]
//   0 HALT                     8 RSUM  vd = sum of va's lanes, in every lane
//   1 LD    vd = vmem[imm]     9 RMAX  vd = max of va's lanes, in every lane
//   2 ST    vmem[imm] = va    10 CONST vd = cmem[imm] in every lane
//   3 ADD   vd = va + vb      11 FLOOR vd = floor(va)
//   4 SUB   vd = va - vb      12 POW2I vd = 2^va (va a whole number; -126..127)
//   5 MUL   vd = va * vb      13 RCPS  vd = first guess of 1/va (va > 0)
//   6 MAX   vd = max(va, vb)  14 RSQS  vd = first guess of 1/sqrt(va) (va > 0)
//   7 MIN   vd = min(va, vb)
// Every instruction takes MC ticks (a lane sum log2(L) x SPT, a lane max MCR). Lane sums use a fixed pairwise order
// (lanes 0+1, 2+3, ... then pairs of those), so results are repeatable.
module vu_v2 #(
    parameter L = 4,                // lanes (a power of two)
    // ticks per instruction: an instruction's inputs (registers, program
    // counter) hold for MC ticks and its result is written on the last one,
    // so the lane arithmetic (2^x, 1/x, the max tree) has MC ticks
    // to settle. Results are the same for any MC; the unit is MC times
    // slower. 1 = one instruction per tick (as before); the chip tile uses
    // more (D-033).
    parameter MC = 1,
    // ticks for the two instructions that use the trees across the lanes
    // (8 lane sum: five FP32 additions one after another; 9 lane max): in
    // the layout the sum tree alone takes about 20 ns
    parameter MCR = MC,
    // ticks per pass of the lane sum: the sum uses L/2 adders over log2(L)
    // passes (lanes 0+1, 2+3, ... then pairs of those: the same order as a
    // full tree, so the same results), so a lane sum takes log2(L) x SPT
    // ticks; each pass has SPT ticks to settle
    parameter SPT = 1
) (
    input  wire          clk,
    input  wire          rst,
    // loading programs, constants and data
    input  wire          imem_we,
    input  wire [9:0]    imem_addr,
    input  wire [31:0]   imem_data,
    input  wire          cmem_we,
    input  wire [5:0]    cmem_addr,
    input  wire [31:0]   cmem_data,
    input  wire          vmem_we,
    input  wire [7:0]    vmem_addr,
    input  wire [L*32-1:0] vmem_wdata,
    output wire [L*32-1:0] vmem_rdata,
    input  wire          start,
    output reg           busy,
    output reg  [15:0]   ticks
);
    reg [31:0]     imem [0:1023];
    reg [31:0]     cmem [0:63];
    reg [L*32-1:0] vmem [0:255];
    reg [L*32-1:0] vr   [0:7];
    reg [9:0]      pc;

    wire [31:0] ins = imem[pc];
    wire [5:0]  op  = ins[31:26];
    wire [2:0]  vd  = ins[25:23], va = ins[22:20], vb = ins[19:17];
    wire [16:0] imm = ins[16:0];
    wire        cop = (op >= 6'd17 && op <= 6'd21);        // constant operand
    wire [L*32-1:0] A = vr[va];
    wire [L*32-1:0] B = cop ? {L{cmem[imm[5:0]]}} : vr[vb];

    // the special functions (2^x and 1/x) are in vu_sfu below, one per lane

    assign vmem_rdata = vmem[vmem_addr];

    // ---- per-lane arithmetic ------------------------------------------------
    // one lane's arithmetic and its result for this instruction (vu_lane
    // below: a module of its own, so the layout can repeat one lane)
    wire [L*32-1:0] R;
    genvar l;
    generate
        for (l = 0; l < L; l = l + 1) begin : lane
            vu_lane u_l (.a(A[l*32 +: 32]), .b(B[l*32 +: 32]), .op(op), .y(R[l*32 +: 32]));
        end
    endgenerate

    // ---- lane sums: L/2 adders used in log2(L) passes ----------------------
    // pass 0 adds pairs of lanes, each later pass pairs of the last pass's
    // sums (in sacc); the last pass's first sum is the result
    localparam LV = $clog2(L);
    localparam H  = L / 2;
    reg  [31:0] sacc [0:H-1];
    reg  [3:0]  spass;                        // pass within a lane sum
    reg  [5:0]  s_n;                          // tick within the pass
    wire [31:0] sy [0:H-1];
    genvar t, q;
    generate
        for (q = 0; q < H; q = q + 1) begin : sadd
            wire [31:0] x0 = (spass == 4'd0) ? A[(2*q)*32 +: 32] : sacc[(2*q) % H];
            wire [31:0] x1;
            if (2*q+1 < H) begin : hi
                assign x1 = (spass == 4'd0) ? A[(2*q+1)*32 +: 32] : sacc[2*q+1];
            end else begin : lo
                assign x1 = A[(2*q+1)*32 +: 32];        // used in pass 0 only
            end
            fp32_add u_s (.a(x0), .b(x1), .y(sy[q]));
        end
    endgenerate

    // ---- lane maxima: a fixed pairwise tree ------------------------------------
    wire [31:0] mt [0:LV][0:L-1];
    generate
        for (q = 0; q < L; q = q + 1) begin : leaf
            assign mt[0][q] = A[q*32 +: 32];
        end
        for (t = 1; t <= LV; t = t + 1) begin : lev
            for (q = 0; q < (L >> t); q = q + 1) begin : node
                vu_max2 u_m (.x(mt[t-1][2*q]), .y(mt[t-1][2*q+1]), .m(mt[t][q]));
            end
        end
    endgenerate

    // ---- the sequencer ------------------------------------------------------------
    integer z;
    reg  [5:0] mc_n;                          // tick within the instruction
    wire       last = (op == 6'd8) ? (mc_n == LV * SPT - 1) :
                      (op == 6'd9) ? (mc_n == MCR - 1) : (mc_n == MC - 1);
    integer y;
    always @(posedge clk) begin
        if (rst || !busy || op != 6'd8 || last) begin
            s_n <= 6'd0; spass <= 4'd0;
        end else if (s_n == SPT - 1) begin
            s_n <= 6'd0; spass <= spass + 1'b1;
            for (y = 0; y < H; y = y + 1) sacc[y] <= sy[y];
        end else
            s_n <= s_n + 1'b1;
    end
    always @(posedge clk) begin
        if (imem_we) imem[imem_addr] <= imem_data;
        if (cmem_we) cmem[cmem_addr] <= cmem_data;
        if (vmem_we && !busy) vmem[vmem_addr] <= vmem_wdata;
        if (rst) begin
            busy <= 1'b0; pc <= 10'd0; ticks <= 16'd0; mc_n <= 6'd0;
        end else if (start && !busy) begin
            busy <= 1'b1; pc <= 10'd0; ticks <= 16'd0; mc_n <= 6'd0;
        end else if (busy && !last) begin
            ticks <= ticks + 1'b1;
            mc_n <= mc_n + 1'b1;
        end else if (busy) begin
            ticks <= ticks + 1'b1;
            mc_n <= 6'd0;
            pc <= pc + 1'b1;
            case (op)
                6'd0: busy <= 1'b0;                              // HALT
                6'd1: vr[vd] <= vmem[imm[7:0]];
                6'd2: vmem[imm[7:0]] <= A;
                // lane operations: each lane's result (vu_lane)
                6'd3, 6'd4, 6'd5, 6'd6, 6'd7, 6'd11, 6'd12, 6'd13, 6'd14, 6'd15, 6'd16,
                6'd17, 6'd18, 6'd19, 6'd20, 6'd21: vr[vd] <= R;
                6'd8: vr[vd] <= {L{sy[0]}};
                6'd9: vr[vd] <= {L{mt[LV][0]}};
                6'd10: vr[vd] <= {L{cmem[imm[5:0]]}};
                default: ;
            endcase
        end
    end
endmodule

// vu_max2 - the larger of two FP32 values (a node of the lane max tree)
module vu_max2 (
    input  wire [31:0] x,
    input  wire [31:0] y,
    output wire [31:0] m
);
    wire x_lt_y = (x[31] != y[31]) ? (x[31] && !(x[30:0] == 0 && y[30:0] == 0))
                                   : (x[31] ? (x[30:0] > y[30:0]) : (x[30:0] < y[30:0]));
    assign m = x_lt_y ? y : x;
endmodule

// vu_sfu - one lane's special functions (2^x and 1/x), a module of its own so
// that synthesis maps it once for all lanes; definitions as tools/vu_asm.py
module vu_sfu (
    input  wire [31:0] a,
    output wire [31:0] ex2,
    output wire [31:0] rcp
);
    `include "vu_v2_tables.vh"
    // ---- 2^x (see ex2_bits in tools/vu_asm.py) --------------------------------
    function [31:0] f_ex2;
        input [31:0] a;
        reg [7:0] E; reg [23:0] M; reg [31:0] mag; reg lost;
        reg signed [33:0] X; reg signed [9:0] n; reg [23:0] fr;
        reg [17:0] d; reg [63:0] t1, t2; reg [31:0] e2; reg [63:0] m;
        integer sh;
        begin
            E = a[30:23];
            if (E >= 8'd134) X = a[31] ? -(34'sd126 <<< 24) : (34'sd127 <<< 24);
            else begin
                M  = (E != 0) ? {1'b1, a[22:0]} : {1'b0, a[22:0]};
                sh = (E != 0) ? E - 126 : -125;
                if (sh >= 0) begin mag = M << sh; lost = 1'b0; end
                else if (sh > -32) begin mag = M >> (-sh); lost = (M & ((32'd1 << (-sh)) - 1)) != 0; end
                else begin mag = 0; lost = (M != 0); end
                X = a[31] ? -$signed({2'b00, mag}) - (lost ? 34'sd1 : 34'sd0) : $signed({2'b00, mag});
                if (X < -(34'sd126 <<< 24)) X = -(34'sd126 <<< 24);
                if (X > (34'sd127 <<< 24))  X = 34'sd127 <<< 24;
            end
            n  = X >>> 24;
            fr = X[23:0];
            d  = fr[17:0];
            t1 = ({46'd0, d} * EX2_L1) >> 26;
            t2 = ((({46'd0, d} * d) >> 18) * EX2_L2) >> 32;
            e2 = 32'd1 << 30;
            e2 = e2 + t1[31:0] + t2[31:0];
            m  = ({40'd0, ex2_t(fr[23:18])} * e2) >> 30;
            if (m >= (64'd1 << 24)) begin m = m >> 1; n = n + 1; end
            f_ex2 = {1'b0, n[7:0] + 8'd127, m[22:0]};
        end
    endfunction

    // ---- 1/x (see rcp_bits in tools/vu_asm.py) --------------------------------
    function [31:0] f_rcp;
        input [31:0] a;
        reg [23:0] M; reg [6:0] i; reg signed [17:0] dl; reg [95:0] c;
        reg signed [63:0] p1, p2, R; reg [35:0] dd; reg signed [9:0] field; reg [63:0] m;
        begin
            if (a[30:23] == 8'd0)        f_rcp = {a[31], 8'hFF, 23'd0};
            else if (a[30:23] == 8'hFF)  f_rcp = {a[31], 31'd0};
            else begin
                M  = {1'b1, a[22:0]};
                i  = M[22:16];
                dl = $signed({1'b0, M}) - $signed({1'b0, 24'd8388608 + ({17'd0, i} << 16) + 24'd32768});
                c  = rcp_c(i);
                p1 = ($signed({32'd0, c[63:32]}) * dl) >>> 23;
                dd = (dl * dl) >> 23;
                p2 = ($signed({32'd0, c[31:0]}) * $signed({28'd0, dd})) >>> 23;
                R  = $signed({32'd0, c[95:64]}) - p1 + p2;
                if (R >= (64'sd1 <<< 31)) begin field = 10'sd254 - $signed({2'b00, a[30:23]}); m = R >> 8; end
                else                      begin field = 10'sd253 - $signed({2'b00, a[30:23]}); m = R >> 7; end
                if (field <= 0) f_rcp = {a[31], 31'd0};
                else            f_rcp = {a[31], field[7:0], m[22:0]};
            end
        end
    endfunction
    assign ex2 = f_ex2(a);
    assign rcp = f_rcp(a);
endmodule

// vu_lane - one lane of the vector unit: every operation's result for the
// lane's two numbers a and b, and the one this instruction asks for (op;
// codes as vu_v2). A module of its own so the layout can lay out one lane
// and repeat it.
module vu_lane (
    input  wire [31:0] a,
    input  wire [31:0] b,
    input  wire [5:0]  op,
    output reg  [31:0] y
);
    wire [31:0] r_add, r_sub, r_mul, r_max, r_min, r_floor, r_pow2, r_rcp, r_rsq, r_ex2, r_rcpf;
    vu_sfu u_sfu (.a(a), .ex2(r_ex2), .rcp(r_rcpf));
    fp32_add u_add (.a(a), .b(b), .y(r_add));
    fp32_add u_sub (.a(a), .b({~b[31], b[30:0]}), .y(r_sub));
    fp32_mul u_mul (.a(a), .b(b), .y(r_mul));
    // max / min of two FP32 numbers (no NaNs expected)
    wire a_lt_b = (a[31] != b[31]) ? (a[31] && !(a[30:0] == 0 && b[30:0] == 0))
                                   : (a[31] ? (a[30:0] > b[30:0]) : (a[30:0] < b[30:0]));
    assign r_max = a_lt_b ? b : a;
    assign r_min = a_lt_b ? a : b;
    // floor: drop the fraction bits (towards zero), then subtract 1
    // if the number was negative and had a fraction
    wire [7:0]  ex = a[30:23];
    wire [31:0] fmask = (ex >= 8'd150) ? 32'hFFFFFFFF :
                        (ex < 8'd127)  ? 32'h80000000 :
                        ~((32'h007FFFFF) >> (ex - 8'd127));
    wire [31:0] tr = a & fmask;                       // truncated
    wire        frac = (tr != a);
    wire [31:0] tr_m1;
    fp32_add u_fl (.a(tr), .b(32'hBF800000), .y(tr_m1));   // tr - 1
    assign r_floor = (a[31] && frac) ? tr_m1 : tr;
    // 2^n for a whole number n held as FP32, clamped to -126..127
    wire [23:0] mm = {1'b1, a[22:0]};
    wire [7:0]  k  = (ex < 8'd127) ? 8'd0 :
                     (ex > 8'd133) ? 8'd200 : mm[23:16] >> (8'd134 - ex);
    wire signed [9:0] n = a[31] ? -$signed({2'b0, k}) : $signed({2'b0, k});
    wire signed [9:0] nc = (n > 10'sd127) ? 10'sd127 : (n < -10'sd126) ? -10'sd126 : n;
    wire [9:0] be = nc + 10'sd127;
    assign r_pow2 = {1'b0, be[7:0], 23'd0};
    // first guesses for 1/x and 1/sqrt(x) (well-known integer tricks)
    assign r_rcp = 32'h7EF311C3 - {1'b0, a[30:0]};
    assign r_rsq = 32'h5F3759DF - {2'b0, a[30:1]};
    always @(*)
        case (op)
            6'd3, 6'd17:  y = r_add;
            6'd4, 6'd18:  y = r_sub;
            6'd5, 6'd19:  y = r_mul;
            6'd6, 6'd20:  y = r_max;
            6'd7, 6'd21:  y = r_min;
            6'd11: y = r_floor;
            6'd12: y = r_pow2;
            6'd13: y = r_rcp;
            6'd14: y = r_rsq;
            6'd15: y = r_ex2;
            6'd16: y = r_rcpf;
            default: y = 32'd0;
        endcase
endmodule

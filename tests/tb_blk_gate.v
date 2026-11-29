// tb_blk_gate.v - replays one block's recorded inputs on its gate netlist
// (the finished layout's final.v) and checks every output against the
// recording from the engine simulation (tests/tb_systolic_v4.v -DBLKDUMP).
// Writes a VCD of the netlist's wires for the power report
// (tools/power_measure.sh, tools/power_report.tcl).
// Plusargs: +IN=<file> +OUT=<file> +TICKS=<n> +VCD=<file> +FROM=<tick>
//   the VCD covers ticks FROM..TICKS-1 (the steady part of the run)
//   +IDLE=<n>: instead, after the whole recording (the engine has finished),
//   hold the last inputs n more ticks and write the VCD of only those: the
//   power of a block with nothing to do (its clock still runs)
// Clock period 750 ps, as in the block's timing constraints.
`timescale 1ps/1ps
module tb_blk_gate;
    localparam IW = 3 + 22 + 288 + 512, OW = 2 + 22 + 288 + 512, MAXT = 16384;
    reg clk = 0;
    reg rst = 1, cap_in = 0, inj_in = 0;
    reg [21:0] a_in = 0;
    reg [287:0] b_in = 0;
    reg [511:0] dr_in = 0;
    wire cap_out, inj_out;
    wire [21:0] a_out;
    wire [287:0] b_out;
    wire [511:0] dr_out;
    v5_blk dut (.clk(clk), .rst(rst), .cap_in(cap_in), .cap_out(cap_out),
        .inj_in(inj_in), .inj_out(inj_out), .a_in(a_in), .a_out(a_out),
        .b_in(b_in), .b_out(b_out), .dr_in(dr_in), .dr_out(dr_out));
    always #375 clk = ~clk;

    reg [IW-1:0] vin  [0:MAXT-1];
    reg [OW-1:0] vout [0:MAXT-1];
    reg [1023:0] fin, fout, fvcd;
    integer ticks, from, idle, t, checked, skipped, errors;
    wire [OW-1:0] got = {cap_out, inj_out, a_out, b_out, dr_out};
    initial begin
        if (!$value$plusargs("IN=%s", fin) || !$value$plusargs("OUT=%s", fout) ||
            !$value$plusargs("TICKS=%d", ticks)) begin $display("need +IN= +OUT= +TICKS="); $finish; end
        if (!$value$plusargs("FROM=%d", from)) from = 0;
        if (!$value$plusargs("IDLE=%d", idle)) idle = 0;
        if (idle) from = -1;
        $readmemh(fin, vin, 0, ticks - 1);
        $readmemh(fout, vout, 0, ticks - 1);
        checked = 0; skipped = 0; errors = 0;
        // the recording is taken mid-tick; replay it at the same point
        @(posedge clk); #1;
        for (t = 0; t < ticks; t = t + 1) begin
            @(negedge clk);
            if (t == from && $value$plusargs("VCD=%s", fvcd)) begin
                $dumpfile(fvcd); $dumpvars(0, dut);
            end
            {rst, cap_in, inj_in, a_in, b_in, dr_in} = vin[t];
            #1;
            // registers that the engine leaves unset until data reaches
            // them read as unknown in the recording: those ticks are skipped
            if (^vout[t] === 1'bx) skipped = skipped + 1;
            else begin
                checked = checked + 1;
                if (got !== vout[t]) begin
                    errors = errors + 1;
                    if (errors < 4) $display("MISMATCH tick %0d: got %h want %h", t, got, vout[t]);
                end
            end
        end
        if (idle && $value$plusargs("VCD=%s", fvcd)) begin
            @(negedge clk); $dumpfile(fvcd); $dumpvars(0, dut);
            repeat (idle) @(negedge clk);
        end
        $display("gate netlist: %0d ticks checked, %0d skipped (unset), %0d errors", checked, skipped, errors);
        if (errors == 0 && checked > ticks / 2) $display("PASS"); else $display("FAIL");
        $finish;
    end
endmodule

#!/usr/bin/env python3
"""Stand-in memory blocks for the ASAP7 layout of the chip tile (D-033).

Plain language: ASAP7 has no memory generator; its kit holds one stand-in
memory block (fakeram7_256x32: 256 words of 32 bits, one port). The tile
needs memories of many sizes, with one write port and one or two read
ports, read either one tick after the address (an SRAM) or within the same
tick (a register file). This writes, for each size, the two files the
layout tools need, in the kit's own format:
  NAME.lef  the outline: size, pins on the left (inputs) and right (outputs)
            edges on M4, power stripes on M4, M1-M4 blocked inside;
  NAME.lib  timing and power for the timing tools.
Every number is a stand-in, labelled ASSUMED and scaled from the kit's block
(8.36 x 42 um for 8 Kbit, 0.218 ns read, 0.05 ns setup and hold):
  area      0.043 um^2 per bit (the kit's block) x 1.6 for a second port;
            x 3 for a register file (read in the same tick)
  read      0.218 ns + 0.03 ns per doubling of words beyond 256
  energy    the kit's 1.345 per access, scaled by word width and words
Pins: clk, we, waddr[A], wdata[W]; per read port k: raddrK[A], rdataK[W],
and for a port read one tick later also reK (read enable; without it the
data holds).

Also NAME.v (a black box for synthesis) and NAME_sim.v (its behaviour).

Usage: tools/w2_mem.py OUT_DIR NAME WORDS BITS PORTS
  PORTS: one letter per read port, s (one tick later) or a (same tick),
         e.g. "s" or "sa"
"""
import math
import os
import sys

PITCH = 0.192          # pin pitch on M4 (4 tracks)
STRIPE = 0.768         # power stripe pitch on M4 (as the kit's block)


def geometry(words, bits, ports):
    rf = "a" in ports
    per_bit = 0.043 * (3.0 if rf else 1.6) * (1 + 0.5 * (len(ports) - 1))
    area = words * bits * per_bit + 200.0
    a = max(1, math.ceil(math.log2(words)))
    n_in = 2 + a + bits + sum(a + (1 if p == "s" else 0) for p in ports)
    n_out = bits * len(ports)
    h = max(20.0, (max(n_in, n_out) + 4) * PITCH, math.sqrt(area / 2))
    h = math.ceil(h / STRIPE) * STRIPE
    w = max(8.0, math.ceil(area / h / 0.054) * 0.054)
    return w, h, a, area


def lef(name, words, bits, ports):
    w, h, a, _ = geometry(words, bits, ports)
    L = [f"# stand-in memory block (tools/w2_mem.py): {words} x {bits}, read ports {ports}",
         "VERSION 5.7 ;", 'BUSBITCHARS "[]" ;', f"MACRO {name}", f"  FOREIGN {name} 0 0 ;",
         "  SYMMETRY X Y R90 ;", f"  SIZE {w:.3f} BY {h:.3f} ;", "  CLASS BLOCK ;"]

    def pin(pname, direction, x0, y):
        L.extend([f"  PIN {pname}", f"    DIRECTION {direction} ;", "    USE SIGNAL ;", "    PORT",
                  "      LAYER M4 ;", f"      RECT {x0:.3f} {y:.3f} {x0 + 0.024:.3f} {y + 0.024:.3f} ;",
                  "    END", f"  END {pname}"])
    ins = ["clk", "we"] + [f"waddr[{i}]" for i in range(a)] + [f"wdata[{i}]" for i in range(bits)]
    outs = []
    for k, p in enumerate(ports):
        ins += [f"raddr{k}[{i}]" for i in range(a)] + ([f"re{k}"] if p == "s" else [])
        outs += [f"rdata{k}[{i}]" for i in range(bits)]
    for i, p in enumerate(ins):
        pin(p, "INPUT", 0.0, 0.048 + (i + 2) * PITCH)
    for i, p in enumerate(outs):
        pin(p, "OUTPUT", w - 0.024, 0.048 + (i + 2) * PITCH)
    for net, off in (("VDD", 0.384), ("VSS", 0.0)):
        L.extend([f"  PIN {net}", "    DIRECTION INOUT ;", f"    USE {'POWER' if net == 'VDD' else 'GROUND'} ;", "    PORT",
                  "      LAYER M4 ;"])
        y = off + 0.096
        while y + 0.096 < h:
            L.append(f"      RECT 0.100 {y:.3f} {w - 0.100:.3f} {y + 0.096:.3f} ;")
            y += STRIPE
        L.extend(["    END", f"  END {net}"])
    L.append("  OBS")
    for m in ("M1", "M2", "M3"):
        L.extend([f"    LAYER {m} ;", f"    RECT 0 0 {w:.3f} {h:.3f} ;"])
    L.extend(["    LAYER M4 ;", f"    RECT 0.100 0 {w - 0.100:.3f} {h:.3f} ;", "  END", f"END {name}", "END LIBRARY", ""])
    return "\n".join(L)


def lib(name, words, bits, ports):
    w, h, a, area = geometry(words, bits, ports)
    rd = 0.218 + 0.03 * max(0, math.log2(words / 256))
    e = 1.345 * (bits / 32) * math.sqrt(words / 256)
    leak = 0.2 * words * bits / 8192            # uW, ASSUMED
    T = name
    L = [f"/* stand-in memory block (tools/w2_mem.py): {words} x {bits}, read ports {ports}; ASSUMED numbers */",
         f"library({T}) {{", "  technology (cmos);", "  delay_model : table_lookup;", '  time_unit : "1ns";',
         '  voltage_unit : "1V";', '  current_unit : "1uA";', '  leakage_power_unit : "1uW";',
         "  capacitive_load_unit (1,pf);", '  pulling_resistance_unit : "1kohm";',
         "  nom_process : 1;", "  nom_temperature : 25.000;", "  nom_voltage : 0.7;",
         "  operating_conditions(tt_1.0_25.0) { process : 1; temperature : 25.000; voltage : 0.7; tree_type : balanced_tree; }",
         "  default_operating_conditions : tt_1.0_25.0;", "  default_max_transition : 0.227;",
         "  slew_lower_threshold_pct_fall : 20.000; slew_upper_threshold_pct_fall : 80.000;",
         "  slew_lower_threshold_pct_rise : 20.000; slew_upper_threshold_pct_rise : 80.000;",
         "  input_threshold_pct_fall : 50.000; input_threshold_pct_rise : 50.000;",
         "  output_threshold_pct_fall : 50.000; output_threshold_pct_rise : 50.000;",
         f"  lu_table_template({T}_d) {{ variable_1 : input_net_transition; variable_2 : total_output_net_capacitance; index_1 (\"0.009, 0.227\"); index_2 (\"0.005, 0.500\"); }}",
         f"  lu_table_template({T}_s) {{ variable_1 : total_output_net_capacitance; index_1 (\"0.005, 0.500\"); }}",
         f"  lu_table_template({T}_c) {{ variable_1 : related_pin_transition; variable_2 : constrained_pin_transition; index_1 (\"0.009, 0.227\"); index_2 (\"0.009, 0.227\"); }}",
         f"  power_lut_template({T}_e) {{ variable_1 : input_transition_time; index_1 (\"0.009, 0.227\"); }}",
         f"  cell({T}) {{", f"    area : {area:.3f};", "    interface_timing : true;",
         f"    cell_leakage_power : {leak:.3f};",
         "    pin(clk) { direction : input; capacitance : 0.025; clock : true;",
         f"      internal_power() {{ rise_power({T}_e) {{ values (\"{e:.3f}, {e:.3f}\"); }} fall_power({T}_e) {{ values (\"{e:.3f}, {e:.3f}\"); }} }} }}"]

    def setup_hold(related="clk"):
        c = lambda kind: (f"      timing() {{ related_pin : {related}; timing_type : {kind}; "
                          f"rise_constraint({T}_c) {{ values (\"0.050, 0.050\", \"0.050, 0.050\"); }} "
                          f"fall_constraint({T}_c) {{ values (\"0.050, 0.050\", \"0.050, 0.050\"); }} }}")
        return [c("setup_rising"), c("hold_rising")]

    def inpin(p):
        L.extend([f"    pin({p}) {{ direction : input; capacitance : 0.005;"] + setup_hold() + ["    }"])

    def bus_in(b, n):
        for i in range(n):
            inpin(f"{b}[{i}]")
    inpin("we")
    bus_in("waddr", a)
    bus_in("wdata", bits)
    for k, p in enumerate(ports):
        if p == "s":
            bus_in(f"raddr{k}", a)
            inpin(f"re{k}")
            arc = ('related_pin : "clk"; timing_type : rising_edge; timing_sense : non_unate;')
        else:
            for i in range(a):
                L.append(f"    pin(raddr{k}[{i}]) {{ direction : input; capacitance : 0.005; }}")
            arc = (f'related_pin : "{" ".join(f"raddr{k}[{i}]" for i in range(a))}"; '
                   "timing_type : combinational; timing_sense : non_unate;")
        for i in range(bits):
            L.append(f"    pin(rdata{k}[{i}]) {{ direction : output; max_capacitance : 0.500; timing() {{ {arc} "
                     f"cell_rise({T}_d) {{ values (\"{rd:.3f}, {rd + 0.05:.3f}\", \"{rd:.3f}, {rd + 0.05:.3f}\"); }} "
                     f"cell_fall({T}_d) {{ values (\"{rd:.3f}, {rd + 0.05:.3f}\", \"{rd:.3f}, {rd + 0.05:.3f}\"); }} "
                     f"rise_transition({T}_s) {{ values (\"0.009, 0.227\"); }} fall_transition({T}_s) {{ values (\"0.009, 0.227\"); }} }} }}")
    L.extend(["  }", "}", ""])
    return "\n".join(L)


def stub(name, words, bits, ports):
    a = max(1, math.ceil(math.log2(words)))
    P = [f"input wire clk", "input wire we", f"input wire [{a - 1}:0] waddr", f"input wire [{bits - 1}:0] wdata"]
    for k, p in enumerate(ports):
        P += [f"input wire [{a - 1}:0] raddr{k}", f"output wire [{bits - 1}:0] rdata{k}"] + ([f"input wire re{k}"] if p == "s" else [])
    return f"(* blackbox *)\nmodule {name} (\n    " + ",\n    ".join(P) + "\n);\nendmodule\n"


def sim(name, words, bits, ports):
    """Behaviour of the block, for simulating the mapped netlist."""
    a = max(1, math.ceil(math.log2(words)))
    P = [f"input wire clk", "input wire we", f"input wire [{a - 1}:0] waddr", f"input wire [{bits - 1}:0] wdata"]
    body = [f"    reg [{bits - 1}:0] mem [0:{words - 1}];", "    always @(posedge clk) if (we) mem[waddr] <= wdata;"]
    for k, p in enumerate(ports):
        if p == "s":
            P += [f"input wire [{a - 1}:0] raddr{k}", f"output reg [{bits - 1}:0] rdata{k}", f"input wire re{k}"]
            body.append(f"    always @(posedge clk) if (re{k}) rdata{k} <= mem[raddr{k}];")
        else:
            P += [f"input wire [{a - 1}:0] raddr{k}", f"output wire [{bits - 1}:0] rdata{k}"]
            body.append(f"    assign rdata{k} = mem[raddr{k}];")
    return f"module {name} (\n    " + ",\n    ".join(P) + "\n);\n" + "\n".join(body) + "\nendmodule\n"


def main():
    out, name, words, bits, ports = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), sys.argv[5]
    os.makedirs(out, exist_ok=True)
    open(os.path.join(out, name + ".lef"), "w").write(lef(name, words, bits, ports))
    open(os.path.join(out, name + ".lib"), "w").write(lib(name, words, bits, ports))
    open(os.path.join(out, name + ".v"), "w").write(stub(name, words, bits, ports))
    open(os.path.join(out, name + "_sim.v"), "w").write(sim(name, words, bits, ports))
    w, h, _, area = geometry(words, bits, ports)
    print(f"{name}: {words} x {bits}, ports {ports}: {w:.1f} x {h:.1f} um ({area / 1e6:.4f} mm^2)")


if __name__ == "__main__":
    main()

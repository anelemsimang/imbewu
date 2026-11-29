# Power of a finished layout from measured switching (the power model, W4):
# the placed and routed design with its extracted wires, as in
# tools/w2_corner.tcl, but the switching of every wire comes from a gate-level
# simulation (a VCD from tests/tb_blk_gate.v) instead of an assumed rate.
# Called by tools/power_measure.sh. Env: PLATFORM OUT PERIOD VCD SCOPE RPT
set P   $::env(PLATFORM)
set OUT $::env(OUT)
source tools/w2_pdk.tcl
w2_read_tech $P $W2_TYP
read_db $OUT/final.odb
read_sdc $OUT/groute.sdc
set_propagated_clock [all_clocks]
read_spef $OUT/final.spef
# this OpenROAD has the older form of read_vcd
sta::read_vcd_activities $::env(VCD) $::env(SCOPE)
report_power -digits 4 > $::env(RPT)

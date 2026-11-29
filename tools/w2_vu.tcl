# OpenROAD layout of the vector unit built from 32 finished lanes (D-033),
# called by tools/w2_vu.sh. Steps as tools/w2_engine.tcl:
#   left:   the vector memory (256 words of 1024 bits, read in the same tick)
#           with the program memory above it
#   right:  the 32 lanes, 4 rows of 8, pins on their bottom edges; the
#           channels under each row carry the lanes' inputs and results
#   the rest (registers, sum and max trees, sequencer) placed in the gaps
# Timing: one 1.2 ns clock; an instruction's inputs hold for MC = 5 ticks
# (vu_v2.v), so every path that starts at what an instruction reads (the
# vector registers, the constants, the program memory's output) has 5 ticks.
# The lane max tree has MCR = 20; the lane sum's 16 adders are used in 5
# passes of SPT = 4 ticks, so every path through them has 4 (their inputs
# and partial sums change only between passes). The sequencer's own paths (tick counter, "last tick") have one.
set P      $::env(PLATFORM)
set OUT    $::env(OUT)
set PERIOD $::env(PERIOD)
set MC     [expr {[info exists ::env(MC)] ? $::env(MC) : 5}]
set MCR    [expr {[info exists ::env(MCR)] ? $::env(MCR) : 20}]
set SPT    [expr {[info exists ::env(SPT)] ? $::env(SPT) : 4}]
source tools/w2_pdk.tcl
source tools/w2_reports.tcl
set_thread_count [exec nproc]

w2_read_tech $P $W2_TYP
read_verilog $OUT/synth.v
link_design vu_v2

proc vu_constraints {clkname} {
  global PERIOD W2_TU W2_UNC W2_DRIVER W2_LOAD MC MCR SPT
  set ins [delete_from_list [all_inputs] [get_ports clk]]
  set_input_delay  [expr 0.2 * $PERIOD * $W2_TU] -clock $clkname $ins
  set_output_delay [expr 0.2 * $PERIOD * $W2_TU] -clock $clkname [all_outputs]
  set_driving_cell -lib_cell [lindex $W2_DRIVER 0] -pin [lindex $W2_DRIVER 1] $ins
  set_load $W2_LOAD [all_outputs]
  set_false_path -from [get_ports rst]
  # what an instruction reads: the start points behind the lanes' inputs
  # (all of each lane's inputs: a name pattern over the pins misses some)
  set lp [get_pins -of_objects [get_cells lane*] -filter "direction == input"]
  set sp [get_fanin -to $lp -startpoints_only -only_cells -flat]
  set_multicycle_path -setup $MC -from $sp
  set_multicycle_path -hold [expr {$MC - 1}] -from $sp
  # through the trees across the lanes (lane sum, lane max): MCR ticks
  # (the layout tool flattens the parts: every tree path passes through a
  # cell of the last level's adder or comparator, lev[5].node[0] for 32 lanes)
  set lv [expr {int(log(32) / log(2) + 0.5)}]
  set tp [get_pins -of_objects [get_cells "lev?${lv}?.node?0?.u_?/*"] -filter "direction == output"]
  set_multicycle_path -setup $MCR -from $sp -through $tp
  set_multicycle_path -hold [expr {$MCR - 1}] -from $sp -through $tp
  puts "Tree pins with $MCR ticks: [llength $tp]"
  # the lane sum's adders: SPT ticks for every path through them, from what
  # an instruction reads and from the partial sums and pass counter (the
  # adders' other start points, which change only between passes)
  set sin [get_pins -of_objects [get_cells "sadd*/*"] -filter "direction == input"]
  set sall [get_fanin -to $sin -startpoints_only -only_cells -flat]
  set sacc [list]
  foreach c $sall { if {[lsearch -exact $sp $c] < 0} { lappend sacc $c } }
  set_multicycle_path -setup $SPT -from $sp -through $sin
  set_multicycle_path -hold [expr {$SPT - 1}] -from $sp -through $sin
  set_multicycle_path -setup $SPT -from $sacc
  set_multicycle_path -hold [expr {$SPT - 1}] -from $sacc
  puts "Lane-sum adder pins with $SPT ticks: [llength $sin]; partial-sum start points: [llength $sacc]"
  return [llength $sp]
}

create_clock -name clk -period [expr $PERIOD * $W2_TU] [get_ports clk]
set_clock_uncertainty [expr $W2_UNC * $W2_TU] [get_clocks clk]
puts "Start points with $MC ticks: [vu_constraints clk]"
write_sdc $OUT/constraints.sdc

# Floorplan. Origins on the M7 (x, 0.064 um) and M4 (y, 0.048 um) grids.
proc um {m} { return [ord::dbu_to_microns $m] }
proc g {v s} { return [expr {ceil($v / $s) * $s}] }
set ln  [[ord::get_db] findMaster vu_lane]
set LW  [um [$ln getWidth]]; set LH [um [$ln getHeight]]
set vm  [[ord::get_db] findMaster imb_rf_256x1024_aa]
set VW  [um [$vm getWidth]]; set VH [um [$vm getHeight]]
set im  [[ord::get_db] findMaster imb_sram_1024x32]
set IW  [um [$im getWidth]]; set IH [um [$im getHeight]]
set M   10.24                                   ;# die edge margin
set GX  [expr {[info exists ::env(GX)] ? $::env(GX) : 10.0}]   ;# gap between lane columns
set GY  [expr {[info exists ::env(GY)] ? $::env(GY) : 20.0}]   ;# channel under each lane row
set NCOL 8; set NROW 4
set PX  [g [expr {$LW + $GX}] 0.064]
set PY  [g [expr {$LH + $GY}] 0.048]
set X0  [g [expr {$M + $VW + 20.0}] 0.064]       ;# first lane column
set W   [g [expr {$X0 + $NCOL * $PX + $M}] 0.064]
set H   [g [expr {max($NROW * $PY + 2 * $M, $VH + $IH + 3 * $M)}] 0.048]
initialize_floorplan -site $W2_SITE -die_area [list 0 0 $W $H] -core_area [list 0 0 $W $H]
source $W2_TRACKS
puts [format "VU floorplan: lanes %.1f x %.1f um at pitch %.1f x %.1f; die %.1f x %.1f um (%.3f mm^2)" \
        $LW $LH $PX $PY $W $H [expr {$W * $H / 1e6}]]

proc fix {inst x y} {
  $inst setOrigin [ord::microns_to_dbu $x] [ord::microns_to_dbu $y]
  $inst setOrient R0
  $inst setPlacementStatus FIRM
}
set nl 0
foreach inst [[ord::get_db_block] getInsts] {
  set mn [[$inst getMaster] getName]
  if {$mn eq "vu_lane"} {
    if {![regexp {lane\\?\[(\d+)\\?\]} [$inst getName] -> k]} { error "lane name: [$inst getName]" }
    set r [expr {$k / $NCOL}]; set c [expr {$k % $NCOL}]
    fix $inst [expr {$X0 + $c * $PX}] [g [expr {$H - $M - ($r + 1) * $PY + $GY}] 0.048]
    incr nl
  } elseif {$mn eq "imb_rf_256x1024_aa"} {
    fix $inst $M [g $M 0.048]
  } elseif {$mn eq "imb_sram_1024x32"} {
    fix $inst $M [g [expr {$H - $M - $IH}] 0.048]
  }
}
puts "Lanes placed: $nl"
cut_rows -halo_width_x 1.0 -halo_width_y 1.0

place_pins -hor_layers [lindex $W2_PIN_LAYERS 0] -ver_layers [lindex $W2_PIN_LAYERS 1]
w2_taps 1.0

# Power grid for the unit's own cells (the parts carry their own; joining
# them is the same open item as the engine's, docs/RESULTS.md)
w2_power_nets
global_connect
define_pdn_grid -name top -voltage_domains {CORE}
add_pdn_stripe -grid top -layer M1 -width 0.018 -pitch 0.54 -offset 0 -followpins
add_pdn_stripe -grid top -layer M2 -width 0.018 -pitch 0.54 -offset 0 -followpins
add_pdn_connect -grid top -layers {M1 M2}
pdngen

source $P/setRC.tcl
set_dont_use $W2_DONT_USE

set DENS [expr {[info exists ::env(DENSITY)] ? $::env(DENSITY) : 0.6}]
global_placement -density $DENS -pad_left 1 -pad_right 1
estimate_parasitics -placement
repair_design
detailed_placement
write_db $OUT/place.odb

clock_tree_synthesis -root_buf $W2_CTS_ROOT -buf_list $W2_CTS_BUFS -sink_clustering_enable
set_propagated_clock [all_clocks]
estimate_parasitics -placement
repair_clock_nets
detailed_placement
estimate_parasitics -placement
report_checks -path_delay max -group_count 5 -fields {fanout cap slew} > $OUT/cts_setup.rpt
repair_timing -setup -hold -hold_margin [expr $W2_HOLDM * $W2_TU]
detailed_placement
check_placement -verbose

set_global_routing_layer_adjustment $W2_SIG_LAYERS $W2_LAYER_ADJ
set_routing_layers -signal $W2_SIG_LAYERS -clock $W2_CLK_LAYERS
global_route -congestion_report_file $OUT/congestion.rpt -allow_congestion
estimate_parasitics -global_routing
repair_timing -setup -hold -hold_margin [expr $W2_HOLDM * $W2_TU]
global_route -allow_congestion -congestion_report_file $OUT/congestion2.rpt
estimate_parasitics -global_routing

write_db $OUT/groute.odb
write_sdc $OUT/groute.sdc
w2_reports $OUT groute $PERIOD

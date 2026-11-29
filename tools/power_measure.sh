#!/bin/bash
# Measured power of the engine's laid-out block on real data (the power model, W4).
#
# Plain language: a chip's power depends on how often its wires switch. The
# layout reports so far assumed 20% of input wires switch every tick. This
# measures the switching instead:
#   1. real numbers from Qwen2.5-0.5B (layer 12) become engine jobs
#      (tools/power_vectors.py), plus random numbers for comparison;
#   2. the 32x32 engine design runs them, checking every answer, and records
#      everything going into and out of three of its 64 blocks: rows 0, 15
#      and 31 (tests/tb_systolic_v4.v -DBLKDUMP);
#   3. each recording is replayed on the block's actual gates from the
#      finished layout (build/layout/blk16s_asap7_p075/final.v, with cell
#      models made from the cell libraries), which must give the same
#      outputs, and the switching of every wire is saved (tests/tb_blk_gate.v);
#   4. OpenROAD turns that switching, with the extracted wires, into power
#      (tools/power_report.tcl);
#   5. a block with nothing to do (its clock still running) is measured too.
# Results: results/power_blocks.md and .json (tools/power_summary.py).
# Time: about 45 minutes on 4 cores; the steps fit in 15 GB.
# Needs: iverilog, yosys, /opt/eda/bin/openroad, and for step 1 the first
# time: transformers, datasets (downloads the model, about 1 GB).
set -e
cd "$(dirname "$0")/.."
B=build/power; BLK=build/layout/blk16s_asap7_p075
OPENROAD=${OPENROAD:-/opt/eda/bin/openroad}
SETS="qwen_fp8 qwen_fp4 random"
mkdir -p $B/rtl $B/rpt

# 1. real data and jobs
[ -f $B/qwen_l12.npz ] || python3 tools/power_vectors.py --capture
python3 tools/power_vectors.py $B/vec 2

# 2. engine runs, recording three blocks
iverilog -g2012 -DGRID_N=32 -DV5 -DGROUP=16 -DDRAIN -DBLKDUMP -o $B/rtl/tb \
  rtl/mx_mul.v rtl/fp32_add_fx.v rtl/pe_v5.v rtl/systolic_v5.v tests/tb_systolic_v4.v
for s in $SETS; do
  vvp -n $B/rtl/tb +PRE=$B/vec/$s +BLKDUMP=$B/rtl/$s > $B/rtl/$s.log &
done
wait
for s in $SETS; do grep -E "errors" $B/rtl/$s.log; grep -q '^PASS' $B/rtl/$s.log; done

# 3. cell models and the gate-level replay
for f in build/pdk/asap7/lib/NLDM/*TT*; do
  case $f in *.gz) zcat $f;; *) cat $f;; esac > $B/$(basename ${f%.gz})
done
yosys -q -p "read_liberty -ignore_miss_func $B/asap7sc7p5t_*_TT_*.lib; write_verilog -noattr $B/cells_tt.v"
for c in DECAPx10 DECAPx1 DECAPx2 DECAPx4 DECAPx6 FILLER FILLERxp5 TAPCELL; do
  echo "module ${c}_ASAP7_75t_R(); endmodule"          # no logic: filler and decoupling
done > $B/phys_cells.v
iverilog -g2012 -o $B/tb_gate tests/tb_blk_gate.v $BLK/final.v $B/cells_tt.v $B/phys_cells.v

power() {   # VCD -> report
  PDK=asap7 PLATFORM=build/pdk/asap7 OUT=$BLK VCD=$1 SCOPE=tb_blk_gate/dut RPT=$2 \
    $OPENROAD -exit -no_init tools/power_report.tcl > $2.log 2>&1
  rm -f $1
}
run() {     # set row: check the whole recording, then measure the steady part
  local s=$1 r=$2 in=$B/rtl/${1}_r${2}_in0.hex out=$B/rtl/${1}_r${2}_out.hex
  # before the engine's reset reaches every register, some recorded inputs
  # are unknown; real wires are 0 or 1, so they are replayed as 0 (otherwise
  # the gates keep the unknown in registers that are never reset)
  tr 'xX' '00' < $B/rtl/${1}_r${2}_in.hex > $in
  local n=$(wc -l < $in) nb=$((16#$(head -1 $B/vec/${1}_meta.hex)))
  vvp -n $B/tb_gate +IN=$in +OUT=$out +TICKS=$n > $B/rpt/${s}_r${r}.check 2>&1
  vvp -n $B/tb_gate +IN=$in +OUT=$out +TICKS=$((nb + 4)) +FROM=100 +VCD=$B/${s}_r$r.vcd > /dev/null 2>&1
  power $B/${s}_r$r.vcd $B/rpt/${s}_r$r.rpt
}
# two at a time: each report needs about 3 GB
for s in $SETS; do
  for r in 0 15 31; do run $s $r & [ $(jobs -r | wc -l) -ge 2 ] && wait -n; done
done
wait
# 5. idle: the row-15 block after the engine has finished, 400 ticks
in=$B/rtl/qwen_fp8_r15_in0.hex
vvp -n $B/tb_gate +IN=$in +OUT=${in/_in0/_out} +TICKS=$(wc -l < $in) +IDLE=400 +VCD=$B/idle.vcd > /dev/null 2>&1
power $B/idle.vcd $B/rpt/idle_r15.rpt
grep -h "gate netlist" $B/rpt/*.check
! grep -l FAIL $B/rpt/*.check
python3 tools/power_summary.py

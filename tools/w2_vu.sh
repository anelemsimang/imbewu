#!/bin/bash
# Layout of the vector unit (vu_v2.v, D-033) on ASAP7: 32 copies of the
# finished lane (vu_lane: tools/w2_layout.sh with TOP=vu_lane, made reusable
# by tools/w2_abstract.sh), its memories as stand-in memory blocks
# (tools/w2_mem.py, tools/w2_memmap.v), and its own logic (program,
# registers, the trees that add or compare across lanes) in the kit's gates.
# Synthesised with its hierarchy kept and standard adders (flattened, it
# needs more than 15 GB, as the tile did).
# MC = 5: each instruction takes 5 ticks, so the lane has 5 ticks (6 ns
# at 1.2 ns; 4 ticks were 0.48 ns short in the first placement) from the
# registers to the registers; MCR = 20 for a lane max; a lane sum
# uses 16 adders in 5 passes of SPT = 6 ticks (one pass: reading the
# registers 1.7 ns plus an addition 4.1 ns; 4 ticks were 1.1 ns short) (the 31-adder tree it
# replaced was 3/4 of the unit's cells, and its routing needed more than
# 15 GB).
export MC=${MC:-5} MCR=${MCR:-20} SPT=${SPT:-6}
# Usage: [STAGE=synth|place|route|all] tools/w2_vu.sh LANE_LABEL [PERIOD] [LABEL]
set -e
STAGE=${STAGE:-all}
export PDK=asap7
LANE=$1; PERIOD=${2:-1.2}; LABEL=${3:-vu32_asap7_p${PERIOD/./}}
OPENROAD=${OPENROAD:-/opt/eda/bin/openroad}
P=build/pdk/$PDK
OUT=build/layout/$LABEL; mkdir -p $OUT
MEM=$OUT/mem
LIB=$P/lib/merged_TT.lib; SLIB=$P/lib/synth_TT.lib
TIE="-hicell TIEHIx1_ASAP7_75t_R H -locell TIELOx1_ASAP7_75t_R L"; BUF="BUFx2_ASAP7_75t_R A Y"
L=build/layout/$LANE
for f in abstract.lef model_TT.lib model_SS.lib model_FF.lib; do
  [ -s $L/$f ] || { echo "missing $L/$f: run tools/w2_abstract.sh $LANE"; exit 1; }
done
MEMS="imb_sram_1024x32:1024:32:s imb_rf_256x1024_aa:256:1024:aa imb_rf_256x1024_as:256:1024:as"
for m in $MEMS; do python3 tools/w2_mem.py $MEM ${m//:/ } > /dev/null; done
export MACROS=$L

if [ $STAGE = synth ] || [ $STAGE = all ] || [ $STAGE = place ]; then
STUBS=$(echo $(ls $MEM/imb_*.v | grep -v _sim.v))
yosys -p "read_verilog -I rtl $STUBS rtl/fp32_add_fx.v rtl/fp32_ops.v rtl/vu_v2.v; \
  chparam -set L 32 -set MC ${MC:-5} -set MCR ${MCR:-20} -set SPT ${SPT:-6} vu_v2; hierarchy -top vu_v2; rename -top vu_v2; blackbox vu_lane; \
  synth -top vu_v2 -noshare -run :fine; \
  techmap -autoproc -map tools/w2_memmap.v t:\$mem_v2; \
  tee -o $OUT/mems_left.txt select -count t:\$mem_v2; \
  synth -top vu_v2 -run fine:; \
  dfflibmap -liberty $SLIB; abc -liberty $SLIB -script tools/w2_abc.script; \
  setundef -zero; splitnets; opt_clean -purge; hilomap -singleton $TIE; \
  insbuf -buf $BUF; opt_clean; \
  tee -o $OUT/synth_stat.txt stat -top vu_v2 -liberty $LIB; \
  write_verilog -noattr -noexpr -nohex -nodec $OUT/synth.v" > $OUT/synth.log 2>&1 \
  || { tail -20 $OUT/synth.log; exit 1; }
echo "lanes: $(grep -c '^  vu_lane ' $OUT/synth.v); memory blocks: $(grep -cE '^  imb_(sram|rf)_' $OUT/synth.v)"
grep -E "Chip area|Number of cells" $OUT/synth_stat.txt | tail -2
fi

# The lanes fill M1-M7 with their own wiring: the unit wires over them on
# M8/M9 too, with the simplified lane outline (as the engine, w2_engine.sh)
export W2_SIG_LAYERS=M2-M9 W2_CLK_LAYERS=M4-M9
# M6/M7: the whole lane blocked (its only pins there are power stripes):
# the first full routing stalled at 7,500 conflicts, most of them on M6 in
# the gaps between the lane's edge wire pieces
python3 tools/w2_simple_lef.py $L/abstract.lef $L/abstract_simple.lef 2.0 M1,M2,M3,M4,M5,M6,M7 M6,M7
export MACRO_LEF=abstract_simple.lef
export MEMS="$(for m in $MEMS; do echo $MEM/${m%%:*}; done)"
if [ $STAGE = all ] || [ $STAGE = place ]; then
PERIOD=$PERIOD PLATFORM=$P OUT=$OUT $OPENROAD -exit -no_init tools/w2_vu.tcl > $OUT/place.log 2>&1 \
  || { tail -30 $OUT/place.log; exit 1; }
cat $OUT/groute_summary.txt
fi
if [ $STAGE = all ] || [ $STAGE = route ]; then
PERIOD=$PERIOD PLATFORM=$P OUT=$OUT $OPENROAD -exit -no_init tools/w2_route.tcl > $OUT/route.log 2>&1 \
  || { tail -30 $OUT/route.log; exit 1; }
cat $OUT/final_summary.txt
fi

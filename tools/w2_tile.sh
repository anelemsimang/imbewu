#!/bin/bash
# Layout of one chip tile (D-033) on ASAP7: chip_tile.v at N = 32 with the
# laid-out 32x32 engine as a finished part (tools/w2_engine.sh, made
# reusable by tools/w2_abstract.sh), the tile's memories as stand-in memory
# blocks (tools/w2_mem.py, mapped by tools/w2_memmap.v), and everything
# else (vector unit, data mover, MX converter, network interface, two
# routers) synthesised into the kit's gates.
# Usage: [STAGE=synth|...] tools/w2_tile.sh ENGINE_LABEL [PERIOD] [LABEL]
#   ENGINE_LABEL: the engine's layout folder (e.g. eng32t_asap7_p11)
set -e
STAGE=${STAGE:-synth}
export PDK=asap7
ENG=$1; PERIOD=${2:-1.2}; LABEL=${3:-tile32_asap7_p${PERIOD/./}}
P=build/pdk/$PDK
OUT=build/layout/$LABEL; mkdir -p $OUT
MEM=$OUT/mem
LIB=$P/lib/merged_TT.lib; SLIB=$P/lib/synth_TT.lib
TIE="-hicell TIEHIx1_ASAP7_75t_R H -locell TIELOx1_ASAP7_75t_R L"; BUF="BUFx2_ASAP7_75t_R A Y"

# the tile's memory blocks: name, words, bits, read ports (s: a tick later,
# a: the same tick)
MEMS="imb_sram_1024x1024:1024:1024:s imb_sram_1024x256:1024:256:s imb_sram_1088x256:1088:256:s
      imb_sram_128x256:128:256:s imb_sram_64x256:64:256:s imb_sram_1024x32:1024:32:s
      imb_rf_64x256_a:64:256:a imb_rf_256x1024_aa:256:1024:aa imb_rf_256x1024_as:256:1024:as"
for m in $MEMS; do python3 tools/w2_mem.py $MEM ${m//:/ } > /dev/null; done

# KS=1: fast (Kogge-Stone) adders as in the engine; mapping them all at once
# needs more than 15 GB for the whole tile, so by default the tile uses the
# standard adders
[ "${KS:-0}" = 1 ] && KS="techmap -autoproc -map tools/w2_kogge_stone.v -map +/techmap.v;" || KS=""
# The tile is synthesised with its hierarchy kept: each distinct part (one
# vector-unit lane, one router, ...) is mapped once however many copies
# there are. Flattened, the mapping needs more than 15 GB. OpenROAD joins
# the parts when it reads the netlist.
if [ $STAGE = synth ]; then
cat > $OUT/bb_engine.v <<'EOF'
// the laid-out engine (D-031), a finished part for the tile's synthesis
(* blackbox *)
module systolic_v5 #(parameter N = 4, parameter G = 16, parameter DRAIN = 0) (
    input wire clk, input wire rst, input wire in_valid, input wire in_blk_last, input wire in_job_last,
    input wire [1:0] in_fa, input wire [1:0] in_fb, input wire in_ph,
    input wire [N*8-1:0] a_col, input wire [N*8-1:0] b_row, input wire [N*8-1:0] in_a_scale,
    input wire [N*8-1:0] in_b_scale,
    output wire out_valid, output wire [$clog2(N):0] out_row_idx, output wire [N*32-1:0] out_row);
endmodule
EOF
RTL="rtl/fp32_add_fx.v rtl/matmul_unit.v rtl/sram.v rtl/fp32_ops.v rtl/vu_v2.v rtl/mx_quant.v rtl/tile_v4.v
     rtl/tile_ni.v rtl/noc_router.v rtl/noc_router_vc.v rtl/node_routers.v rtl/chip_tile.v"
RTL=$(echo $RTL)            # one line: yosys ends a command at a line break
STUBS=$(ls $MEM/imb_*.v | grep -v _sim.v)      # the blocks as black boxes
STUBS=$(echo $STUBS)
yosys -p "read_verilog -I rtl $OUT/bb_engine.v $STUBS $RTL; \
  chparam -set N 32 -set SAW 9 -set DRAIN 1 chip_tile; hierarchy -top chip_tile; \
  synth -top chip_tile -noshare -run :fine; \
  techmap -autoproc -map tools/w2_memmap.v t:\$mem_v2; \
  tee -o $OUT/mems_left.txt select -count t:\$mem_v2; \
  $KS \
  synth -top chip_tile -run fine:; \
  tee -q -o $OUT/pre_map_stat.txt stat; write_rtlil $OUT/pre_map.il; \
  dfflibmap -liberty $SLIB; abc -liberty $SLIB -script tools/w2_abc.script; \
  setundef -zero; splitnets; opt_clean -purge; hilomap -singleton $TIE; \
  insbuf -buf $BUF; opt_clean; \
  tee -o $OUT/synth_stat.txt stat -top chip_tile -liberty $LIB; \
  write_verilog -noattr -noexpr -nohex -nodec $OUT/synth_raw.v" > $OUT/synth.log 2>&1 \
  || { tail -20 $OUT/synth.log; exit 1; }
# the engine's module name as its layout knows it
sed 's/\\$paramod\\systolic_v5\\[^ ]*/systolic_v5/' $OUT/synth_raw.v > $OUT/synth.v
echo "memory blocks: $(grep -cE '^  imb_(sram|rf)_' $OUT/synth.v); engines: $(grep -c '^  systolic_v5 ' $OUT/synth.v)"
grep -E "Chip area|Number of cells" $OUT/synth_stat.txt | tail -2
fi

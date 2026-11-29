#!/bin/sh
# The chip tile (D-033): tiles and HBM controllers in a grid, joined only by
# their edge links; a host loads and starts every tile over the network.
# Three jobs (vector-unit programs SiLU, RMSNorm with its data words,
# softmax; middle formats FP8, FP4, INT8), each run by all 8 tiles of a 4x4
# grid at once; every intermediate and final word of every tile checked.
# CHIPTILE / TILENI replace rtl/chip_tile.v / rtl/tile_ni.v (planted bugs).
set -e
OUT=${OUT:-build/chip}; mkdir -p $OUT
RTL="rtl/mx_mul.v rtl/fp32_add_fx.v rtl/pe_v5.v rtl/systolic_v5.v rtl/matmul_unit.v rtl/sram.v
  rtl/fp32_ops.v rtl/vu_v2.v rtl/mx_quant.v rtl/tile_v4.v ${TILENI:-rtl/tile_ni.v} rtl/noc_router.v
  rtl/noc_router_vc.v rtl/node_routers.v ${CHIPTILE:-rtl/chip_tile.v} rtl/hbm_ctrl.v rtl/mc_node.v
  rtl/chip_mc.v tests/hbm_dram_model.v tests/tb_chip.v"
iverilog -g2012 -I rtl -DGRID_N=4 -o $OUT/tb4 $RTL 2> /dev/null
for job in "silu mxfp8 3" "rmsnorm mxfp4 5" "softmax mxint8 5"; do
  set -- $job
  pre=$OUT/n4_$1_$2
  [ -f ${pre}_meta.hex ] || python3 tools/gen_tile_v4_vectors.py 4 $1 $2 $pre $3 2 > /dev/null
  vvp -n $OUT/tb4 +PRE=$pre > $pre.log 2>&1 &
done
wait
for job in silu_mxfp8 rmsnorm_mxfp4 softmax_mxint8; do
  echo "[$job] $(grep '^CHIP' $OUT/n4_$job.log | tr '\n' ' ')"
  grep -q '^PASS' $OUT/n4_$job.log || { grep -E 'MISMATCH|TIMEOUT' $OUT/n4_$job.log; echo "FAIL: $job"; exit 1; }
done
echo "chip: all PASS"

#!/bin/bash
# On-chip network tests (rtl/noc_router.v, rtl/noc_router_vc.v, rtl/noc_mesh.v):
# random traffic on several grid sizes and patterns, every flit checked
# (tests/tb_noc.v). One-lane network, then the two-lane one (D-032) with
# both lanes mixed everywhere (LANES=2) and the inward rule (LANES=1).
# NOC=<file> replaces the one-lane router, NOCVC=<file> the two-lane one
# (used by formal/mutants.sh).
OUT=${OUT:-build/noc}; mkdir -p $OUT
R=${NOC:-rtl/noc_router.v}
RV=${NOCVC:-rtl/noc_router_vc.v}
fail=0
run() {   # binary, plusargs
  log=$(vvp -n $1 $2)
  echo "$log" | grep '^NOC'
  echo "$log" | grep -q '^PASS' || { echo "$log" | grep ERROR | head -3; fail=1; }
}
for g in "4 4" "8 8" "3 5"; do
  set -- $g
  iverilog -g2012 -DMX=$1 -DMY=$2 -o $OUT/tb_$1x$2 $R $RV rtl/noc_mesh.v tests/tb_noc.v || exit 1
  iverilog -g2012 -DMX=$1 -DMY=$2 -DVC=2 -o $OUT/tbv_$1x$2 $R $RV rtl/noc_mesh.v tests/tb_noc.v || exit 1
  for pat in 0 1 2 3; do
    [ $pat = 1 ] && [ $1 != $2 ] && continue
    for rate in 10 35; do
      [ $pat != 3 ] && run $OUT/tb_$1x$2 "+PAT=$pat +RATE=$rate +SEED=$((rate + pat)) +CYC=1500"
      run $OUT/tbv_$1x$2 "+LANES=2 +PAT=$pat +RATE=$rate +SEED=$((rate + pat + 7)) +CYC=1500"
    done
  done
  # saturation: memory answers from every edge, inward rule, and both lanes mixed
  run $OUT/tbv_$1x$2 "+LANES=1 +PAT=3 +RATE=100 +SEED=3 +CYC=1500"
  run $OUT/tbv_$1x$2 "+LANES=2 +PAT=0 +RATE=100 +SEED=4 +CYC=1500"
done
[ $fail = 0 ] && echo PASS || { echo FAIL; exit 1; }

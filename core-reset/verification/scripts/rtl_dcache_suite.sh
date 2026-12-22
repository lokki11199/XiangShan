#!/bin/bash
# The run set of the RTL DCache test (TESTPLAN section 6.3), on the elaboration of scripts/run_rtl_dcache.sh elab.
#
#   scripts/rtl_dcache_suite.sh <outdir> [design] [mutants]      (both by default)
#     design   FULL and KEEP x (D1..D16 x seeds 1-3, R x seeds 1-10) with the RTL controller          116 runs
#              and the controller model without a mutant: D8 D12 D14 R, seed 1                            8 runs
#     mutants  the controller model with one mutant, seeds 1-3, FULL and KEEP (LATE_FREEZE: KEEP)        63 runs
#   <outdir>/design.txt, <outdir>/mutants.txt: one line per run (format of run_rtl_dcache.sh), in a fixed order.
# One Verilator build at a time; at most JOBS (3) simulations in parallel. The build of a mutant is removed right
# after its runs, the two base builds stay.
cd "$(dirname "$0")/.." || exit 2
[ -n "$1" ] || { sed -n '2,11p' "$0"; exit 2; }
OUT=$1; shift
WHAT=${*:-design mutants}
export VJ=${VJ:-2}
. scripts/lib.sh
R=scripts/run_rtl_dcache.sh
mkdir -p "$OUT"
TMP=$(mktemp -d "$OUT/tmp.XXXXXX") || exit 2
trap 'rm -rf "$TMP"' EXIT
n=0
run() {                        # CFG CASE SEED [DEFINES]: one run in the pool, its line in $TMP/<number>
  n=$((n+1)); local f; f=$TMP/$(printf '%05d' $n)
  pool; "$R" "$@" > "$f" 2>&1 &
}
collect() { cat "$TMP"/* > "$1" 2>/dev/null; rm -f "$TMP"/*; }
first() {                      # CFG CASE SEED [DEFINES]: the run that builds, alone
  n=$((n+1)); "$R" "$@" > "$TMP/$(printf '%05d' $n)" 2>&1
}
DCASES="D1 D2 D3 D4 D5 D6 D7 D8 D9 D10 D11 D12 D13 D14 D15 D16"

for w in $WHAT; do
  case $w in
  design)
    for cfg in FULL KEEP; do
      first $cfg D1 1
      for s in 1 2 3; do for c in $DCASES; do [ $c = D1 ] && [ $s = 1 ] || run $cfg $c $s; done; done
      for s in $(seq 1 10); do run $cfg R $s; done
      wait
      first $cfg D8 1 CTRL_MODEL
      for c in D12 D14 R; do run $cfg $c 1 CTRL_MODEL; done
      wait
    done
    collect "$OUT/design.txt" ;;
  mutants)
    for cfg in FULL KEEP; do
      list="CTRL_MUTANT_NO_DRAIN:D8 CTRL_MUTANT_STALE_QUIET:D8 CTRL_MUTANT_LATE_HOLDB:D9 CTRL_MUTANT_NO_L1_IDLE:D15
            CTRL_MUTANT_NO_MISS_WAIT:D7 CTRL_MUTANT_NO_ISO_LEAD:D1 CTRL_MUTANT_BLOCK_DROPPED_IN_ISO:D13
            WIRE_NO_BLOCK:D13 CTRL_MUTANT_QUIESCE_WAITS_ALL:D14 CTRL_MUTANT_RELEASE_REQ_LOST:D12"
      [ $cfg = KEEP ] && list="$list CTRL_MUTANT_LATE_FREEZE:D13"
      for m in $list; do
        c=${m#*:}; m=${m%%:*}
        first $cfg $c 1 CTRL_MODEL+$m
        run $cfg $c 2 CTRL_MODEL+$m; run $cfg $c 3 CTRL_MODEL+$m
        wait
        d=build/rtl_$(echo $cfg | tr 'A-Z' 'a-z')_CTRL_MODEL+$m
        rm -rf "$d" "$d.lock" "$d.log"
      done
    done
    collect "$OUT/mutants.txt" ;;
  *) echo "unknown set $w"; exit 2 ;;
  esac
done

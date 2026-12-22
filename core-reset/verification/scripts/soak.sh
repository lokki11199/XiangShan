#!/bin/bash
# Long random run of one configuration; the summary lines of every run go to results_soak_<cfg>.log,
# scripts/coverage.py adds them up.
#   scripts/soak.sh [FULL|CFG_KEEP]     (default FULL; "" means FULL)
#   scenarios 1-3, seeds 31..130                      300 runs
#   scenarios 1-3 with +SLOW, seeds 11..40             90 runs
#   scenario 5 (in-flight triggers), seeds 21..70      50 runs
#   scenarios 6 (directed Probes), 7 (long debug holds), 8 (sequences in a row), 9 (request dropped in every state),
#   10 (stream of Probes), seeds 11..35               125 runs
# SOAK_OUT=dir: where the log goes (default: verification/).
# = 565 runs; the last line: soak <cfg> pass=N fail=N. JOBS=n simulations in parallel (default 3); the log does
# not depend on it. The blocks of the runs are collected in a new directory build/soak_<cfg>.XXXXXX (not removed).
# Do not start it while another process builds the same configuration (regress.sh builds mutants only).
cd "$(dirname "$0")/.."
. scripts/lib.sh
N=${1:-FULL}; C=$N; [ "$N" = FULL ] && C=""
build "$C" || { echo "soak $N: build failed"; exit 1; }
B=build/obj${C:+_$C}/Vcr_tb
LOG=${SOAK_OUT:-.}/results_soak_$N.log
TMP=$(mktemp -d build/soak_$N.XXXXXX) || exit 1
I=0; P=0; F=0; FILES=()
one() {  # FILE SCEN SEED [PLUSARGS]: log block; FILE.st = pass | fail
  local out
  out=$(timeout 600 $B +SCEN=$2 +SEED=$3 $4 +verilator+seed+$3 +verilator+rand+reset+2 2>&1)
  { echo "### SCEN=$2 SEED=$3 $4"
    echo "$out" | grep -E "^(config|final|txmon|probe-sb|triggers|directed|debug-hold|drain|iso:|s18:|s27:|b2b:|rel-under-probe:|start-at-accept:|req-drop:|req-pulse|storm|full:|RESULT)"; } > $1
  if echo "$out" | grep -q "^RESULT: PASS$"; then echo pass > $1.st; else echo "FAIL $N SCEN=$2 SEED=$3 $4" > $1.st; fi
}
queue() { I=$((I+1)); FILES+=("$TMP/$I"); pool; one "$TMP/$I" "$@" & }
for S in 1 2 3; do for SEED in $(seq 31 130); do queue $S $SEED; done; done
for S in 1 2 3; do for SEED in $(seq 11 40); do queue $S $SEED +SLOW; done; done
for SEED in $(seq 21 70); do queue 5 $SEED; done
for S in 6 7 8 9 10; do for SEED in $(seq 11 35); do queue $S $SEED; done; done
wait
cat "${FILES[@]}" > $LOG
for X in "${FILES[@]}"; do
  R=$(cat $X.st 2>/dev/null)
  if [ "$R" = pass ]; then P=$((P+1)); else F=$((F+1)); echo "${R:-FAIL $N: no result of run $X}"; fi
done
echo "soak $N pass=$P fail=$F"

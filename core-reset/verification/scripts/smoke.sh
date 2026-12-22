#!/bin/bash
# smoke: SCEN list x FULL, KEEP, seed 1; sequential
cd "$(dirname "$0")/.."
L=build/smoke; mkdir -p $L
ulimit -v 4000000; export VJOBS=1
for C in ${CFGS:-FULL CFG_KEEP}; do
  D=$C; [ $C = FULL ] && D=""
  for S in ${SCENS:-1 2 3 5 6 7 8 9 10}; do
    T=$(date +%s)
    timeout 900 scripts/run.sh $S ${SEED:-1} "$D" > $L/${C}_$S.log 2>&1; rc=$?
    echo "$C SCEN=$S rc=$rc sec=$(($(date +%s)-T)) $(grep -E '^RESULT' $L/${C}_$S.log | tail -1) errors=$(grep -cE 'ERROR|%Error|TIMEOUT' $L/${C}_$S.log)"
  done
done

#!/bin/bash
# Negative elaboration (TESTPLAN 8.3): N1..N5 must be rejected by the expected `require`, the same constructions with
# EnableCoreReset = false (positive controls) must be accepted. elab/CoreResetNegElab.scala is copied into
# src/main/scala/xiangshan/ for the run and removed after (kept if an identical copy was there already).
#   scripts/run_neg_elab.sh [N1 N2 N3 N4 N5]
# One line per run:  NEG CASE=<n> [CONTROL] : RESULT: PASS|FAIL <detail>
# Last line:         neg_elab: runs=.. pass=.. fail=.. mutant-runs=0 caught=0 skipped=..     exit code 0 only if all PASS.
# A case whose control does not build is not verified (skipped, a hole). Exception, N4 (FakeDCache) and N5 (no L2):
# if upstream cannot construct the configuration at all, control and negative case both rejected by the same require
# outside XSTile (for N4 it must be DCacheWrapper.scala:122), the case is PASS "not constructible upstream either":
# that shows the configuration cannot be built with EnableCoreReset, NOT that the require of XSTile works.
# Logs: core-reset/verification/build/neg_elab/.
V=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$V/../.." && pwd)
F=CoreResetNegElab.scala
DST=$ROOT/src/main/scala/xiangshan/$F
LOG=$V/build/neg_elab
mkdir -p "$LOG"
if [ -e "$DST" ]; then
  cmp -s "$DST" "$V/elab/$F" || { echo "$DST exists and differs from elab/$F: not touching it"; exit 2; }
else
  cp "$V/elab/$F" "$DST" || exit 2
  trap 'rm -f "$DST"' EXIT
  trap 'exit 130' INT TERM
fi

expected() {
  case $1 in
    N1) echo "CoreResetKeepL1 has no effect without EnableCoreReset";;
    N2) echo "EnableCoreReset is supported by XSNoCTop only";;
    N3) echo "L1 prefetch to a TileLink L3 is not supported";;
    N4|N5) echo "EnableCoreReset needs L2 and a real DCache";;
  esac
}
elab() {  # elab CASE neg|ctl [config]: prints the NEG line of the run
  local log=$LOG/$1_$2${3:+_$3}.log l
  "$V/scripts/mill_retry.sh" xiangshan.runMain xiangshan.CoreResetNegElab "$@" > "$log" 2>&1
  l=$(grep -o "NEG $1: .*" "$log" | tail -1)
  echo "${l:-NEG $1: ERROR no result line, see $log}"
}
place() {  # place LOG: File.scala:line of the require that rejected (first frame below Predef.require)
  # stdout lines may be interleaved with the stack on stderr: take the first "at" line, not the next line
  grep -a -A6 -m1 'at scala\.Predef\$\.require' "$1" | grep -E '\bat [A-Za-z]' | grep -v 'Predef' |
    head -1 | grep -o '([A-Za-z0-9_]*\.scala:[0-9]*)' | tr -d '()'
}

runs=0; pass=0; fail=0; skip=0
res() {  # res TAG PASS|FAIL detail
  runs=$((runs+1)); [ "$2" = PASS ] && pass=$((pass+1)) || fail=$((fail+1))
  echo "NEG CASE=$1 : RESULT: $2 $3"
}
for c in ${@:-N1 N2 N3 N4 N5}; do
  want=$(expected "$c")
  [ -n "$want" ] || { echo "unknown case $c"; exit 2; }
  ctl=$(elab "$c" ctl)
  if [ "$ctl" != "NEG $c: ACCEPTED" ]; then
    at=$(place "$LOG/${c}_ctl.log")
    ok=""
    case "$c:$ctl:$at" in
      "N4:NEG N4: REJECTED"*:DCacheWrapper.scala:122) ok=1;;
      "N5:NEG N5: REJECTED"*:XSTile.scala:*) ;;
      "N5:NEG N5: REJECTED"*:?*) ok=1;;
    esac
    if [ -n "$ok" ]; then
      neg=$(elab "$c" neg)
      nat=$(place "$LOG/${c}_neg.log")
      case "$neg" in
        "NEG $c: REJECTED"*) [ "$nat" = "$at" ] &&
          { res "$c" PASS "not constructible upstream either ($at); the require of XSTile is not reached"; continue; };;
      esac
      res "$c" FAIL "control rejected at $at, negative case: $neg (at ${nat:-?})"
      continue
    fi
    echo "NEG CASE=$c : RESULT: FAIL UNVERIFIABLE, the control does not build: $ctl${at:+ (at $at)}"
    skip=$((skip+1))
    continue
  fi
  res "$c CONTROL" PASS "accepted"
  neg=$(elab "$c" neg)
  case "$neg" in
    "NEG $c: REJECTED "*"$want"*) res "$c" PASS "rejected: $want";;
    *) res "$c" FAIL "expected a rejection with '$want', got: $neg";;
  esac
done
echo "neg_elab: runs=$runs pass=$pass fail=$fail mutant-runs=0 caught=0 skipped=$skip"
[ $fail = 0 ] && [ $skip = 0 ]

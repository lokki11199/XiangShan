#!/bin/bash
# BEU test (TESTPLAN 7.2): RTL of XSTile from a full XSNoCTop elaboration with the real L2Top; XSCore and the module of
# the instance l2cache of L2Top are stubs of scripts/make_stubs.py, bench tb_rtl/beu_tb.sv (B0, B5..B10).
#
#   scripts/run_beu.sh <full|keep> [TM10] [SEED]     one run, one line:
#       beu CFG=<cfg> CASE=B0..B10 SEED=<n> [MUTANT=TM10] : RESULT: PASS|FAIL <B...>
#       (for a mutant FAIL is the catch; it must be B6, else `CAUGHT ELSEWHERE`)
#   scripts/run_beu.sh all     full, keep x seeds 1 2 (4 runs) and TM10 on the same (4 mutant runs).
#       Last lines: `beu: runs=.. pass=.. fail=.. mutant-runs=.. caught=.. skipped=..` and `beu: N unexpected` (exit N).
# RTL: $TILE_RTL_BASE/noc_<cfg>/rtl (default <repo>/build/noc_<cfg>/rtl). Build: build/beu_<cfg>[_TM10]; obj/ of a
# mutant is removed after its runs. Env: VJ (Verilator -j, default 4), TILE_TIMEOUT.
cd "$(dirname "$0")/.." || exit 2
ROOT=$(cd ../.. && pwd)
. scripts/env.sh
BASE=${TILE_RTL_BASE:-$ROOT/build}

# build CFG MUTANT: the binary build/beu_<cfg>[_<mutant>]/obj/Vbeu_tb; prints the reason when it fails (3 = skipped)
build() {
  local cfg=$1 mut=$2 R B f files="" l2 XS=""
  R=$BASE/noc_$cfg/rtl
  B=build/beu_$cfg${mut:+_$mut}
  [ -d "$R" ] || { echo "RESULT: FAIL ERROR no RTL in $R (run the elaboration first)"; return 1; }
  rm -rf "$B"; mkdir -p "$B/gen" "$B/dut" "$B/inc"
  if [ -n "$mut" ]; then
    [ "$mut" = TM10 ] || { echo "SKIPPED (unknown mutant)"; return 3; }
    local src p; src=$(grep -l '^\s*module\s\+XSTile\b' "$R"/*.sv 2>/dev/null | head -1)
    [ -n "$src" ] || { echo "SKIPPED (no XSTile.sv in $R)"; return 3; }
    p=$(python3 scripts/tile_mutants.py "$mut" "$src" "$B/XSTile_$mut.sv") || { echo "${p:-SKIPPED (tile_mutants.py failed)}"; return 3; }
    echo "$p" > "$B/patch.txt"; XS="--xstile $B/XSTile_$mut.sv"
  fi
  l2=$(python3 scripts/make_stubs.py --l2-module "$R" 2> "$B/make_stubs.log") &&
    python3 scripts/make_stubs.py "$R" "$cfg" "$B/gen" --cut "XSCore,$l2" $XS > "$B/make_stubs.log" 2>&1 ||
    { echo "RESULT: FAIL ERROR make_stubs.py: $(tr '\n' ' ' < "$B/make_stubs.log")"; return 1; }
  cp "$B/gen/beu_names_$cfg.svh" "$B/inc/beu_names.svh"
  while read -r f; do
    sed '/^\/\/ ----- 8< ----- FILE "firrtl_black_box_resource_files.f"/,$d' "$f" > "$B/dut/$(basename "$f")"
    files="$files $B/dut/$(basename "$f")"
  done < "$B/gen/beu_files_$cfg.f"
  verilator --binary --timing --assert -j ${VJ:-4} -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL \
    -Wno-UNUSEDPARAM -Wno-BLKSEQ -Wno-MULTIDRIVEN -Wno-CASEINCOMPLETE -Wno-PINMISSING -Wno-LATCH -Wno-UNOPTFLAT \
    -Wno-PROCASSINIT -Wno-IMPORTSTAR -Wno-INITIALDLY -Wno-UNDRIVEN -Wno-VARHIDDEN -Wno-TIMESCALEMOD \
    --x-initial unique --x-assign unique -DRANDOMIZE_REG_INIT -DRANDOMIZE_MEM_INIT \
    -I"$B/inc" --top-module beu_tb -Mdir "$B/obj" \
    $files "$B/gen/stub_XSCore_$cfg.sv" "$B/gen/stub_${l2}_$cfg.sv" "$B/gen/beu_dut_$cfg.sv" tb_rtl/beu_tb.sv \
    > "$B/build.log" 2>&1 ||
    { echo "RESULT: FAIL ERROR Verilator build ($B/build.log: $(grep -m1 '%Error' "$B/build.log"))"; return 1; }
}

run() {  # run CFG MUTANT SEED (binary built): prints the line; return 0 = as expected
  local cfg=$1 mut=$2 seed=$3 B tag res bad
  B=build/beu_$cfg${mut:+_$mut}
  tag="beu CFG=$cfg CASE=B0..B10 SEED=$seed${mut:+ MUTANT=$mut}"
  timeout ${TILE_TIMEOUT:-1800} "$B/obj/Vbeu_tb" +SEED=$seed +verilator+seed+$seed +verilator+rand+reset+2 > "$B/run_$seed.log" 2>&1
  res=$(grep -E '^RESULT:' "$B/run_$seed.log" | tail -1)
  bad=$(grep -E 'Assertion failed|%Error' "$B/run_$seed.log" | head -1)
  [ -z "$res" ] && res="RESULT: FAIL no RESULT line"
  if [ -z "$mut" ]; then
    echo "$tag : $res${bad:+ ($bad)}"
    [ "$res" = "RESULT: PASS" ] && [ -z "$bad" ]
  else
    if [ "$res" = "RESULT: PASS" ] && [ -z "$bad" ]; then echo "$tag : RESULT: PASS NOT CAUGHT"; return 1; fi
    if echo "$res " | grep -q ' B6 '; then echo "$tag : $res${bad:+ ($bad)}"; return 0; fi
    echo "$tag : $res CAUGHT ELSEWHERE (B6 expected to fail)${bad:+ ($bad)}"; return 1
  fi
}

group() {  # group CFG MUTANT SEED...: one build, one run per seed; counts into runs/pass/mruns/caught/skip
  local cfg=$1 mut=$2 why brc s n; shift 2; n=$#
  [ -n "$mut" ] && mruns=$((mruns+n)) || runs=$((runs+n))
  why=$(build "$cfg" "$mut"); brc=$?
  if [ $brc -ne 0 ]; then
    for s in "$@"; do echo "beu CFG=$cfg CASE=B0..B10 SEED=$s${mut:+ MUTANT=$mut} : $why"; done
    [ $brc = 3 ] && skip=$((skip+n))
    return
  fi
  for s in "$@"; do
    if run "$cfg" "$mut" "$s"; then [ -n "$mut" ] && caught=$((caught+1)) || pass=$((pass+1)); fi
  done
  [ -n "$mut" ] && rm -rf "build/beu_${cfg}_$mut/obj"
}

runs=0; pass=0; mruns=0; caught=0; skip=0
if [ "$1" = all ]; then
  for c in full keep; do group $c "" 1 2; done
  for c in full keep; do group $c TM10 1 2; done
  n=$((runs-pass + mruns-caught))
  echo "beu: runs=$runs pass=$pass fail=$((runs-pass)) mutant-runs=$mruns caught=$caught skipped=$skip"
  echo "beu: $n unexpected"
  exit $n
fi
[ -n "$1" ] || { sed -n '2,13p' "$0"; exit 2; }
group "$1" "$2" "${3:-1}"
[ $((runs-pass + mruns-caught)) = 0 ]

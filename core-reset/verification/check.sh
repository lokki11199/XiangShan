#!/bin/bash
# Single entry point of the core-reset verification (v6, TESTPLAN section 10).
#   core-reset/verification/check.sh --quick | --full [--steps a,b,c] [--skip-elab-noc] [--skip-rtl]
#                                    [--write-results] [--dirty]
#   core-reset/verification/check.sh --units [...]   the whole --full set in resumable units (scripts/run_units.sh)
# Run from anywhere. One line per step, `STEP <name>: <status> (<time>s) <detail>`; the full log of a step is
# build/check/<name>.log (below this directory). Statuses: PASS, FAIL, HOLES (a mutant was skipped: not verified),
# NOT VERIFIED (identity without a reference of f2145ad), SKIP (option or failed dependency).
# Result: PASS (exit 0); FAIL (exit 1: some step FAIL or HOLES); refused to start (exit 2); INCOMPLETE (exit 3:
# nothing failed, but some step is NOT VERIFIED or SKIP).
# Checks run on the committed and pushed state only: the script refuses to start (exit 2) if src/ or
# core-reset/verification/ has uncommitted changes (build/, result files, local run files excepted; the
# elaboration harnesses of elab/ copied into src/ unchanged are tolerated) or HEAD is not origin/core-reset-v6,
# unless --dirty is given.
#
# --steps a,b,c runs only these steps (with or without --quick / --full); the summary says PARTIAL RUN. Steps that
# take RTL of an earlier step (rtl_dcache*, tile_iso, beu, ident_xsnoctop) refuse RTL made from other sources.
# For the identity once elab/ident_ref_f2145ad.txt exists: --steps ident_modules,ident_xsnoctop (the latter needs
# build/noc_off of elab_noc).
#
# Steps, in groups. The groups run one after the other; `||` = two lanes in parallel (4 CPU, ~14 GB).
#   A  compile, elab_modules, neg_elab, ident_modules               mill, one at a time
#   B  smoke, formal_quick, formal*, equiv*, regress*, soak*   ||   rtl_dcache_smoke, rtl_dcache*, cl2_release*
#   C  elab_noc*, ident_xsnoctop*, wfi_wake*                        each alone on the machine (memory)
#   D  tile_iso*                                               ||   beu*
# (* = --full only). --quick: compile, elab_modules, neg_elab, ident_modules, smoke, formal_quick,
# rtl_dcache_smoke.
#   compile          mill xiangshan.compile
#   elab_modules     CoreResetElab ctrl, gates (rtl/ must equal the committed rtl/); the RTL DCache benches
#                    dcache_full, dcache_keep; elab_struct.py on dcache_keep (freeze assertion)
#   neg_elab         scripts/run_neg_elab.sh: N1..N5 rejected, positive controls accepted
#   ident_modules    I1: elaboration of the DCacheWrapper bench (ident_dcache) vs TOTAL dcache of
#                    elab/ident_ref_f2145ad.txt
#   smoke            scripts/smoke.sh: scenarios 1 2 3 5 6 7 8 9 10, seed 1, FULL and CFG_KEEP (18 runs)
#   formal_quick     QUICK=1 formal/run_formal.sh f k and adapters
#   rtl_dcache_smoke RTL DCache test, FULL, D1..D16, seed 1
#   formal           formal/run_formal.sh f || k, then adapters
#   equiv            formal/run_equiv.sh (4 miters, Chisel RTL vs models)
#   rtl_dcache       scripts/rtl_dcache_suite.sh (design 124 runs, mutants 63 runs, TESTPLAN 6.3)
#   cl2_release      scripts/run_cl2.sh all (Q1..Q5 on RTL CoupledL2, FAULT_HOLD_C)
#   regress          scripts/regress.sh + regress_summary.py
#   soak             scripts/soak.sh FULL || CFG_KEEP, coverage.py
#   elab_noc         XSNoCTop off, full, keep, one after the other (Chisel and firtool in separate processes); E1..E3
#   ident_xsnoctop   I2: build/noc_off vs TOTAL xsnoctop of the reference
#   wfi_wake         scripts/run_wfi_wake.sh: temporary copy of the sources (made and removed by the step), E4,
#                    W0..W4, WM1, WM2
#   tile_iso         scripts/run_tile_iso.sh all on build/noc_full, build/noc_keep
#   beu              scripts/run_beu.sh all on the same RTL
# --skip-elab-noc skips elab_noc, ident_xsnoctop, tile_iso, beu, wfi_wake; --skip-rtl skips rtl_dcache_smoke,
# rtl_dcache, cl2_release, tile_iso, beu, wfi_wake.
# Expected time (estimate from the runs of the single steps on 4 CPU, not yet measured as a whole): --quick about
# 50 min, --full about 4.5 h (A 40 min, mostly the DCache elaborations, B 1.5 h, C 1.5 h, D 0.5 h).
# Result files of the package (results_*.txt, coverage_*.json, regress_summary.txt, results_soak_*.log) are written
# into this directory only with --write-results, and only those of the steps that run; otherwise the same output
# goes to build/check.
# Tools: scripts/env.sh (OSS_CAD_SUITE, else EDA_PREFIX=/opt/eda, plus /opt/fv/bin for yices).
# mill: scripts/mill_retry.sh retries on Maven Central HTTP 429 / download errors (Google mirror).
# Environment: JVM_XMX (default 7G) for the XSNoCTop elaborations.
VER=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$VER/../.." && pwd)
LOG=$VER/build/check
BRANCH=core-reset-v6
ALL_STEPS="compile elab_modules neg_elab ident_modules smoke formal_quick rtl_dcache_smoke formal equiv rtl_dcache cl2_release regress soak elab_noc ident_xsnoctop wfi_wake tile_iso beu"
if [ "$1" = --units ]; then shift; exec "$VER/scripts/run_units.sh" "$@"; fi
QUICK_STEPS="compile elab_modules neg_elab ident_modules smoke formal_quick rtl_dcache_smoke"
usage() {
  echo "usage: check.sh --quick | --full [--steps a,b,c] [--skip-elab-noc] [--skip-rtl] [--write-results] [--dirty]"
  echo "steps: $ALL_STEPS"; exit 2
}
MODE=""; STEPS=""; SKIP_NOC=0; SKIP_RTL=0; WRITE=0; DIRTY=0
while [ $# -gt 0 ]; do
  case $1 in
    --quick) MODE=quick;; --full) MODE=full;; --skip-elab-noc) SKIP_NOC=1;; --skip-rtl) SKIP_RTL=1;;
    --write-results) WRITE=1;; --dirty) DIRTY=1;;
    --steps) [ -n "$2" ] || usage; STEPS=$2; shift;;
    --steps=*) STEPS=${1#--steps=};;
    *) echo "unknown option $1"; usage;;
  esac
  shift
done
[ -z "$MODE" ] && [ -z "$STEPS" ] && usage
if [ -n "$STEPS" ]; then
  SELECTED=$(echo "$STEPS" | tr ',' ' ')
  for n in $SELECTED; do case " $ALL_STEPS " in *" $n "*) ;; *) echo "unknown step $n"; usage;; esac; done
elif [ $MODE = quick ]; then SELECTED=$QUICK_STEPS
else SELECTED=$ALL_STEPS; fi
cd "$ROOT" || exit 2
. "$VER/scripts/env.sh"

. "$VER/scripts/steps.sh"
tree_state
refuse_dirty
mkdir -p "$LOG"
if [ $WRITE = 1 ]; then RES=$VER; else RES=$LOG; fi
RUN=$(mktemp -d "$LOG/run.XXXXXX") || exit 2     # status files of this run (not removed)
steps_init

# ---- cleanup: whatever happens, no process of this run stays and no copy of a harness of elab/ stays in src/
HPRE=" "
for f in "$VER"/elab/*.scala; do
  [ -e "$SRCDIR/$(basename "$f")" ] && HPRE="$HPRE$(basename "$f") "
done
[ "$HPRE" != " " ] && echo "WARNING: harness copies were in src/ before this run and are left there:$HPRE"
on_exit() {
  local p c
  p=$(jobs -p)
  if [ -n "$p" ]; then
    echo "interrupted: stopping the steps of this run"
    for c in $p; do kill_tree "$c"; done
    sleep 5      # the steps remove their copies in their own traps
  fi
  remove_left_copies      # the net under those traps
}
trap on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

# ---- step machinery: a step is a function; its last line `DETAIL: ...` in the log is shown. Exit code 0 = PASS;
# a line `CHECK_STATUS: HOLES|NOTVER|SKIP` in the log overrides the status; any other non-zero exit = FAIL
selected() { case " $SELECTED " in *" $1 "*) return 0;; esac; return 1; }
report() { echo "$2" > "$RUN/$1.status"; echo "STEP $1: $2 ($3s) $4"; }
step() {  # step NAME [DEPENDENCY]: runs s_NAME if selected
  local n=$1 dep=$2 t0=$SECONDS rc d s
  selected "$n" || return 0
  case " elab_noc ident_xsnoctop tile_iso beu wfi_wake " in *" $n "*) [ $SKIP_NOC = 1 ] && { report "$n" SKIP 0 "--skip-elab-noc"; return; };; esac
  case " rtl_dcache_smoke rtl_dcache cl2_release tile_iso beu wfi_wake " in *" $n "*) [ $SKIP_RTL = 1 ] && { report "$n" SKIP 0 "--skip-rtl"; return; };; esac
  # a dependency that is not part of this run is not looked at (the step checks its inputs itself)
  if [ -n "$dep" ] && selected "$dep" && [ "$(cat "$RUN/$dep.status" 2>/dev/null)" != PASS ]; then
    report "$n" SKIP 0 "no $dep"; return
  fi
  ( "s_$n" ) > "$LOG/$n.log" 2>&1 &
  wait $!; rc=$?
  d=$(grep '^DETAIL: ' "$LOG/$n.log" | tail -1 | sed 's/^DETAIL: //')
  s=$(status_of "$LOG/$n.log" $rc)
  [ "$s" = PASS ] || [ -n "$d" ] || d="see build/check/$n.log"
  report "$n" "$s" $((SECONDS-t0)) "$d"
}
# ---- run
any() { local n; for n in "$@"; do selected "$n" && return 0; done; return 1; }
lane_b1() { step smoke; step formal_quick; step formal; step equiv; step regress; step soak; }
lane_b2() { step rtl_dcache_smoke elab_modules; step rtl_dcache elab_modules; step cl2_release compile; }
lane_tile() { step tile_iso elab_noc; }
lane_beu() { step beu elab_noc; }
two_lanes() {  # two lanes in parallel, half of the CPUs each
  ( export JOBS=${JOBS:-2} VJ=${VJ:-2} CL2_JOBS=${CL2_JOBS:-2}; "$1" ) &
  local a=$!
  ( export JOBS=${JOBS:-2} VJ=${VJ:-2} CL2_JOBS=${CL2_JOBS:-2}; "$2" ) &
  local b=$!
  wait $a; wait $b
}

step compile
step elab_modules compile
step neg_elab compile
step ident_modules compile
if any smoke formal_quick formal equiv regress soak && any rtl_dcache_smoke rtl_dcache cl2_release; then two_lanes lane_b1 lane_b2
else lane_b1; lane_b2; fi
step elab_noc compile
step ident_xsnoctop
step wfi_wake compile
if selected tile_iso && selected beu; then two_lanes lane_tile lane_beu; else lane_tile; lane_beu; fi

# ---- summary
nfail=0; nopen=0
echo
if [ -n "$STEPS" ]; then echo "summary of a PARTIAL RUN (--steps $STEPS; HEAD $HEAD):"
else echo "summary (--$MODE, HEAD $HEAD):"; fi
for n in $SELECTED; do
  s=$(cat "$RUN/$n.status" 2>/dev/null); s=${s:-"FAIL (no status)"}
  case "$s" in PASS) ;; SKIP|"NOT VERIFIED") nopen=$((nopen+1));; *) nfail=$((nfail+1));; esac
  if [ "$s" = "NOT VERIFIED" ]; then s=$(grep '^DETAIL: NOT VERIFIED' "$LOG/$n.log" | tail -1 | sed 's/^DETAIL: //'); fi
  printf '  %-17s %s\n' "$n" "$s"
done
if [ $nfail -gt 0 ]; then total=FAIL; rc=1; elif [ $nopen -gt 0 ]; then total=INCOMPLETE; rc=3; else total=PASS; rc=0; fi
[ -n "$STEPS" ] && total="$total (PARTIAL RUN)"
[ $DIRTY = 1 ] && total="$total (--dirty)"
echo "failed: $nfail, not verified or skipped: $nopen"
echo "RESULT: $total"
exit $rc

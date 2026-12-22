#!/bin/bash
# Single entry point of the core-reset verification (v6, TESTPLAN section 10).
#   core-reset/verification/check.sh --quick | --full [--steps a,b,c] [--skip-elab-noc] [--skip-rtl]
#                                    [--write-results] [--dirty]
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

# ---- state of the tree
HEAD=$(git rev-parse --short HEAD); ORIGIN=$(git rev-parse --short origin/$BRANCH 2>/dev/null)
echo "HEAD $HEAD, origin/$BRANCH ${ORIGIN:-unknown}: $([ "$HEAD" = "$ORIGIN" ] && echo "HEAD is pushed" || echo "HEAD differs from origin")"
# harnesses of elab/ copied into src/ (untracked, identical to elab/) are not changes of the tree
harness_copy() { local f=$1 b; b=$(basename "$f"); [ -f "$VER/elab/$b" ] && cmp -s "$ROOT/$f" "$VER/elab/$b"; }
CH=""
while IFS= read -r ln; do
  [ -z "$ln" ] && continue
  f=${ln:3}
  case "$ln" in "?? src/"*) harness_copy "$f" && continue;; esac
  echo "$f" | grep -qE '/build/|/results_|/coverage_|regress_summary|seedsearch|soak_|\.out$|/rtl_logs/|tb_rtl/gen/' && continue
  CH="$CH$ln"$'\n'
done < <(git status --porcelain -- src core-reset/verification)
if [ $DIRTY = 0 ]; then
  [ -n "$CH" ] && { echo "refused: uncommitted changes (commit and push first, or --dirty):"; printf '%s' "$CH"; exit 2; }
  [ "$HEAD" != "$ORIGIN" ] && { echo "refused: HEAD is not pushed to origin/$BRANCH (or --dirty)"; exit 2; }
fi
mkdir -p "$LOG"
SRCDIR=$ROOT/src/main/scala/xiangshan
ELAB=$ROOT/build/core_reset_elab
VELAB=$VER/build/core_reset_elab              # where scripts/run_rtl_dcache.sh expects the DCache benches
REF=$VER/elab/ident_ref_f2145ad.txt
NOREF="NOT VERIFIED: no reference of f2145ad"
if [ $WRITE = 1 ]; then RES=$VER; else RES=$LOG; fi
RUN=$(mktemp -d "$LOG/run.XXXXXX") || exit 2     # status files of this run (not removed)

# the sources the RTL is made from; "dirty" never matches
if printf '%s' "$CH" | grep -qE '^.. (src/|core-reset/verification/elab/.*\.(scala|yml)$)'; then REV=dirty
else
  REV=$( { git ls-tree -r HEAD -- src core-reset/verification/elab | grep -E '\.(scala|yml)$'; git ls-tree HEAD | grep ' commit '; } |
         git hash-object --stdin )
fi
rtl_current() {  # rtl_current DIR WHAT: the RTL in DIR was made from the sources of this run
  local have; have=$(cat "$1/src_rev" 2>/dev/null)
  [ "$have" = "$REV" ] && [ "$REV" != dirty ] && return 0
  if [ $DIRTY = 1 ]; then echo "WARNING: $1 is not known to be made from these sources (--dirty)"; return 0; fi
  echo "DETAIL: the RTL in $1 is not made from these sources: run $2"; return 1
}

# ---- cleanup: whatever happens, no process of this run stays and no copy of a harness of elab/ stays in src/
HPRE=" "
for f in "$VER"/elab/*.scala; do
  [ -e "$SRCDIR/$(basename "$f")" ] && HPRE="$HPRE$(basename "$f") "
done
[ "$HPRE" != " " ] && echo "WARNING: harness copies were in src/ before this run and are left there:$HPRE"
kill_tree() {  # a process started by this script and its descendants, the parent first
  local kids c; kids=$(pgrep -P "$1")
  kill -TERM "$1" 2>/dev/null
  for c in $kids; do kill_tree "$c"; done
}
left_copy() {  # left_copy NAME: src/ holds an unchanged copy that this run made
  case "$HPRE" in *" $1 "*) return 1;; esac
  cmp -s "$SRCDIR/$1" "$VER/elab/$1" && echo "removing the harness copy $SRCDIR/$1"
}
on_exit() {
  local p c
  p=$(jobs -p)
  if [ -n "$p" ]; then
    echo "interrupted: stopping the steps of this run"
    for c in $p; do kill_tree "$c"; done
    sleep 5      # the steps remove their copies in their own traps
  fi
  # the net under those traps; one literal name per file, so that nothing else can ever be removed
  ( cd "$ROOT/src/main/scala/xiangshan" || exit
    left_copy CoreResetElabHarness.scala && rm -f CoreResetElabHarness.scala
    left_copy CoreResetDCacheHarness.scala && rm -f CoreResetDCacheHarness.scala
    left_copy CoreResetIdentElab.scala && rm -f CoreResetIdentElab.scala
    left_copy CoreResetNegElab.scala && rm -f CoreResetNegElab.scala
    left_copy CoreResetCL2Harness.scala && rm -f CoreResetCL2Harness.scala )
  for c in "$VER"/elab/*.scala; do
    c=$(basename "$c")
    case "$HPRE" in *" $c "*) continue;; esac
    [ -e "$SRCDIR/$c" ] && echo "WARNING: $SRCDIR/$c is left, remove it by hand"
  done
}
trap on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

# ---- step machinery: a step is a function; its last line `DETAIL: ...` in the log is shown. Exit code 0 = PASS;
# a line `CHECK_STATUS: HOLES|NOTVER|SKIP` in the log overrides the status; any other non-zero exit = FAIL
selected() { case " $SELECTED " in *" $1 "*) return 0;; esac; return 1; }
report() { echo "$2" > "$RUN/$1.status"; echo "STEP $1: $2 ($3s) $4"; }
step() {  # step NAME [DEPENDENCY]: runs s_NAME if selected
  local n=$1 dep=$2 t0=$SECONDS rc d s m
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
  m=$(grep '^CHECK_STATUS: ' "$LOG/$n.log" | tail -1 | sed 's/^CHECK_STATUS: //')
  case "$m" in
    HOLES) s=HOLES;;
    NOTVER) s="NOT VERIFIED";;
    SKIP) s=SKIP;;
    *) if [ $rc -eq 0 ]; then s=PASS; else s=FAIL; fi;;
  esac
  [ "$s" = PASS ] || [ -n "$d" ] || d="see build/check/$n.log"
  report "$n" "$s" $((SECONDS-t0)) "$d"
}
judge() {  # judge NAME OUTPUT RC: status from the summary line "<name>: runs=.. .. skipped=.." of a script
  local l k
  l=$(grep "^$1: runs=" "$2" | tail -1)
  [ -n "$l" ] || { echo "DETAIL: no summary line (rc=$3), see $2"; return 1; }
  echo "DETAIL: $l"
  k=$(echo "$l" | sed -n 's/.* skipped=\([0-9]*\).*/\1/p')
  if [ "${k:-0}" -gt 0 ] && echo "$l" | grep -q ' fail=0 '; then echo "CHECK_STATUS: HOLES"; return 1; fi
  [ "$3" = 0 ] && [ "${k:-0}" = 0 ]
}
need_disk() {  # TESTPLAN 10.3
  local free; free=$(df -BG --output=avail "$ROOT" | tail -1 | tr -dc 0-9)
  [ "${free:-0}" -ge 10 ] || { echo "DETAIL: only ${free} GB free, 10 GB needed"; return 1; }
}

s_compile() { MILL_LOG=$LOG/compile.mill "$VER/scripts/mill_retry.sh" xiangshan.compile || { echo "DETAIL: mill xiangshan.compile failed"; return 1; }
  echo "DETAIL: xiangshan.compile OK"; }

# copy the harnesses of CoreResetElab into src/ (they compile together); remove only those this step copied
HCOPIED=()
harness_in() {
  local f b
  for f in "$VER"/elab/CoreResetElabHarness.scala "$VER"/elab/CoreResetDCacheHarness.scala "$VER"/elab/CoreResetIdentElab.scala; do
    b=$(basename "$f")
    if [ -e "$SRCDIR/$b" ]; then
      cmp -s "$SRCDIR/$b" "$f" || { echo "DETAIL: $SRCDIR/$b exists and differs from elab/ (leftover?), not touching it"; return 1; }
    else cp "$f" "$SRCDIR/$b" || return 1; HCOPIED+=("$SRCDIR/$b"); fi
  done
}
harness_out() { local f; for f in "${HCOPIED[@]}"; do rm -f "$f"; done; HCOPIED=(); }

s_elab_modules() {
  trap harness_out EXIT
  trap 'exit 130' INT TERM
  harness_in || return 1
  "$VER/scripts/mill_retry.sh" xiangshan.runMain xiangshan.CoreResetElab "$ELAB" ctrl,gates \
    || { echo "DETAIL: CoreResetElab failed"; return 1; }
  harness_out
  local X; X=$(mktemp -d "$LOG/rtl.XXXXXX") || return 1
  mkdir -p "$X/rtl" "$X/new" "$X/old"
  python3 "$VER/scripts/extract_rtl.py" "$ELAB" "$X/rtl" || { echo "DETAIL: extract_rtl.py failed"; return 1; }
  # compare with the committed rtl/, ignoring source line numbers inside the assert messages
  local N='s/([A-Za-z0-9_]+)\.scala:[0-9]+(:[0-9]+)?/\1.scala:N/g' f
  for f in "$X"/rtl/*; do sed -E "$N" "$f" > "$X/new/$(basename "$f")"; done
  for f in "$VER"/rtl/*; do sed -E "$N" "$f" > "$X/old/$(basename "$f")"; done
  local nmod; nmod=$(ls "$X"/rtl | wc -l)
  if ! diff -r "$X/new" "$X/old"; then
    echo "DETAIL: rtl/ is stale (new extract in $X/rtl), rerun formal/run_equiv.sh with it"; return 1
  fi
  # the RTL test benches of the DCache (one JVM per target, the script copies its own harness)
  mkdir -p "$VELAB"; echo building > "$VELAB/src_rev"
  "$VER/scripts/run_rtl_dcache.sh" elab full keep || { echo "DETAIL: $nmod modules current; elaboration of the DCache benches failed"; return 1; }
  echo "$REV" > "$VELAB/src_rev"
  python3 "$VER/scripts/elab_struct.py" "$VELAB/dcache_keep" dcache_keep || { echo "DETAIL: elab_struct.py dcache_keep failed"; return 1; }
  echo "DETAIL: $nmod modules elaborated, rtl/ current; DCache benches full, keep elaborated, structural dcache_keep OK"
}

s_neg_elab() {
  "$VER/scripts/run_neg_elab.sh" | tee "$RES/results_neg_elab.txt"; local rc=${PIPESTATUS[0]}
  judge neg_elab "$RES/results_neg_elab.txt" $rc
}

# ---- identity (I1, I2). The lines go to build/check/identity.txt and, replacing the older line of the same
# check, into results_elab.txt
put_ident() {  # put_ident dcache|xsnoctop LINE
  local f=$RES/results_elab.txt t=$RUN/elab.$1
  echo "$2" | tee -a "$LOG/identity.txt"
  [ -f "$f" ] || echo "# check.sh identity, HEAD $HEAD" > "$f"
  grep -v "^identity $1" "$f" > "$t"
  echo "$2" >> "$t"
  cat "$t" > "$f"
}
ref_total() {  # ref_total xsnoctop|dcache: "<sha> files=N" of the reference, empty if there is none
  [ -f "$REF" ] && grep "^TOTAL $1 " "$REF" | head -1 | cut -d' ' -f3-
}
ref_section() {  # ref_section xsnoctop|dcache OUT: the manifest lines of one section of the reference as a plain manifest
  awk -v s="[$1]" '/^\[/ { on = ($0 == s); next } on' "$REF" > "$2"
}
ident_cmp() {  # ident_cmp dcache|xsnoctop LABEL MANIFEST
  local want got
  want=$(ref_total $1)
  if [ -z "$want" ]; then
    put_ident $1 "identity $1 ($2, HEAD $HEAD): $NOREF"
    echo "DETAIL: $NOREF"; echo "CHECK_STATUS: NOTVER"; return 1
  fi
  got=$(tail -1 "$3" | sed 's/^TOTAL //')
  if [ "$got" = "$want" ]; then
    put_ident $1 "identity $1 ($2, EnableCoreReset=false vs f2145ad, HEAD $HEAD): IDENTICAL (${got#* }, total ${got:0:12})"
    echo "DETAIL: IDENTICAL (${got:0:12})"
  else
    ref_section $1 "$LOG/ref_$1.manifest"
    python3 "$VER/scripts/rtl_normalize.py" --diff "$3" "$LOG/ref_$1.manifest" | head -20
    put_ident $1 "identity $1 ($2, EnableCoreReset=false vs f2145ad, HEAD $HEAD): DIFFERENT (${got#* }, total ${got:0:12}, reference ${want:0:12})"
    echo "DETAIL: DIFFERENT, files listed in build/check"; return 1
  fi
}
s_ident_modules() {  # I1; the bench is elaborated with and without a reference
  local got
  got=$("$VER/scripts/make_ident_ref.sh" head-dcache "$LOG/ident" | tail -1)
  case "$got" in TOTAL*) ;; *) echo "DETAIL: elaboration of the identity bench failed"; return 1;; esac
  python3 "$VER/scripts/rtl_normalize.py" "$LOG/ident/ident_dcache" > "$LOG/ident_dcache.manifest" || return 1
  ident_cmp dcache "module bench" "$LOG/ident_dcache.manifest"
}
s_ident_xsnoctop() {  # I2 on build/noc_off (of elab_noc); the manifest is kept, the RTL is removed once compared
  local D=$ROOT/build/noc_off fv rv
  rtl_current "$D" "elab_noc" || return 1
  if [ -d "$D/rtl" ]; then
    python3 "$VER/scripts/rtl_normalize.py" "$D/rtl" > "$D/manifest.txt" || { echo "DETAIL: rtl_normalize.py failed"; return 1; }
  fi
  [ -s "$D/manifest.txt" ] || { echo "DETAIL: no RTL and no manifest in $D: run elab_noc"; return 1; }
  if [ -f "$REF" ]; then
    fv=$("$(firtool_bin)" --version 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
    rv=$(grep '^# firtool:' "$REF" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
    if [ -n "$rv" ] && [ "$fv" != "$rv" ]; then
      put_ident xsnoctop "identity xsnoctop (HEAD $HEAD): NOT VERIFIED: firtool $fv, reference of f2145ad made with $rv"
      echo "DETAIL: NOT VERIFIED: firtool $fv, reference made with $rv"; echo "CHECK_STATUS: NOTVER"; return 1
    fi
  fi
  ident_cmp xsnoctop "XSNoCTop" "$D/manifest.txt" || return 1
  ( cd "$ROOT" && rm -rf build/noc_off/rtl )
}

s_smoke() {
  "$VER/scripts/smoke.sh" | tee "$LOG/smoke.out"
  local n ok
  n=$(grep -c ' SCEN=' "$LOG/smoke.out"); ok=$(grep -cE ' rc=0 .*RESULT: PASS.* errors=0$' "$LOG/smoke.out")
  echo "DETAIL: $n runs, $((n-ok)) failed (logs build/smoke/)"; [ "$n" = 18 ] && [ "$ok" = 18 ]
}

s_formal_quick() {
  QUICK=1 "$VER/formal/run_formal.sh" f k; local a=$?
  QUICK=1 "$VER/formal/run_formal.sh" adapters; local b=$?
  echo "DETAIL: unexpected results: f k $a, adapters $b"; [ $a = 0 ] && [ $b = 0 ]
}

RTL_CASES="D1 D2 D3 D4 D5 D6 D7 D8 D9 D10 D11 D12 D13 D14 D15 D16"
rtl_line_ok() { echo "$1" | grep -q ': RESULT: PASS'; }
s_rtl_dcache_smoke() {
  [ -f "$VELAB/dcache_full/params.svh" ] || { echo "DETAIL: no DCache bench elaboration (elab_modules)"; return 1; }
  rtl_current "$VELAB" "elab_modules" || return 1
  local c l bad=0 n=0
  for c in $RTL_CASES; do
    l=$("$VER/scripts/run_rtl_dcache.sh" FULL $c 1); echo "$l"; n=$((n+1))
    rtl_line_ok "$l" || bad=$((bad+1))
  done
  echo "DETAIL: FULL D1..D16 seed 1: $n runs, $bad failed"; [ $bad = 0 ]
}

s_formal() {
  ( "$VER/formal/run_formal.sh" f > "$RES/results_formal_f.txt" 2>&1; echo $? > "$LOG/formal_f.rc" ) &
  ( "$VER/formal/run_formal.sh" k > "$RES/results_formal_k.txt" 2>&1; echo $? > "$LOG/formal_k.rc" ) &
  wait
  "$VER/formal/run_formal.sh" adapters > "$RES/results_formal_adapters.txt" 2>&1; echo $? > "$LOG/formal_a.rc"
  tail -2 "$RES/results_formal_f.txt" "$RES/results_formal_k.txt" "$RES/results_formal_adapters.txt"
  local f k a; f=$(cat "$LOG/formal_f.rc"); k=$(cat "$LOG/formal_k.rc"); a=$(cat "$LOG/formal_a.rc")
  echo "DETAIL: unexpected results f=$f k=$k adapters=$a"; [ "$f$k$a" = 000 ]
}

s_equiv() { "$VER/formal/run_equiv.sh" "$ELAB" | tee "$RES/results_equiv.txt"; local rc=${PIPESTATUS[0]}
  echo "DETAIL: $rc miter(s) not PASS"; [ $rc = 0 ]; }

# RTL DCache test, the full set of TESTPLAN 6.3 (scripts/rtl_dcache_suite.sh)
s_rtl_dcache() {
  [ -f "$VELAB/dcache_full/params.svh" ] && [ -f "$VELAB/dcache_keep/params.svh" ] || { echo "DETAIL: no DCache bench elaboration (elab_modules)"; return 1; }
  rtl_current "$VELAB" "elab_modules" || return 1
  "$VER/scripts/rtl_dcache_suite.sh" "$LOG/rtl_dcache" design mutants || return 1
  cat "$LOG"/rtl_dcache/design.txt "$LOG"/rtl_dcache/mutants.txt > "$RES/results_rtl_dcache.txt"
  local runs pass mr caught
  runs=$(grep -c 'CTRL=rtl \|CTRL=model :' "$RES/results_rtl_dcache.txt")
  pass=$(grep -E 'CTRL=(rtl|model) :' "$RES/results_rtl_dcache.txt" | grep -c ': RESULT: PASS')
  mr=$(grep -c 'CTRL=model+' "$RES/results_rtl_dcache.txt")
  # a run that did not get as far as the simulation, or that only the bench itself failed (TB), is not a catch
  caught=$(grep 'CTRL=model+' "$RES/results_rtl_dcache.txt" | grep ': RESULT: FAIL' |
           grep -vcE 'Verilator build|port table|memory probes|no elaboration|no RESULT line|ERROR TB:')
  echo "rtl_dcache: runs=$runs pass=$pass fail=$((runs-pass)) mutant-runs=$mr caught=$caught" | tee -a "$RES/results_rtl_dcache.txt"
  grep -E 'CTRL=(rtl|model) :' "$RES/results_rtl_dcache.txt" | grep -v ': RESULT: PASS' | head -20
  grep 'CTRL=model+' "$RES/results_rtl_dcache.txt" | grep ': RESULT: PASS' | sed 's/^/NOT CAUGHT /' | head -20
  echo "DETAIL: runs=$runs pass=$pass mutant-runs=$mr caught=$caught"
  [ "$runs" = "$pass" ] && [ "$mr" = "$caught" ] && [ "$runs" -gt 0 ]
}

s_cl2_release() {
  local out=$LOG/cl2_release.out
  RESULTS=$RES/results_cl2.txt VJ=${VJ:-4} "$VER/scripts/run_cl2.sh" all 2>&1 | tee "$out"; local rc=${PIPESTATUS[0]}
  judge cl2_release "$out" $rc
}

s_regress() {
  need_disk || return 1
  "$VER/scripts/regress.sh" > "$RES/results_regress.txt" 2>&1
  python3 "$VER/scripts/regress_summary.py" "$RES/results_regress.txt" | tee "$RES/regress_summary.txt"; local rc=${PIPESTATUS[0]}
  [ $rc != 0 ] && grep -q ': SKIPPED' "$RES/results_regress.txt" && echo "CHECK_STATUS: HOLES"
  echo "DETAIL: $(grep -E '^(design runs|naive reset|mutant runs):' "$RES/regress_summary.txt" | tr '\n' ';') summary exit $rc"; return $rc
}

s_soak() {
  need_disk || return 1
  # both binaries are built one after the other, then the two soaks run in parallel
  "$VER/scripts/run.sh" 1 1 "" > /dev/null 2>&1; "$VER/scripts/run.sh" 1 1 CFG_KEEP > /dev/null 2>&1
  local c J=$(( ${JOBS:-3} > 1 ? ${JOBS:-3} / 2 : 1 )) bad=0
  for c in FULL CFG_KEEP; do ( SOAK_OUT=$RES JOBS=$J "$VER/scripts/soak.sh" $c > "$LOG/soak_$c.out" 2>&1 ) & done
  wait
  for c in FULL CFG_KEEP; do
    tail -1 "$LOG/soak_$c.out"
    grep -q "^soak .* pass=[0-9]* fail=0$" "$LOG/soak_$c.out" || bad=$((bad+1))
    python3 "$VER/scripts/coverage.py" "$RES/results_soak_$c.log" > "$RES/coverage_$c.json" || bad=$((bad+1))
  done
  echo "DETAIL: $(tail -qn1 "$LOG"/soak_FULL.out "$LOG"/soak_CFG_KEEP.out | tr '\n' ' ')"; [ $bad = 0 ]
}

# Full elaboration of XSNoCTop for one configuration: off (EnableCoreReset = false, no YAML: the identity I2 and E3),
# full or keep (elab/xsnoctop_<cfg>.yml). The JVM and firtool do not fit into the memory together, so `make verilog`
# gets FIRTOOL=/bin/false (it stops after XSTop.fir) and firtool runs alone afterwards with the options TopMain passes
# (Makefile FPGA_MEM_ARGS + SIM_ARGS / RELEASE_ARGS), firtool from ~/.cache/llvm-firtool.
# Times: Chisel = until XSTop.fir is written, firtool = after it.
firtool_bin() { local f; f=$(ls -d ~/.cache/llvm-firtool/*/bin/firtool 2>/dev/null | tail -1); echo "${f:-firtool}"; }
fmt_t() { printf '%d:%02d' $(($1/60)) $(($1%60)); }
noc_clear() {  # noc_clear CFG: the previous build of this configuration (literal paths)
  ( cd "$ROOT" || exit 1
    case $1 in off) rm -rf build/noc_off;; full) rm -rf build/noc_full;; keep) rm -rf build/noc_keep;; esac )
}
noc_one() {  # noc_one CFG: elaboration + structural check; appends the lines of results_elab.txt to $LOG/elab_lines.txt
  local cfg=$1 B=$ROOT/build/noc_$1 rc t0 tf t1 yml="" nf st
  noc_clear "$cfg"
  [ "$cfg" != off ] && yml="YAML_CONFIG=core-reset/verification/elab/xsnoctop_$cfg.yml"
  t0=$(date +%s)
  # TIME_CMD= : the Makefile wraps mill in GNU `time -avp`, which a container may lack
  make verilog CONFIG=XSNoCTopConfig $yml BUILD_DIR=./build/noc_$cfg JVM_XMX=${JVM_XMX:-7G} TIME_CMD= FIRTOOL=/bin/false
  tf=$(date +%s)
  rc=1
  if [ -f "$B/rtl/XSTop.fir" ]; then
    "$(firtool_bin)" "$B/rtl/XSTop.fir" -warn-on-unprocessed-annotations -output-annotation-file "$B/rtl/circt.anno.json" \
      --repl-seq-mem --repl-seq-mem-file=XSTop.sv.conf -O=release --disable-annotation-unknown \
      --lowering-options=explicitBitcast,disallowLocalVariables,disallowPortDeclSharing,locationInfoStyle=none \
      --ignore-read-enable-mem --split-verilog -o="$B/rtl"
    rc=$?
  fi
  t1=$(date +%s)
  nf=$(find "$B/rtl" -name '*.sv' -o -name '*.v' 2>/dev/null | wc -l)
  if [ $rc -ne 0 ]; then
    echo "elab XSNoCTop $cfg: FAIL (Chisel $(fmt_t $((tf-t0))), firtool $(fmt_t $((t1-tf))), $nf files)" >> "$LOG/elab_lines.txt"; return 1
  fi
  # the FIRRTL is not needed any more (disk)
  ( cd "$ROOT" && case $cfg in off) rm -f build/noc_off/rtl/XSTop.fir;; full) rm -f build/noc_full/rtl/XSTop.fir;;
                               keep) rm -f build/noc_keep/rtl/XSTop.fir;; esac )
  echo "$REV" > "$B/src_rev"
  echo "elab XSNoCTop $cfg: PASS (Chisel $(fmt_t $((tf-t0))), firtool $(fmt_t $((t1-tf))), $nf files)" >> "$LOG/elab_lines.txt"
  st=$(python3 "$VER/scripts/elab_struct.py" "$B/rtl" "$cfg"); rc=$?
  echo "$st"; echo "$st" >> "$LOG/elab_lines.txt"
  return $rc
}
s_elab_noc() {
  need_disk || return 1
  local bad=0 c
  : > "$LOG/elab_lines.txt"
  for c in off full keep; do echo "=== XSNoCTop $c"; noc_one $c || bad=$((bad+1)); done
  # results_elab.txt: elaboration and structure lines; the identity lines follow (ident_xsnoctop), I1 of this HEAD is kept
  { echo "# check.sh elab_noc, HEAD $HEAD, $(date -u +%Y-%m-%dT%H:%M:%SZ), firtool $("$(firtool_bin)" --version 2>&1 | head -1)"
    cat "$LOG/elab_lines.txt"
    [ -f "$LOG/identity.txt" ] && grep "^identity dcache .*HEAD $HEAD" "$LOG/identity.txt" | tail -1
  } > "$RES/results_elab.txt"
  cat "$RES/results_elab.txt"
  echo "DETAIL: $bad failure(s) in off, full, keep"; [ $bad = 0 ]
}

# the temporary copy of the sources (git worktree) is made in a new directory and removed by run_wfi_wake.sh on any
# outcome; src/ of the branch is not touched
s_wfi_wake() {
  need_disk || return 1
  local d rc out=$LOG/wfi_wake.out
  d=$(mktemp -d "${TMPDIR:-/tmp}/wfi_check.XXXXXX") || return 1
  trap "rmdir '$d' 2>/dev/null" EXIT
  trap 'exit 130' INT TERM
  ( cd "$ROOT" && rm -f build/wfi/rtl/XSTop.sv )      # the RTL is always made anew, from HEAD
  WFI_COPY=$d/wt "$VER/scripts/run_wfi_wake.sh" elab
  [ -f "$ROOT/build/wfi/rtl/XSTop.sv" ] || { echo "DETAIL: elaboration of the copy failed"; return 1; }
  WFI_COPY=$d/wt "$VER/scripts/run_wfi_wake.sh" all | tee "$out"; rc=${PIPESTATUS[0]}
  cp "$out" "$RES/results_wfi_wake.txt"
  grep -q ': SKIPPED' "$out" && echo "CHECK_STATUS: HOLES"
  echo "DETAIL: $(tail -1 "$out")"; [ $rc = 0 ] && ! grep -q ': SKIPPED' "$out"
}

s_tile_iso() {
  rtl_current "$ROOT/build/noc_full" "elab_noc" && rtl_current "$ROOT/build/noc_keep" "elab_noc" || return 1
  TILE_RTL_BASE=$ROOT/build VJ=${VJ:-4} "$VER/scripts/run_tile_iso.sh" all | tee "$RES/results_tile_iso.txt"; local rc=${PIPESTATUS[0]}
  judge tile_iso "$RES/results_tile_iso.txt" $rc
}

s_beu() {
  rtl_current "$ROOT/build/noc_full" "elab_noc" && rtl_current "$ROOT/build/noc_keep" "elab_noc" || return 1
  TILE_RTL_BASE=$ROOT/build VJ=${VJ:-4} "$VER/scripts/run_beu.sh" all | tee "$RES/results_beu.txt"; local rc=${PIPESTATUS[0]}
  judge beu "$RES/results_beu.txt" $rc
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

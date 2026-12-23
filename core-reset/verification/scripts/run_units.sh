#!/bin/bash
# The whole set of `check.sh --full` cut into units, each with its result committed: a run that is killed (end of
# the usage limit, restart, lost build/) is continued by the same command. Same entry as check.sh --units.
#   scripts/run_units.sh                    run every unit that is not done, commit and push each result
#   scripts/run_units.sh --status           table of the units and the time left; runs nothing
#   scripts/run_units.sh --max-minutes N    no unit is started after N minutes
#   scripts/run_units.sh --only a,b,c       only these units (and the producers they need)
#   scripts/run_units.sh --assemble         all units done: write results_*.txt etc. and print the summary
#   scripts/run_units.sh --import COMMIT    count the steps of a check.sh run made on COMMIT (status PASS in
#                                           build/check, the hashed files of the unit unchanged since)
#   --no-commit   leave the records uncommitted          --dirty   allow a tree that is not committed / pushed
# Commit trailers: $UNIT_TRAILERS, or the file $UNIT_TRAILERS_FILE (needed unless --no-commit).
# A record results_parts/<unit>.txt holds status, time, HEAD, the hash of the sources of the unit and its result
# files; it is written elsewhere and moved into place. A unit is done if its record says PASS or NOT VERIFIED and
# the hash is that of the present files; FAIL and HOLES are run again.
# Exit code: 0 all done, 1 a unit failed, 2 refused, 3 units left (or NOT VERIFIED in the summary).
VER=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$VER/../.." && pwd)
BRANCH=core-reset-v6
PARTS=$VER/results_parts
U=$VER/build/units
usage() { sed -n '4,14p' "$0"; exit 2; }

MODE=run; MAXMIN=""; ONLY=""; COMMIT=1; DIRTY=0; IMPORT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --status) MODE=status;;
    --assemble) MODE=assemble;;
    --import) [ -n "$2" ] || usage; MODE=import; IMPORT=$2; shift;;
    --max-minutes) [ -n "$2" ] || usage; MAXMIN=$2; shift;;
    --only) [ -n "$2" ] || usage; ONLY=$(echo "$2" | tr ',' ' '); shift;;
    --no-commit) COMMIT=0;;
    --dirty) DIRTY=1;;
    *) echo "unknown option $1"; usage;;
  esac
  shift
done
cd "$ROOT" || exit 2
. "$VER/scripts/env.sh"
. "$VER/scripts/steps.sh"
. "$VER/scripts/units.sh"
for n in $ONLY; do [ -n "${U_STEP[$n]}" ] || { echo "unknown unit $n"; exit 2; }; done

RES=""; LOG=$U/nolog; RUN=$U/nolog; HPRE=" "

# ---- hashes
declare -A HASH_CACHE
COMMON_HASH=""
common_hash() {  # src/, submodules and build files; "dirty" never matches anything
  if [ "$REV" = dirty ]; then echo dirty; return; fi
  { git ls-tree -r HEAD -- src Makefile build.sc .mill-version; git ls-tree HEAD | grep ' commit '; } | git hash-object --stdin
}
hashes_now() {  # HEAD, CH, REV and the paths of steps.sh, for the tree as it is now; forgets the cached hashes
  tree_state > /dev/null
  steps_init
  HASH_CACHE=()
  COMMON_HASH=$(common_hash)
}
files_of() {  # files_of UNIT: the tracked files of its groups
  local g paths="" p
  for g in ${U_GRP[$1]}; do for p in $(unit_files $g); do paths="$paths core-reset/verification/$p"; done; done
  git ls-files -- $paths | grep -vE '\.md$|/results_|/coverage_|regress_summary|/elab/ident_ref_' | sort -u
  # the reference belongs to the identity units alone: adding it does not make the other units stale
  case " ${U_GRP[$1]} " in *" ident "*) [ -f "$VER/elab/ident_ref_f2145ad.txt" ] && echo core-reset/verification/elab/ident_ref_f2145ad.txt;; esac
}
unit_hash() {  # unit_hash UNIT
  [ "$COMMON_HASH" = dirty ] && { echo dirty; return; }
  { echo "$COMMON_HASH"; files_of "$1" | while read -r f; do [ -f "$f" ] && echo "$(git hash-object "$f") $f"; done; } |
    git hash-object --stdin
}
hash_of() {  # cached; sets H
  [ -n "${HASH_CACHE[$1]}" ] || HASH_CACHE[$1]=$(unit_hash $1)
  H=${HASH_CACHE[$1]}
}
hashes_now

# ---- records
field() { sed -n "s/^#$2: //p" "$PARTS/$1.txt" 2>/dev/null | head -1; }
state_of() {  # state_of UNIT -> done | stale | missing | FAIL | HOLES ; sets ST
  local s h
  [ -f "$PARTS/$1.txt" ] || { ST=missing; return; }
  s=$(field $1 status); h=$(field $1 hash)
  hash_of $1
  if [ "$h" != "$H" ] || { [ "$H" = dirty ] && [ $DIRTY = 0 ]; }; then ST=stale; return; fi
  case "$s" in PASS|"NOT VERIFIED") ST=done;; FAIL|HOLES) ST=$s;; *) ST=stale;; esac
}
write_record() {  # write_record UNIT STATUS SECONDS DETAIL HASH RESDIR NOTE: built elsewhere, moved into place
  local t f
  mkdir -p "$PARTS" "$U"
  t=$(mktemp "$U/record.XXXXXX") || return 1
  { echo "#unit: $1"; echo "#status: $2"; echo "#seconds: $3"; echo "#time: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "#head: $HEAD"; echo "#src: $COMMON_HASH"; echo "#hash: $5"; echo "#detail: $4"
    [ -n "$7" ] && echo "#note: $7"
    [ -n "$6" ] && for f in "$6"/*; do [ -f "$f" ] || continue; echo "===== FILE $(basename "$f")"; cat "$f"; done
  } > "$t" || return 1
  chmod 644 "$t"
  mv "$t" "$PARTS/$1.txt"
}
part() {  # part UNIT FILE: the content of one result file in the record
  awk -v f="===== FILE $2" '/^===== FILE / { on = ($0 == f); next } on' "$PARTS/$1.txt"
}

commit_record() {  # commit_record UNIT: its own file only
  local f=core-reset/verification/results_parts/$1.txt i tr
  [ $COMMIT = 1 ] || return 0
  [ "$(git symbolic-ref --short HEAD 2>/dev/null)" = "$BRANCH" ] || { echo "not committed: not on $BRANCH"; return 0; }
  tr=${UNIT_TRAILERS:-$(cat "$UNIT_TRAILERS_FILE" 2>/dev/null)}
  for i in $(seq 1 30); do
    if git add -- "$f" 2>/dev/null; then
      git diff --cached --quiet -- "$f" && return 0      # nothing new
      git commit -q -m "test(CoreReset): results of $1" -m "$tr" -- "$f" && break
    fi
    [ $i = 30 ] && { echo "COMMIT FAILED for $f"; return 0; }
    sleep ${UNIT_RETRY_SLEEP:-2}       # another git command holds the index
  done
  git push -q origin core-reset-v6 || echo "PUSH FAILED (the commit stays local; going on)"
}

# ---- status
table() {
  local n s d nd=0 m=0 sec
  printf '%-21s %-16s %-8s %4s  %s\n' unit step state min detail
  for n in "${UNITS[@]}"; do
    state_of $n
    s=$ST; d=$(field $n detail); sec=$(field $n seconds)
    if [ $ST = done ]; then nd=$((nd+1)); [ "$(field $n status)" = PASS ] || s=NOTVER
    elif [ -n "$sec" ] && [ "$sec" -gt 0 ] 2>/dev/null; then m=$((m+(sec+59)/60))
    else m=$((m+U_MIN[$n])); fi
    printf '%-21s %-16s %-8s %4s  %s\n' $n ${U_STEP[$n]} $s ${U_MIN[$n]} "${d:0:90}"
  done
  echo "done: $nd of ${#UNITS[@]}; time left about $((m/60)) h $((m%60)) min (estimate)"
}
if [ $MODE = status ]; then table; exit 0; fi

# ---- assemble
cat_parts() { local f=$1 n; shift; for n in "$@"; do part $n $f; done; }
sum_field() { grep -E "^$1: runs=" | grep -oE " $2=[0-9]+" | awk -F= '{s+=$2} END {print s+0}'; }
write_results() {
  local t n c nu l f k lines r p mr ca sk
  mkdir -p "$U"; t=$(mktemp -d "$U/assemble.XXXXXX") || return 1
  part neg_elab results_neg_elab.txt > "$t/results_neg_elab.txt"
  for c in f k; do
    { part formal_${c}_prove formal.txt | grep -E '^(tools:|=== )'
      nu=0
      for n in formal_${c}_{prove,cover,mut1,mut2,mut3}; do
        part $n formal.txt | grep -vE '^(tools:|=== |formal: )'
        k=$(part $n formal.txt | sed -n 's/^formal: \([0-9]*\) unexpected.*/\1/p'); nu=$((nu+${k:-0}))
      done
      echo "formal: $nu unexpected result(s)"; } > "$t/results_formal_$c.txt"
  done
  part formal_adapters results_formal_adapters.txt > "$t/results_formal_adapters.txt"
  part equiv results_equiv.txt > "$t/results_equiv.txt"
  { cat_parts design.txt rtl_dcache_{full,keep}_{d12,d3r}
    cat_parts mutants.txt rtl_dcache_{full,keep}_{mut1,mut2,mut3}; } > "$t/results_rtl_dcache.txt"
  rtl_dcache_judge "$t/results_rtl_dcache.txt" > "$t/judge.out" || { echo "rtl_dcache: the assembled set does not pass"; return 1; }
  part cl2_release results_cl2.txt > "$t/results_cl2.txt"
  cat_parts regress_part.txt regress_design_{full,keep} regress_mut{1,2,3,4} > "$t/results_regress.txt"
  python3 "$VER/scripts/regress_summary.py" "$t/results_regress.txt" > "$t/regress_summary.txt" ||
    { echo "regress: the assembled set does not pass"; return 1; }
  for c in FULL CFG_KEEP; do
    l=soak_full; [ $c = CFG_KEEP ] && l=soak_keep
    part $l results_soak_$c.log > "$t/results_soak_$c.log"
    part $l coverage_$c.json > "$t/coverage_$c.json"
  done
  { echo "# run_units.sh, HEAD $HEAD, $(date -u +%Y-%m-%dT%H:%M:%SZ), firtool $("$(firtool_bin)" --version 2>&1 | head -1)"
    for c in off full keep; do part noc_firtool_$c elab_lines_$c.txt; done
    part ident_modules results_elab.txt | grep '^identity dcache'
    part ident_xsnoctop results_elab.txt | grep '^identity xsnoctop'; } > "$t/results_elab.txt"
  part wfi_runs results_wfi_wake.txt > "$t/results_wfi_wake.txt"
  # tile_iso: the base runs of both configurations, then the mutant runs, one summary
  lines=$( { part tile_iso_full tile_iso_part.txt; part tile_iso_keep tile_iso_part.txt; } )
  r=$(echo "$lines" | sum_field tile_iso runs); p=$(echo "$lines" | sum_field tile_iso pass)
  mr=$(echo "$lines" | sum_field tile_iso mutant-runs); ca=$(echo "$lines" | sum_field tile_iso caught)
  sk=$(echo "$lines" | sum_field tile_iso skipped)
  { echo "$lines" | grep -vE '^tile_iso: ' |
      awk '/^TILE / { m = /MUTANT=/ } m { later = later $0 "\n"; next } { print } END { printf "%s", later }'
    echo "tile_iso: runs=$r pass=$p fail=$((r-p)) mutant-runs=$mr caught=$ca skipped=$sk"
    echo "tile_iso: $((r-p+mr-ca)) unexpected"; } > "$t/results_tile_iso.txt"
  part beu results_beu.txt > "$t/results_beu.txt"
  for f in "$t"/results_* "$t"/regress_summary.txt "$t"/coverage_*; do
    [ -s "$f" ] || { echo "assemble: $(basename "$f") is empty"; return 1; }
  done
  for f in "$t"/results_* "$t"/regress_summary.txt "$t"/coverage_*; do mv "$f" "$VER/$(basename "$f")"; done
  echo "result files written to verification/"
}
assemble() {
  local n s x step bad=0 open=0 src="" steps=() nf=0 no=0
  declare -A SS
  for n in "${UNITS[@]}"; do
    state_of $n; step=${U_STEP[$n]}
    case " ${steps[*]} " in *" $step "*) ;; *) steps+=($step);; esac
    case $ST in
      done) s=$(field $n status)
            x=$(field $n src); [ -z "$src" ] && src=$x
            [ "$x" = "$src" ] || { echo "refused: records made from different sources ($n)"; return 2; };;
      FAIL|HOLES) s=$ST; bad=1;;
      *) s=SKIP; open=1;;
    esac
    # the worst of the units of a step: FAIL > HOLES > SKIP > NOT VERIFIED > PASS
    case "${SS[$step]:-PASS}/$s" in
      */FAIL) SS[$step]=FAIL;; FAIL/*) ;; */HOLES) SS[$step]=HOLES;; HOLES/*) ;;
      */SKIP) SS[$step]=SKIP;; SKIP/*) ;; */"NOT VERIFIED") SS[$step]="NOT VERIFIED";; "NOT VERIFIED"/*) ;;
      *) SS[$step]=PASS;;
    esac
  done
  if [ $bad = 0 ] && [ $open = 0 ]; then write_results || return 1; else echo "not all units are done: no result files written"; fi
  echo; echo "summary (units, HEAD $HEAD):"
  for step in "${steps[@]}"; do
    printf '  %-17s %s\n' $step "${SS[$step]}"
    case "${SS[$step]}" in PASS) ;; SKIP|"NOT VERIFIED") no=$((no+1));; *) nf=$((nf+1));; esac
  done
  echo "failed: $nf, not verified or skipped: $no"
  if [ $nf -gt 0 ]; then echo "RESULT: FAIL"; return 1; elif [ $no -gt 0 ]; then echo "RESULT: INCOMPLETE"; return 3; fi
  echo "RESULT: PASS"; return 0
}
if [ $MODE = assemble ]; then assemble; exit $?; fi

# ---- one run at a time (the lock goes with the process, also a killed one)
mkdir -p "$U"
exec 8> "$U/lock"
flock -n 8 || { echo "refused: another run_units.sh holds $U/lock"; exit 2; }
for p in $(pgrep -f 'check\.sh' 2>/dev/null); do      # only a shell that runs the script, not a command that names it
  [ "$p" != $$ ] && tr '\0' '\n' < /proc/$p/cmdline 2>/dev/null | head -2 | grep -qE '(^|/)check\.sh$' || continue
  case "$(readlink /proc/$p/cwd)/" in "$ROOT"/*) echo "refused: check.sh is running (pid $p)"; exit 2;; esac
done
if [ $COMMIT = 1 ]; then
  [ -n "${UNIT_TRAILERS:-}" ] || [ -s "${UNIT_TRAILERS_FILE:-/nonexistent}" ] ||
    { echo "refused: set UNIT_TRAILERS or UNIT_TRAILERS_FILE (or --no-commit)"; exit 2; }
fi
# a run killed between its commit and its push (or a refused push): commits that only hold records are pushed now
if [ $COMMIT = 1 ] && [ "$HEAD" != "$ORIGIN" ] && git merge-base --is-ancestor origin/$BRANCH HEAD 2>/dev/null &&
   ! git diff --name-only origin/$BRANCH HEAD | grep -qv '^core-reset/verification/results_parts/'; then
  git push -q origin core-reset-v6 && ORIGIN=$HEAD || echo "PUSH FAILED (the commits stay local; going on)"
  ORIGIN=$HEAD
fi
refuse_dirty      # "HEAD is pushed" is looked at here only: the commits of the results move HEAD

# ---- import: steps of a check.sh run on commit $IMPORT, only where nothing that the unit hashes has changed
import() {
  local n step st f g paths p since res d ok
  git merge-base --is-ancestor "$IMPORT" HEAD 2>/dev/null || { echo "$IMPORT is not an ancestor of HEAD"; return 2; }
  since=$(git log -1 --format=%ct "$IMPORT")
  for n in compile neg_elab smoke formal_quick rtl_dcache_smoke equiv formal_adapters cl2_release soak_full soak_keep beu; do
    state_of $n; [ $ST = done ] && continue
    step=${U_STEP[$n]}
    paths="src Makefile build.sc .mill-version"
    for g in ${U_GRP[$n]}; do for p in $(unit_files $g); do
      case $p in scripts/steps.sh|scripts/units.sh) ;; *) paths="$paths core-reset/verification/$p";; esac
    done; done
    # sources, submodules and verification files: unchanged since that commit (committed or not)
    if ! git diff --quiet "$IMPORT" -- $paths || [ "$(git ls-tree $IMPORT | grep ' commit ')" != "$(git ls-tree HEAD | grep ' commit ')" ]; then
      echo "$n: not imported, its files changed since $IMPORT"; continue
    fi
    st=$(ls -t "$VER"/build/check/run.*/$step.status 2>/dev/null | head -1)
    [ -n "$st" ] && [ "$(cat "$st")" = PASS ] && [ "$(stat -c %Y "$st")" -gt "$since" ] ||
      { echo "$n: not imported, the last run of $step in build/check is not a PASS made after $IMPORT"; continue; }
    res=""
    case $n in
      neg_elab) res=results_neg_elab.txt;; equiv) res=results_equiv.txt;; formal_adapters) res=results_formal_adapters.txt;;
      cl2_release) res=results_cl2.txt;; beu) res=results_beu.txt;;
      soak_full) res="results_soak_FULL.log coverage_FULL.json";; soak_keep) res="results_soak_CFG_KEEP.log coverage_CFG_KEEP.json";;
    esac
    d=$(mktemp -d "$U/import.XXXXXX") || return 2
    ok=1
    for f in $res; do
      # the file of that run: written after the commit and committed
      [ -f "$VER/$f" ] && [ "$(stat -c %Y "$VER/$f")" -gt "$since" ] &&
        git ls-files --error-unmatch -- "core-reset/verification/$f" > /dev/null 2>&1 &&
        git diff --quiet HEAD -- "core-reset/verification/$f" && cp "$VER/$f" "$d/$f" || ok=0
    done
    [ $ok = 1 ] || { echo "$n: not imported, a result file of that run is missing or not committed"; continue; }
    hash_of $n
    write_record $n PASS 0 "$(grep '^DETAIL: ' "$VER/build/check/$step.log" 2>/dev/null | tail -1 | sed 's/^DETAIL: //')" \
      "$H" "$d" "imported from a check.sh run on $IMPORT" && { echo "$n: imported"; commit_record $n; }
  done
}
if [ $MODE = import ]; then import; exit $?; fi

# ---- leftovers of a killed run: its processes, its harness copies in src/, its copy of the sources
MARK="RUN_UNITS_TREE=$VER"
kill_marked() {
  local e p
  for e in /proc/[0-9]*/environ; do
    p=${e#/proc/}; p=${p%/environ}
    [ "$p" = $$ ] && continue
    { tr '\0' '\n' < "$e" | grep -qxF "$MARK"; } 2>/dev/null &&
      { echo "stopping process $p left by a killed run"; kill -KILL "$p" 2>/dev/null; }
  done
}
kill_marked
remove_left_copies
WFI_COPY=$WFI_UNIT_COPY "$VER/scripts/run_wfi_wake.sh" rmcopy 8>&- || echo "WARNING: could not remove $WFI_UNIT_COPY"

# ---- run
START=$SECONDS
declare -A TRIED      # units run by this invocation: status
CUR=""
stop_run() {
  trap '' INT TERM HUP
  [ -n "$CUR" ] && { echo "interrupted: stopping the unit (no record is written)"; kill_tree $CUR; sleep 3; kill_marked; remove_left_copies; }
  exit 130
}
trap stop_run INT TERM HUP
late() { [ -n "$MAXMIN" ] && [ $((SECONDS-START)) -ge $((MAXMIN*60)) ]; }
stamp_ok() {  # stamp_ok PRODUCT: present and made from the present sources of its producer
  local prod; prod=$(product_producer $1)
  product_present $1 || return 1
  hash_of $prod
  [ "$(cat "$U/stamps/$1" 2>/dev/null)" = "$H" ] && { [ "$H" != dirty ] || [ $DIRTY = 1 ]; }
}
met() {  # met PRODUCT
  if [ $1 = compiled ]; then state_of compile; [ $ST = done ]; else stamp_ok $1; fi
}
run_unit() {  # run_unit NAME: producers first; 0 done afterwards, 1 failed or not run, 4 out of time
  local n=$1 p prod
  for p in ${U_NEED[$n]}; do
    met $p && continue
    prod=$(product_producer $p)
    case "${TRIED[$prod]}" in
      "") ;;
      *) echo "UNIT $n: not run, $prod did not give $p (${TRIED[$prod]})"; return 1;;
    esac
    [ -f "$PARTS/$prod.txt" ] && echo "UNIT $n needs $p: running $prod again"
    run_unit $prod || return $?
    met $p || { echo "UNIT $n: not run, $p is missing after $prod"; return 1; }
  done
  run_one $n
}
run_one() {
  local n=$1 p d rc s detail t0 h0
  late && { echo "UNIT $n: not started, --max-minutes $MAXMIN"; return 4; }
  hashes_now
  hash_of $n; h0=$H
  d=$(mktemp -d "$U/work.XXXXXX") || return 1
  mkdir "$d/res" "$d/log" "$d/run"
  echo "UNIT $n: started $(date -u +%H:%M:%SZ) (about ${U_MIN[$n]} min), log $d/log/out"
  t0=$SECONDS
  ( export RUN_UNITS_TREE="$VER"; RES=$d/res; LOG=$d/log; RUN=$d/run; trap remove_left_copies EXIT; ${U_CMD[$n]} ) \
    > "$d/log/out" 2>&1 8>&- &
  CUR=$!
  wait $CUR; rc=$?
  CUR=""
  s=$(status_of "$d/log/out" $rc)
  detail=$(grep '^DETAIL: ' "$d/log/out" | tail -1 | sed 's/^DETAIL: //')
  hashes_now
  hash_of $n
  [ "$H" = "$h0" ] || { s=FAIL; detail="the sources changed during the run"; }
  write_record $n "$s" $((SECONDS-t0)) "$detail" "$h0" "$d/res"
  TRIED[$n]=$s
  echo "UNIT $n: $s ($((SECONDS-t0)) s) $detail"
  case "$s" in
    PASS|"NOT VERIFIED")
      mkdir -p "$U/stamps"
      for p in $PRODUCTS; do [ "$(product_producer $p)" = $n ] && echo "$h0" > "$U/stamps/$p"; done
      commit_record $n; return 0;;
  esac
  return 1
}

failed=0
for n in ${ONLY:-${UNITS[@]}}; do
  state_of $n
  [ $ST = done ] && continue
  [ -n "${TRIED[$n]}" ] && continue
  run_unit $n; rc=$?
  [ $rc = 4 ] && break
  [ $rc = 0 ] || failed=$((failed+1))
done
echo
table
if [ $failed -gt 0 ]; then echo "RESULT: FAIL ($failed unit(s) failed or not run)"; exit 1; fi
for n in ${ONLY:-${UNITS[@]}}; do state_of $n; [ $ST = done ] || { echo "RESULT: units left, run again"; exit 3; }; done
echo "RESULT: all units done; next: scripts/run_units.sh --assemble"

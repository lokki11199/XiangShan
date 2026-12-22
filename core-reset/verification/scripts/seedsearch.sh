#!/bin/bash
# Seed search for the mutants that simulation hits only now and then: finds the first 5 catching scen:seed
# (scenarios 2 and 5, seeds 1..60; GATE_MUTANT_NO_HOLDB: SCEN 2) and writes scripts/rare_seeds.txt, one line per configuration and mutant:
#   <FULL|CFG_KEEP> <MUTANT> <scen:seed> <scen:seed> ...      (read by scripts/regress.sh)
# The seeds depend on the model and on the Verilator version (v5 lists are not valid): run this before the first
# regression on a new machine / version, commit the new file and put it in the results and the PDF.
#   MUTANTS="M1 CFG_KEEP:M2 ..."   overrides the list; an item is MUTANT (both configurations) or CFG:MUTANT
#   (CFG: FULL | CFG_KEEP). Entries of other mutants stay in the file. A mutant without a catching seed gets a
#   line without seeds (regress.sh prints SKIPPED: a hole, report it).
#   JOBS=n simulations in parallel (default 3); the result is the first 5 catching runs in scen, seed order,
#   whatever JOBS is. A catch is an error of a design checker (lib.sh real_error).
cd "$(dirname "$0")/.."
. scripts/lib.sh
OUT=scripts/rare_seeds.txt
DEFAULT="GATE_MUTANT_CUT_A+NO_CTRL_ASSERT QUIESCE_MUTANT_NO_WBQ_WAIT+NO_CTRL_ASSERT QUIESCE_MUTANT_NO_BLOCK QUIESCE_MUTANT_NO_BLOCK+NO_CTRL_ASSERT QUIESCE_MUTANT_NO_MP_WAIT GATE_MUTANT_NO_HOLDB CTRL_MUTANT_NO_L1_IDLE"
mkdir -p build; TMP=$(mktemp -d build/seedsearch.XXXXXX) || exit 1   # not removed
NEW=$TMP/new
try() {  # FILE DEFINES SCEN SEED: FILE gets SCEN:SEED if the run catches the mutant, else it is empty
  local out rc
  out=$(timeout 300 scripts/run.sh $3 $4 "$2" 2>&1); rc=$?
  : > $1
  { [ $rc = 124 ] || echo "$out" | real_error; } && echo "$3:$4" > $1
}
rc_all=0; NITEM=0
for ITEM in ${MUTANTS:-$DEFAULT}; do
  case "$ITEM" in
    *:*) CFGS=${ITEM%%:*}; M=${ITEM#*:} ;;
    *)   CFGS="FULL CFG_KEEP"; M=$ITEM ;;
  esac
  for N in $CFGS; do
    C=$N; [ "$N" = FULL ] && C=""
    D=$C${C:++}$M
    SCS="2 5"; case "$M" in GATE_MUTANT_NO_HOLDB) SCS="2";; esac
    # a failed build is not a mutant without catching seeds: keep the old entry and report
    build "$D" || { echo "BUILD-FAILED $N $M"; rc_all=1; clean_obj "$D"; continue; }
    NITEM=$((NITEM+1)); H=$TMP/$NITEM; mkdir $H; FILES=(); i=0; found=()
    for S in $SCS; do for SEED in $(seq 1 60); do
      i=$((i+1)); FILES+=("$H/$i"); pool; try "$H/$i" "$D" $S $SEED &
      # look at the results after every block of 12 runs
      if [ $((i % 12)) = 0 ]; then
        wait; found=($(cat "${FILES[@]}")); [ ${#found[@]} -ge 5 ] && break 2
      fi
    done; done
    wait; found=($(cat "${FILES[@]}"))
    echo "$N $M ${found[*]:0:5}" | sed 's/ $//' | tee -a $NEW
    clean_obj "$D"
  done
done
# merge: old entries of the mutants not searched this time stay
[ -f $NEW ] || exit $rc_all
{ [ -f $OUT ] && awk 'NR == FNR { k[$1 " " $2] = 1; next } !(($1 " " $2) in k)' $NEW $OUT; cat $NEW; } > $OUT.tmp && mv $OUT.tmp $OUT
exit $rc_all

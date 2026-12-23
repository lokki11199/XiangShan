#!/bin/bash
# Full regression (v6, TESTPLAN 5.3) over the two configurations of CoreResetKeepL1: "" = FULL (the default) and
# CFG_KEEP; CFG=FULL / CFG=CFG_KEEP in the result lines. Every run prints one line; a correct design gives
# RESULT: PASS everywhere, the naive reset and every mutant run must report an error of a design checker (a line
# with only "ERROR: bench:" errors is marked BENCH-ONLY and is not a catch; BUILD-FAILED is not a catch).
#   design runs, per configuration (95 + 3 naive):
#   - random traffic: scenarios 1-3 x seeds 1-15, and with +SLOW x seeds 1-5
#   - SCEN 5: the procedure starts while a transaction of each class is in flight (10 seeds)
#   - SCEN 6-10 x seeds 1-5: directed Probes, long debug hold, sequences in a row, request dropped / raised in
#     every state, stream of Probes
#   - SCEN 4: the naive reset (errors expected, 3 seeds)
#   mutant runs: FULL 149, CFG_KEEP 164; the rare mutants (simulation hits them only with some seeds) run on the
#   scen:seed lists of scripts/rare_seeds.txt (made by scripts/seedsearch.sh on this Verilator version)
#   JOBS=n           simulations in parallel (default 3); the order of the output lines does not depend on it
#   RESUME=<file>    a run already listed in this earlier results file is not repeated (its line is copied)
#   SKIP_DESIGN=1 / SKIP_MUTANTS=1: only the other half
#   REG_GROUPS=a-b   only the groups a..b (a group = one set of defines, numbered in the order of this file: 1, 2
#                    are the design runs); the outputs of all the ranges concatenate to the full output
# Every core-side model drives random outputs for 1..4 cycles after the core reset is asserted (reset domain
# crossing); the isolation must hide them.
# One Verilator build at a time: all runs of one set of defines are queued, built once, then run in parallel.
# The lines of the runs are collected in a new directory build/regress.XXXXXX (not removed).
cd "$(dirname "$0")/.."
. scripts/lib.sh
RARE=scripts/rare_seeds.txt
mkdir -p build; TMP=$(mktemp -d build/regress.XXXXXX) || exit 1
cfgname() { case "$1" in "") echo FULL;; *) echo "$1";; esac; }
Q=()     # queued runs of one set of defines: "KEY|SCEN|SEED|PLUSARGS"
NRUN=0   # number of the run, names its line file
run() {  # CFG SCEN SEED [DEFINES] [PLUSARGS]   (queue)
  local N; N=$(cfgname "$1")
  Q+=("CFG=$N SCEN=$2 SEED=$3 ${5:+$5 }${4:+MUTANT=$4 }:|$2|$3|$5")
}
one() {  # DEFINES KEY SCEN SEED PLUSARGS
  local out rc R mark=""
  out=$(timeout 600 scripts/run.sh $3 $4 "$1" $5 2>&1); rc=$?
  R=$(echo "$out" | grep -E "^RESULT|TIMEOUT|%Error|ERROR|^final" | grep -v "Verilog \$stop")
  echo "$R" | grep -q "ERROR: bench:" && ! echo "$R" | real_error && mark="BENCH-ONLY "
  [ $rc = 124 ] && mark="TIMEOUT(600s) "
  R=$(echo "$R" | tr '\n' ' ' | cut -c1-300)
  echo "$2 $mark$R"
}
GRP=0
group_on() { [ -z "$REG_GROUPS" ] || { [ $GRP -ge ${REG_GROUPS%-*} ] && [ $GRP -le ${REG_GROUPS#*-} ]; }; }
flush() {  # DEFINES: build once, run the queued runs in parallel, print their lines in queue order
  GRP=$((GRP+1)); group_on || { Q=(); return; }
  local D=$1 built="" K S SEED P E F FILES=()
  for E in "${Q[@]}"; do
    IFS='|' read -r K S SEED P <<< "$E"
    NRUN=$((NRUN+1)); F=$TMP/$NRUN; FILES+=("$F")
    if [ -n "$RESUME" ] && [ -f "$RESUME" ] && grep -qF -- "$K" "$RESUME"; then grep -F -- "$K" "$RESUME" | head -1 > $F; continue; fi
    if [ -z "$built" ]; then if build "$D"; then built=ok; else built=fail; fi; fi
    if [ $built = fail ]; then echo "$K BUILD-FAILED" > $F; continue; fi
    pool; one "$D" "$K" $S $SEED "$P" > $F &
  done
  wait
  cat "${FILES[@]}"
  Q=()
  clean_obj "$D"
}
mut() {  # CFG MUTANT "SCEN..." [SEEDS]: the mutant on each listed scenario, seeds 1-3 by default
  local C=$1 M=$2 SC=$3 SEEDS=${4:-1 2 3} S SEED
  for S in $SC; do for SEED in $SEEDS; do run "$C" $S $SEED $M; done; done
  flush "$C${C:++}$M"
}
rare() {  # CFG MUTANT: scen:seed list from scripts/rare_seeds.txt
  local C=$1 M=$2 L P N; N=$(cfgname "$C")
  L=$(awk -v c="$N" -v m="$M" '$1 == c && $2 == m { for (i = 3; i <= NF; i++) printf "%s ", $i }' $RARE 2>/dev/null)
  if [ -z "$L" ]; then GRP=$((GRP+1)); group_on && echo "CFG=$N MUTANT=$M : SKIPPED (no entry in $RARE, run scripts/seedsearch.sh)"; return; fi
  for P in $L; do run "$C" ${P%%:*} ${P##*:} $M; done
  flush "$C${C:++}$M"
}
if [ -z "$SKIP_DESIGN" ]; then
  for C in "" CFG_KEEP; do
    for S in 1 2 3; do for SEED in $(seq 1 15); do run "$C" $S $SEED; done; done
    for S in 1 2 3; do for SEED in $(seq 1 5); do run "$C" $S $SEED "" +SLOW; done; done
    for SEED in $(seq 1 10); do run "$C" 5 $SEED; done
    for S in 6 7 8 9 10; do for SEED in $(seq 1 5); do run "$C" $S $SEED; done; done
    for SEED in 1 2 3; do run "$C" 4 $SEED; done
    flush "$C"
  done
fi
[ -n "$SKIP_MUTANTS" ] && exit 0
# ---- mutants (each run must report an error)
NCA=NO_CTRL_ASSERT
for C in "" CFG_KEEP; do
  # quiet flag of the gates, the drain
  mut "$C" GATE_MUTANT_ALWAYS_QUIET 2
  mut "$C" GATE_MUTANT_ALWAYS_QUIET+$NCA 5
  mut "$C" CTRL_MUTANT_NO_DRAIN "2 6"
  mut "$C" CTRL_MUTANT_NO_DRAIN+$NCA "2 6"
  mut "$C" CTRL_MUTANT_NO_FE_WAIT 2
  # isolation of the TileLink edges (NO_ISO_D cannot be seen in simulation: P15, L1, L2), isolate and hold-B
  for M in GATE_MUTANT_NO_ISO_A GATE_MUTANT_NO_ISO_C GATE_MUTANT_NO_ISO_E; do mut "$C" $M 2; done
  mut "$C" GATE_MUTANT_NO_ISO_B 6
  mut "$C" GATE_MUTANT_NO_HOLDB 6
  for M in CTRL_MUTANT_ISO_LATE CTRL_MUTANT_ISO_EARLY_DROP CTRL_MUTANT_NO_ISO_LEAD; do mut "$C" $M+$NCA 2; done
  mut "$C" CTRL_MUTANT_STALE_QUIET 6
  mut "$C" CTRL_MUTANT_LATE_HOLDB 6
  mut "$C" CTRL_MUTANT_NO_EARLY_BLOCK "2 5"
  mut "$C" CTRL_MUTANT_NO_EARLY_QUIET "2 5"
  mut "$C" CTRL_MUTANT_RESET_EARLY "3 7"
  # wiring and sequencing
  mut "$C" CTRL_MUTANT_LATE_HART_IN_RESET 1
  mut "$C" CTRL_MUTANT_IN_RESET_WIDE 1
  mut "$C" CTRL_MUTANT_BUSY_GAP 8
  mut "$C" CTRL_MUTANT_RELEASE_REQ_LOST 9
  mut "$C" CTRL_MUTANT_QUIESCE_WAITS_ALL 10
  # the two quiesce conditions; NO_MQ_WAIT: directed case C16 of SCEN 5
  mut "$C" CTRL_MUTANT_NO_MISS_WAIT 5
  mut "$C" QUIESCE_MUTANT_NO_MQ_WAIT 5
  mut "$C" CTRL_MUTANT_BLOCK_DROPPED_IN_ISO 2
  # rare in simulation: these seeds hit them (scripts/seedsearch.sh)
  rare "$C" GATE_MUTANT_CUT_A+$NCA
  rare "$C" QUIESCE_MUTANT_NO_WBQ_WAIT+$NCA
  rare "$C" QUIESCE_MUTANT_NO_BLOCK
  rare "$C" QUIESCE_MUTANT_NO_BLOCK+$NCA
  rare "$C" QUIESCE_MUTANT_NO_MP_WAIT
  rare "$C" GATE_MUTANT_NO_HOLDB
  rare "$C" CTRL_MUTANT_NO_L1_IDLE   # the union of NO_WBQ_WAIT and NO_MP_WAIT: as rare as they are
done
# FULL: Probes answered by the gate from sIso to sRelease only, tags and meta cleared with the core
mut "" GATE_MUTANT_NO_ACKB "2 6"
mut "" NOKEEP_MUTANT_META_KEPT "2 6"
mut "" GATE_MUTANT_ACK_PARAM "6 7"
mut "" GATE_MUTANT_ACK_IN_DRAIN 6
# KEEP: meta / error / tag on the tile reset, accesses of the surviving arrays masked by freeze
mut CFG_KEEP META_MUTANT_CORE_RESET 2
mut CFG_KEEP META_MUTANT_CORE_RESET+NO_FREEZE_CHECK "2 6 7"
for M in TAG_MUTANT_CORE_RESET FREEZE_MUTANT_NO_SRAM_MASK FREEZE_MUTANT_NO_READ_MASK CTRL_MUTANT_LATE_FREEZE; do mut CFG_KEEP $M "2 6"; done

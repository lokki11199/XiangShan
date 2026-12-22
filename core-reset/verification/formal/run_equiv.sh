#!/usr/bin/env bash
# Formal equivalence: Chisel RTL (rtl/) vs hand-written models, 4 miters of formal/eq_chisel.sv (TESTPLAN section 4.4).
# usage: formal/run_equiv.sh [elab_outdir]     (default /home/user/XiangShan/build/core_reset_elab)
# For every miter: sby bmc (depth 30, smtbmc/yices) and sby prove (abc pdr). One result line per miter.
# Exit code = number of miters for which bmc or prove did not end in PASS (0 = all equivalent).
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
VER=$(cd "$HERE/.." && pwd)
ELAB=${1:-/home/user/XiangShan/build/core_reset_elab}
DEPTH=${DEPTH:-30}
set +u; . "$VER/scripts/env.sh"; set -u

MODS="CoreResetCtrl TLQuiesceGate_c_full TLQuiesceGate_c_keep TLQuiesceGate_ul"
need_extract=0
for f in $MODS; do
  [ -s "$VER/rtl/$f.sv" ] || need_extract=1
done
if [ $need_extract = 1 ]; then
  python3 "$VER/scripts/extract_rtl.py" "$ELAB" "$VER/rtl" || exit 255
fi

# only the files of these miters, not whatever else lies in rtl/
RTL=$(for f in $MODS; do echo "$VER/rtl/$f.sv"; done; ls "$VER"/rtl/TLMonitor_stubs.sv 2>/dev/null)
cd "$HERE" || exit 255

# run_sby <name> <mode> <top> <chparam-or-empty>; prints "RESULT seconds"
run_sby() {
  local name=$1 mode=$2 top=$3 chp=$4 t0 t1 rc res engine
  if [ "$mode" = bmc ]; then
    engine="smtbmc yices"; local opts="mode bmc
depth $DEPTH"
  else
    engine="abc pdr"; local opts="mode prove"
  fi
  {
    echo "[options]"; echo "$opts"; echo "multiclock off"
    echo "[engines]"; echo "$engine"
    echo "[script]"
    echo "read -formal -sv -DSYNTHESIS -DFORMAL $(for f in $RTL; do printf '%s ' "$(basename "$f")"; done) cr_ctl_models.sv eq_chisel.sv"
    [ -n "$chp" ] && echo "chparam -set $chp $top"
    echo "prep -top $top"
    # the out-of-range positions of a packed array index ($shiftx) become 'x when mapped to gates and abc takes no
    # x: map here and make them free values (more behaviours, not fewer)
    echo "flatten; techmap; opt -fast; setundef -anyseq"
    echo "[files]"
    for f in $RTL; do echo "$f"; done
    echo "$VER/model/cr_ctl_models.sv"
    echo "$HERE/eq_chisel.sv"
  } > "$HERE/sby_${name}_${mode}.sby"
  t0=$(date +%s.%N)
  sby -f "$HERE/sby_${name}_${mode}.sby" > "$HERE/sby_${name}_${mode}.log" 2>&1
  rc=$?
  t1=$(date +%s.%N)
  case $rc in 0) res=PASS ;; 2) res=FAIL ;; 4) res=TIMEOUT ;; *) res="ERROR($rc)" ;; esac
  printf '%s %.1fs' "$res" "$(echo "$t1 - $t0" | bc -l)"
  [ "$res" = PASS ] && return 0 || return 1
}

fails=0
while IFS='|' read -r name top chp; do
  b=$(run_sby "$name" bmc "$top" "$chp"); rb=$?
  p=$(run_sby "$name" prove "$top" "$chp"); rp=$?
  printf '%-15s bmc%d: %-16s prove: %s\n' "$name" "$DEPTH" "$b" "$p"
  [ $rb -ne 0 ] || [ $rp -ne 0 ] && fails=$((fails + 1))
done <<LIST
ctrl|eq_ctrl|
gate_c_full|eq_gate_c|ANSWER 1
gate_c_keep|eq_gate_c|ANSWER 0
gate_ul|eq_gate_ul|
LIST
echo "failed miters: $fails"
exit $fails

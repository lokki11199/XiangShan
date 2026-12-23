#!/bin/bash
# Wake-up of the gated Core+L2 clock by the core-only reset (TESTPLAN 7.3): RTL of XSNoCTop of a temporary copy of
# the sources with the msip/mtip fix (WFIClockGate does not elaborate without it, upstream), XSTileWrap replaced by a
# stub with the real CoreResetCtrl; bench tb_rtl/wfi_wake_tb.sv. The fix is never made in src/ of the branch.
#
#   scripts/run_wfi_wake.sh elab            copy (git worktree of HEAD), Chisel, firtool (separate processes), RTL into
#                                           build/wfi/rtl, E4, remove the copy       (~9 GB peak, one job on the machine)
#   scripts/run_wfi_wake.sh run <W0..W4> [WM1|WM2]     one run, one line
#   scripts/run_wfi_wake.sh e4              E4 alone on build/wfi/rtl
#   scripts/run_wfi_wake.sh all             elab if there is no RTL, E4, W0..W4, WM1 on W2 and W3, WM2 on W1;
#                                           last line `wfi_wake: N unexpected` (exit code N)
#   lines: WFI CFG=copy CASE=<W> SEED=1 [MUTANT=<WMn>] : RESULT: PASS|FAIL <reason>
# env: WFI_COPY (the copy, default $TMPDIR/wfi_wt), WFI_CONFIG (XSNoCTopMinimalConfig), JVM_XMX (7G)
cd "$(dirname "$0")/.." || exit 2
V=$PWD
ROOT=$(cd ../.. && pwd)
. scripts/env.sh
B=$ROOT/build/wfi
RTL=$B/rtl
COPY=${WFI_COPY:-${TMPDIR:-/tmp}/wfi_wt}
CONFIG=${WFI_CONFIG:-XSNoCTopMinimalConfig}
export COURSIER_REPOSITORIES="${COURSIER_REPOSITORIES:-ivy2Local|https://maven-central.storage-download.googleapis.com/maven2|central}"

firtool_bin() { local f; f=$(ls -d ~/.cache/llvm-firtool/*/bin/firtool 2>/dev/null | tail -1); echo "${f:-firtool}"; }
submodules() { git -C "$ROOT" config -f .gitmodules --get-regexp '\.path$' | awk '$2 != "ready-to-run" {print $2}'; }

make_copy() {
  [ -e "$COPY" ] && return 0      # an existing copy is used as it is: its diff is checked below
  git -C "$ROOT" worktree add --detach "$COPY" HEAD > /dev/null || return 1
  local sm f
  for sm in $(submodules); do
    rmdir "${COPY:?}/${sm:?}" && ln -s "$ROOT/$sm" "$COPY/$sm" || return 1
  done
  mkdir -p "$COPY/ready-to-run"
  for f in riscv64-nemu-interpreter-dual-so riscv64-nemu-interpreter-so riscv64-spike-so; do : > "$COPY/ready-to-run/$f"; done
  [ -f "$ROOT/.mill-jvm-opts" ] && cp "$ROOT/.mill-jvm-opts" "$COPY/"
  python3 - "$COPY/src/main/scala/top/XSNoCTop.scala" <<'EOF' || return 1
import sys
p = sys.argv[1]
s = open(p).read()
for i in (0, 1):
    old = "        core_with_l2.clintIntNode.get.out.head._1(%d)\n" % i
    if s.count(old) != 1:
        sys.exit("XSNoCTop.scala: the line of clintIntNode %d is not there" % i)
    s = s.replace(old, "        wrapper.asInstanceOf[L].clintIntNode.get.out.head._1(%d)\n" % i)
open(p, "w").write(s)
EOF
  cp "$V/elab/wfi_copy.yml" "$COPY/core-reset/verification/elab/wfi_copy.yml"
}

remove_copy() {
  local sm
  [ -e "$COPY" ] || return 0
  # the links first: nothing of the main tree may be reachable from the directory that is removed
  for sm in $(submodules); do [ -L "${COPY:?}/${sm:?}" ] && rm -f "${COPY:?}/${sm:?}"; done
  git -C "$ROOT" worktree remove --force "${COPY:?}"
}

elab() {
  local n rc
  # a copy made by this run is removed whatever happens (failure, interrupt)
  [ -e "$COPY" ] || trap remove_copy EXIT
  make_copy || { echo "elab: cannot make the copy $COPY"; return 1; }
  n=$(git -C "$COPY" diff --numstat -- src | awk '{a+=$1; d+=$2; f+=1} END {print f" "a" "d}')
  [ "$n" = "1 2 2" ] || { echo "elab: the copy differs from HEAD in '$n' (files, +, -), expected 1 2 2"; return 1; }
  mkdir -p "$B"
  git -C "$COPY" diff -- src > "$B/copy.diff"
  local S=$COPY/build/wfi/rtl
  if [ ! -f "$S/XSTop.fir" ]; then
    ( cd "$COPY" && make verilog CONFIG="$CONFIG" YAML_CONFIG=core-reset/verification/elab/wfi_copy.yml \
        BUILD_DIR=./build/wfi JVM_XMX=${JVM_XMX:-7G} TIME_CMD= FIRTOOL=/bin/false ) > "$B/chisel.log" 2>&1
    [ -f "$S/XSTop.fir" ] || { echo "elab: Chisel failed, see $B/chisel.log"; return 1; }
  fi
  "$(firtool_bin)" "$S/XSTop.fir" -warn-on-unprocessed-annotations -output-annotation-file "$S/circt.anno.json" \
    --repl-seq-mem --repl-seq-mem-file=XSTop.sv.conf -O=release --disable-annotation-unknown \
    --lowering-options=explicitBitcast,disallowLocalVariables,disallowPortDeclSharing,locationInfoStyle=none \
    --ignore-read-enable-mem --split-verilog -o="$S" > "$B/firtool.log" 2>&1
  rc=$?
  [ $rc -eq 0 ] || { echo "elab: firtool failed (rc $rc), see $B/firtool.log"; return 1; }
  rm -rf "$RTL"
  python3 scripts/wfi_wake.py extract "$S" "$RTL" || return 1
  python3 scripts/wfi_wake.py e4 "$RTL"; rc=$?
  remove_copy
  return $rc
}

one() {  # one CASE [MUTANT]: prints the result line; return 0 = as expected
  local cs=$1 mut=$2 tag D top res bad
  tag="WFI CFG=copy CASE=$cs SEED=1${mut:+ MUTANT=$mut}"
  [ -f "$RTL/XSTop.sv" ] || { echo "$tag : RESULT: FAIL ERROR no RTL in $RTL (run elab first)"; return 1; }
  D=build/wfi_wake${mut:+_$mut}
  # the unchanged design is built once and used for every case
  if [ -n "$mut" ] || [ ! -x "$D/obj/Vwfi_wake_tb" ] || [ tb_rtl/wfi_wake_tb.sv -nt "$D/obj/Vwfi_wake_tb" ] \
     || [ scripts/wfi_wake.py -nt "$D/obj/Vwfi_wake_tb" ] || [ "$RTL/XSTop.sv" -nt "$D/obj/Vwfi_wake_tb" ]; then
    rm -rf "$D"; mkdir -p "$D/gen" "$D/dut"
    python3 scripts/wfi_wake.py gen "$RTL" "$D/gen" > "$D/gen.log" 2>&1 ||
      { echo "$tag : RESULT: FAIL ERROR generator: $(tail -1 "$D/gen.log")"; return 1; }
    local f
    for f in "$RTL"/*.sv "$RTL"/*.v; do
      [ -f "$f" ] && sed '/^\/\/ ----- 8< ----- FILE "firrtl_black_box_resource_files.f"/,$d' "$f" > "$D/dut/$(basename "$f")"
    done
    if [ -n "$mut" ]; then
      local p; p=$(python3 scripts/wfi_wake.py mutant "$mut" "$RTL/XSTop.sv" "$D/dut/XSTop.sv") ||
        { echo "$tag : ${p:-SKIPPED (patch failed)}"; rm -rf "$D"; return 1; }
    fi
    verilator --binary --timing -j ${VJ:-4} -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL \
      -Wno-UNUSEDPARAM -Wno-BLKSEQ -Wno-MULTIDRIVEN -Wno-CASEINCOMPLETE -Wno-PINMISSING -Wno-LATCH -Wno-UNOPTFLAT \
      -Wno-PROCASSINIT -Wno-IMPORTSTAR -Wno-INITIALDLY -Wno-UNDRIVEN -Wno-VARHIDDEN -Wno-TIMESCALEMOD \
      -I"$D/gen" -I"$D/dut" --top-module wfi_wake_tb -Mdir "$D/obj" \
      "$D"/dut/*.*v "$D/gen/stub_XSTileWrap.sv" tb_rtl/wfi_wake_tb.sv > "$D/build.log" 2>&1 ||
      { echo "$tag : RESULT: FAIL ERROR Verilator build ($D/build.log: $(grep -m1 '%Error' "$D/build.log"))"; return 1; }
  fi
  timeout 600 "$D/obj/Vwfi_wake_tb" +CASE=$cs > "$D/run_$cs.log" 2>&1
  res=$(grep -E '^RESULT:' "$D/run_$cs.log" | tail -1)
  bad=$(grep -E 'Assertion failed|%Error' "$D/run_$cs.log" | head -1)
  [ -z "$res" ] && res="RESULT: FAIL no RESULT line"
  if [ -z "$mut" ]; then
    echo "$tag : $res${bad:+ ($bad)}"
    grep '^W0IRQ:' "$D/run_$cs.log" | sed 's/^W0IRQ:/  W0 wake by interrupts (informative):/'
    [ "$res" = "RESULT: PASS" ] && [ -z "$bad" ]
  else
    local out rc=0
    if [ "$res" = "RESULT: PASS" ] && [ -z "$bad" ]; then out="RESULT: PASS (NOT CAUGHT)"; rc=1
    # only a check of the bench on the design counts: no RESULT line or the watchdog of the bench is not a catch
    elif echo "$res" | grep -qE '^RESULT: FAIL W[0-9]'; then out="$res (CAUGHT)"
    else out="$res (NOT CAUGHT: the bench did not reach its check)"; rc=1; fi
    echo "$tag : $out"
    return $rc
  fi
}

case "${1:-}" in
elab) elab ;;
rmcopy) remove_copy; git -C "$ROOT" worktree prune ;;    # the copy left by a killed run
e4) python3 scripts/wfi_wake.py e4 "$RTL" ;;
run) [ -n "$2" ] || { sed -n '2,16p' "$0"; exit 2; }
     one "$2" "$3"; rc=$?; [ -n "$3" ] && rm -rf "build/wfi_wake_$3"; exit $rc ;;
all)
  n=0
  [ -f "$RTL/XSTop.sv" ] || elab || { echo "wfi_wake: 1 unexpected"; exit 1; }
  python3 scripts/wfi_wake.py e4 "$RTL" || n=$((n+1))
  for c in W0 W1 W2 W3 W4; do one $c || n=$((n+1)); done
  # the build of a mutant is removed after its runs
  for c in W2 W3; do one $c WM1 || n=$((n+1)); done; rm -rf build/wfi_wake_WM1
  one W1 WM2 || n=$((n+1)); rm -rf build/wfi_wake_WM2
  echo "wfi_wake: $n unexpected"
  exit $n
  ;;
*) sed -n '2,16p' "$0"; exit 2 ;;
esac

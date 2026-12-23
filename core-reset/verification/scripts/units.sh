# The units of the resumable full check (sourced by run_units.sh, after steps.sh).
#   unit NAME STEP MINUTES "NEEDED PRODUCTS" "FILE GROUPS" FUNCTION [ARGS]
# STEP: the step of check.sh the unit is a part of. MINUTES: estimate. A product is something in build/ that a unit
# makes and another one needs (see product_producer / product_present). The file groups select what is hashed
# (unit_files). The order of the table is the order of the run and of the assembled result files.
UNITS=()
declare -A U_STEP U_MIN U_NEED U_GRP U_CMD
unit() { local n=$1; UNITS+=("$n"); U_STEP[$n]=$2; U_MIN[$n]=$3; U_NEED[$n]=$4; U_GRP[$n]=$5; shift 5; U_CMD[$n]="$*"; }

unit compile          compile          5 ""                 "elab"        u_step compile
unit elab_gates       elab_modules     2 "compiled"         "elab rtlm"   u_elab_gates
unit dcache_elab_full elab_modules    14 "compiled"         "elab dcache" u_dcache_elab full
unit dcache_elab_keep elab_modules    13 "compiled"         "elab dcache" u_dcache_elab keep
unit neg_elab         neg_elab         2 "compiled"         "elab neg"    u_step neg_elab
unit ident_modules    ident_modules   11 "compiled"         "elab ident"  u_step ident_modules
unit smoke            smoke            4 ""                 "bench smoke" u_step smoke
unit formal_quick     formal_quick     1 ""                 "formal"      u_step formal_quick
unit rtl_dcache_smoke rtl_dcache_smoke 5 "velab_full"       "elab dcache" u_rtl_smoke
for c in f k; do
  unit formal_${c}_prove formal        4 ""                 "formal"      u_formal $c prove
  unit formal_${c}_cover formal        5 ""                 "formal"      u_formal $c cover
  unit formal_${c}_mut1  formal        8 ""                 "formal"      u_formal $c mutants 1-10
  unit formal_${c}_mut2  formal        8 ""                 "formal"      u_formal $c mutants 11-20
  unit formal_${c}_mut3  formal        8 ""                 "formal"      u_formal $c mutants 21-99
done
unit formal_adapters  formal           3 ""                 "formal"      u_adapters
unit equiv            equiv            5 ""                 "equiv"       u_step equiv
for c in FULL KEEP; do
  l=$(echo $c | tr 'A-Z' 'a-z')
  unit rtl_dcache_${l}_d12  rtl_dcache 10 "velab_$l"        "elab dcache suite" u_suite $c design 12
  unit rtl_dcache_${l}_d3r  rtl_dcache  8 "velab_$l"        "elab dcache suite" u_suite $c design 3rm
done
for c in FULL KEEP; do
  l=$(echo $c | tr 'A-Z' 'a-z')
  unit rtl_dcache_${l}_mut1 rtl_dcache  9 "velab_$l"        "elab dcache suite" u_suite $c mutants 1-4
  unit rtl_dcache_${l}_mut2 rtl_dcache  9 "velab_$l"        "elab dcache suite" u_suite $c mutants 5-8
  unit rtl_dcache_${l}_mut3 rtl_dcache  7 "velab_$l"        "elab dcache suite" u_suite $c mutants 9-99
done
unit cl2_release      cl2_release      8 "compiled"         "elab cl2"    u_step cl2_release
unit regress_design_full regress       4 ""                 "bench regress" u_regress 1-1
unit regress_design_keep regress       4 ""                 "bench regress" u_regress 2-2
unit regress_mut1     regress          5 ""                 "bench regress" u_regress 3-22
unit regress_mut2     regress          5 ""                 "bench regress" u_regress 23-42
unit regress_mut3     regress          5 ""                 "bench regress" u_regress 43-62
unit regress_mut4     regress          5 ""                 "bench regress" u_regress 63-9999
unit soak_full        soak             5 ""                 "bench soak"  u_soak FULL
unit soak_keep        soak             5 ""                 "bench soak"  u_soak CFG_KEEP
for c in off full keep; do
  unit noc_chisel_$c  elab_noc         5 "compiled"         "elab noc"    u_noc_chisel $c
  unit noc_firtool_$c elab_noc         9 "fir_$c"           "elab noc"    u_noc_firtool $c
done
unit ident_xsnoctop   ident_xsnoctop   2 "rtl_off"          "elab noc ident" u_step ident_xsnoctop
unit wfi_elab         wfi_wake        16 "compiled"         "elab wfi"    u_wfi_elab
unit wfi_runs         wfi_wake        10 "wfirtl"           "elab wfi"    u_wfi_runs
unit tile_iso_full    tile_iso         8 "rtl_full"         "elab noc tile" u_tile full
unit tile_iso_keep    tile_iso         9 "rtl_keep"         "elab noc tile" u_tile keep
unit beu              beu              3 "rtl_full rtl_keep" "elab noc beu" u_step beu

# ---- hashed files: src/, the submodules and the build files for every unit, plus its groups (tracked files only,
# no *.md and no results); paths relative to verification/
unit_files() {
  case $1 in
    elab)    echo "scripts/steps.sh scripts/units.sh scripts/env.sh scripts/mill_retry.sh";;
    rtlm)    echo "rtl scripts/extract_rtl.py elab";;
    dcache)  echo "elab tb_rtl model scripts/run_rtl_dcache.sh scripts/elab_struct.py";;
    suite)   echo "scripts/rtl_dcache_suite.sh scripts/lib.sh";;
    neg)     echo "elab scripts/run_neg_elab.sh";;
    ident)   echo "elab scripts/make_ident_ref.sh scripts/rtl_normalize.py";;
    bench)   echo "model tb scripts/run.sh scripts/lib.sh";;
    smoke)   echo "scripts/smoke.sh";;
    regress) echo "scripts/regress.sh scripts/regress_summary.py scripts/rare_seeds.txt";;
    soak)    echo "scripts/soak.sh scripts/coverage.py";;
    formal)  echo "formal model";;
    equiv)   echo "formal/eq_chisel.sv formal/run_equiv.sh model rtl scripts/extract_rtl.py scripts/env.sh";;
    cl2)     echo "elab tb_rtl/cl2_tb.sv scripts/run_cl2.sh";;
    noc)     echo "elab scripts/elab_struct.py";;
    wfi)     echo "elab tb_rtl/wfi_wake_tb.sv scripts/run_wfi_wake.sh scripts/wfi_wake.py";;
    tile)    echo "tb_rtl/tile_iso_tb.sv tb_rtl/tile_iso_allow.txt scripts/run_tile_iso.sh scripts/make_stubs.py scripts/tile_mutants.py";;
    beu)     echo "tb_rtl/beu_tb.sv scripts/run_beu.sh scripts/make_stubs.py scripts/tile_mutants.py";;
  esac
}

# ---- products
PRODUCTS="compiled velab_full velab_keep fir_off fir_full fir_keep rtl_off rtl_full rtl_keep wfirtl"
product_producer() {
  case $1 in
    compiled) echo compile;;
    velab_full) echo dcache_elab_full;; velab_keep) echo dcache_elab_keep;;
    fir_off) echo noc_chisel_off;; fir_full) echo noc_chisel_full;; fir_keep) echo noc_chisel_keep;;
    rtl_off) echo noc_firtool_off;; rtl_full) echo noc_firtool_full;; rtl_keep) echo noc_firtool_keep;;
    wfirtl) echo wfi_elab;;
  esac
}
noc_rtl_present() { [ -d "$ROOT/build/noc_$1/rtl" ] && [ -f "$ROOT/build/noc_$1/src_rev" ]; }
product_present() {  # the files of the product are there (that they are of the right sources: stamp or src_rev)
  case $1 in
    compiled) return 0;;      # nothing is taken from build/: it only orders the units
    velab_full) [ -f "$VELAB/dcache_full/params.svh" ];;
    velab_keep) [ -f "$VELAB/dcache_keep/params.svh" ];;
    fir_off) [ -f "$ROOT/build/noc_off/rtl/XSTop.fir" ];;
    fir_full) [ -f "$ROOT/build/noc_full/rtl/XSTop.fir" ];;
    fir_keep) [ -f "$ROOT/build/noc_keep/rtl/XSTop.fir" ];;
    rtl_off) noc_rtl_present off || { [ -f "$ROOT/build/noc_off/src_rev" ] && [ -s "$ROOT/build/noc_off/manifest.txt" ]; };;
    rtl_full) noc_rtl_present full;;
    rtl_keep) noc_rtl_present keep;;
    wfirtl) [ -f "$ROOT/build/wfi/rtl/XSTop.sv" ];;
  esac
}

# ---- the units (run in a subshell with RES, LOG, RUN of their own; exit code and DETAIL as the steps of check.sh)
u_step() { "s_$1"; }
u_elab_gates() { ( elab_ctrl_gates ); }
u_dcache_elab() { elab_dcache "$1"; }
u_rtl_smoke() { echo "$REV" > "$VELAB/src_rev"; s_rtl_dcache_smoke; }   # the stamps of run_units vouch for the bench
u_formal() {  # u_formal f|k prove|cover|mutants [RANGE]
  FORMAL_PARTS=$2 FORMAL_MUTS=$3 "$VER/formal/run_formal.sh" $1 > "$RES/formal.txt" 2>&1; local rc=$?
  tail -3 "$RES/formal.txt"
  echo "DETAIL: $(tail -1 "$RES/formal.txt")"
  [ $rc = 0 ] && grep -q '^formal: 0 unexpected' "$RES/formal.txt"
}
u_adapters() {
  "$VER/formal/run_formal.sh" adapters > "$RES/results_formal_adapters.txt" 2>&1; local rc=$?
  echo "DETAIL: $(tail -1 "$RES/results_formal_adapters.txt")"; [ $rc = 0 ]
}
u_suite() {  # u_suite FULL|KEEP design|mutants PART
  echo "$REV" > "$VELAB/src_rev"
  SUITE_CFGS=$1 SUITE_PART=$3 "$VER/scripts/rtl_dcache_suite.sh" "$LOG/suite" $2 || return 1
  cp "$LOG/suite/$2.txt" "$RES/$2.txt" || return 1
  cp "$RES/$2.txt" "$LOG/judged.txt"
  rtl_dcache_judge "$LOG/judged.txt"
}
u_regress() {  # u_regress FIRST-LAST (groups of regress.sh)
  need_disk || return 1
  REG_GROUPS=$1 "$VER/scripts/regress.sh" > "$RES/regress_part.txt" 2>&1
  python3 "$VER/scripts/regress_summary.py" "$RES/regress_part.txt"; local rc=$?
  [ $rc != 0 ] && grep -q ': SKIPPED' "$RES/regress_part.txt" && echo "CHECK_STATUS: HOLES"
  echo "DETAIL: $(grep -c '^CFG=' "$RES/regress_part.txt") lines, summary exit $rc"; return $rc
}
u_soak() {  # u_soak FULL|CFG_KEEP
  need_disk || return 1
  SOAK_OUT=$RES "$VER/scripts/soak.sh" $1 2>&1 | tee "$LOG/soak.out"
  grep -q "^soak $1 pass=[0-9]* fail=0$" "$LOG/soak.out"; local rc=$?
  python3 "$VER/scripts/coverage.py" "$RES/results_soak_$1.log" > "$RES/coverage_$1.json" || rc=1
  echo "DETAIL: $(tail -1 "$LOG/soak.out")"; return $rc
}
u_noc_chisel() {
  need_disk || return 1
  noc_chisel $1 || { echo "DETAIL: no XSTop.fir ($1)"; return 1; }
  echo "DETAIL: XSTop.fir of $1 written"
}
u_noc_firtool() {
  : > "$LOG/elab_lines.txt"
  noc_firtool $1; local rc=$?
  cp "$LOG/elab_lines.txt" "$RES/elab_lines_$1.txt"
  echo "DETAIL: $(head -1 "$LOG/elab_lines.txt")"; return $rc
}
WFI_UNIT_COPY=${TMPDIR:-/tmp}/wfi_units_copy
u_wfi_elab() {
  need_disk || return 1
  WFI_COPY=$WFI_UNIT_COPY "$VER/scripts/run_wfi_wake.sh" rmcopy     # a copy left by a killed run is not reused
  wfi_elab "$WFI_UNIT_COPY" && echo "DETAIL: RTL of the copy in build/wfi/rtl"
}
u_wfi_runs() { wfi_runs; }
u_tile() {
  rtl_current "$ROOT/build/noc_$1" "noc_firtool_$1" || return 1
  TILE_CFGS=$1 TILE_RTL_BASE=$ROOT/build VJ=${VJ:-4} "$VER/scripts/run_tile_iso.sh" all | tee "$RES/tile_iso_part.txt"
  local rc=${PIPESTATUS[0]}
  judge tile_iso "$RES/tile_iso_part.txt" $rc
}

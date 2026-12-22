# Shared by regress.sh, seedsearch.sh and soak.sh.
JOBS=${JOBS:-3}            # simulations in parallel; Verilator builds are always one at a time
pool() { while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do wait -n; done; }
build() {                  # DEFINES: build (or refresh) build/obj[_DEFINES], no simulation
  BUILD_ONLY=1 VJOBS=$JOBS scripts/run.sh 1 1 "$1" > /dev/null 2>&1
}
# disk: every mutant has its own Verilator build; it is removed right after its runs, the two base builds stay
clean_obj() {              # DEFINES
  case "$1" in ""|CFG_KEEP) return;; esac
  rm -rf "build/obj_$1" "build/obj_$1.log"
}
# stdin: output of one run. True if it reports an error of the design checkers. An "ERROR: bench:" line (the bench
# did not reach what it wanted to check) alone is not a catch of a mutant.
real_error() { grep -E "ERROR|%Error|TIMEOUT" | grep -vqE 'Verilog \$stop|ERROR: bench:'; }

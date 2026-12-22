// ============================================================================
// tile_iso_tb: isolation of the boundary of XSCore in the RTL of XSTile (TESTPLAN 7.1), on the RTL of a full XSNoCTop
// elaboration with stubs in place of XSCore and L2Top (scripts/make_stubs.py, scripts/run_tile_iso.sh).
//   T1 (a) while busy every side band input of L2Top and tile port that comes from XSCore is 0 (table of DESIGN 6.2);
//      (b) while isolated the TileLink valid / ready of the gates are 0 on both sides (except B ready of the gate of L1D
//          in FULL); nothing else at L2Top and at the outputs of XSTile changes      (monitors in the stubs)
//   T2 the exceptions, while busy: resetInFrontend and hartIsInReset 1; l2_flush_en 0 although the core drives 1 from
//      sQuiesce; l2_tlb_req.req.ready, .resp.valid and the whole trace interface to L2Top 0       (monitors in the stubs)
//   T3 while busy the prefetch hints to L2 and pfCtrlFromCore are 0                             (monitors in the stubs)
//   T5 the reset of XSCore rises after exactly one cycle of isolate; isolate falls one cycle after the frontend left
//      reset; core_in_reset only in sReset; core_reset_busy and hartIsInReset = busy
//   T6 KEEP: l1_reset_keep_reset is high in the tile reset and never during a sequence; FULL: no such port
//   T7 each request input alone starts a sequence after its synchroniser (3 flip-flops); all three at once: one
//   T8 wiring: block of the DCache = busy, freeze = isolate, A of the gates of the non-coherent agents closed from the
//      first busy cycle, A of the gates of L1D and icachectrl open in sQuiesce and closed in sDrain
// Names: tile_iso_names.svh (generated, copied from tile_iso_names_<cfg>.svh by the run script).
// One line at the end: RESULT: PASS | RESULT: FAIL <list>.
// ============================================================================
`timescale 1ns/1ps
`include "tile_iso_names.svh"
module tile_iso_tb;
  logic clock = 1'b0; always #5 clock = ~clock;
  logic reset = 1'b1, req_debug = 1'b0, req_hart = 1'b0, req_cluster = 1'b0;
  wire ti_core_reset_busy, ti_core_in_reset, ti_hart_in_reset;
  tile_iso_dut dut (.clock, .reset, .req_debug, .req_hart, .req_cluster, .ti_core_reset_busy, .ti_core_in_reset,
                    .ti_hart_in_reset);

  // ---- state of the controller (read through the hierarchy) and the windows of the monitors
  wire busy_now = `TI_CTRL.io_busy;
  wire iso_now = `TI_CTRL.io_isolate;
  wire [2:0] st_now = `TI_CTRL.state;       // 1 sQuiesce, 2 sDrain, 3 sIso, 4 sReset, 5 sRelease
  logic iso_q = 1'b0, iso_qq = 1'b0, tile_up = 1'b0; int up_cnt = 0;
  always @(posedge clock) begin
    iso_q <= iso_now; iso_qq <= iso_q;
    up_cnt <= reset ? 0 : (up_cnt < 1000 ? up_cnt + 1 : up_cnt);
    tile_up <= !reset && up_cnt >= 20;
  end
  wire chk_busy = tile_up && busy_now;             // T1 (a), T2, T3: from the first busy cycle
  wire chk_iso = tile_up && iso_now;               // T1 (b): from the first cycle of isolate
  wire chk_stable = tile_up && iso_now && iso_q;   // no change: from the second cycle of isolate

  // ---- checks T5..T8
  int e_t5 = 0, e_t6 = 0, e_t7 = 0, e_t8 = 0;
  int n_iso_cycles = 0, n_seq = 0, n_core_resets = 0, n_keep_seen = 0, n_quiesce = 0, n_drain = 0;
  int n_open_l1i = 0, n_open_ptw = 0, n_open_i_mmio = 0, n_open_d_mmio = 0;
  logic core_rst_q = 1'b0, fe_q = 1'b0, fe_qq = 1'b0, busy_q = 1'b0;
  task automatic err(input string t, input string m, inout int n);
    n++; if (n <= 20) $display("[%0t] ERROR %s: %s", $time, t, m);
  endtask
`define TI_EARLY(g) \
    if (tile_up && busy_now && `TI_A_``g !== 1'b0) err("T8", `"A of gate_``g is open while busy`", e_t8); \
    if (tile_up && !busy_now && `TI_A_``g === 1'b1) n_open_``g++;
`define TI_LATE(g) \
    if (tile_up && st_now == 3'd1 && `TI_A_``g !== 1'b1) err("T8", `"A of gate_``g is closed in sQuiesce`", e_t8); \
    if (tile_up && st_now == 3'd2 && `TI_A_``g !== 1'b0) err("T8", `"A of gate_``g is open in sDrain`", e_t8);
  always @(posedge clock) begin
    core_rst_q <= `TI_CORE.ti_reset; fe_q <= `TI_CORE.ti_fe; fe_qq <= fe_q; busy_q <= busy_now;
    if (chk_iso) n_iso_cycles++;
    if (tile_up && busy_now && !busy_q) n_seq++;
    if (tile_up && st_now == 3'd1) n_quiesce++;
    if (tile_up && st_now == 3'd2) n_drain++;
    // T5
    if (tile_up && `TI_CORE.ti_reset && !core_rst_q) begin
      n_core_resets++;
      if (!(iso_q && !iso_qq))
        err("T5", $sformatf("the reset of XSCore rises with isolate %0d, %0d in the two cycles before (1, 0 expected)", iso_q, iso_qq), e_t5);
    end
    if (tile_up && iso_q && !iso_now && !(fe_q === 1'b0 && fe_qq === 1'b1))
      err("T5", $sformatf("isolate falls with resetInFrontend %0d, %0d in the two cycles before (0, 1 expected)", fe_q, fe_qq), e_t5);
    if (tile_up && ti_core_in_reset !== (st_now == 3'd4)) err("T5", "core_in_reset != sReset", e_t5);
    if (tile_up && ti_core_reset_busy !== busy_now) err("T5", "core_reset_busy != busy", e_t5);
    if (tile_up && ti_hart_in_reset !== busy_now) err("T5", "hartIsInReset != busy", e_t5);
    // T6
`ifdef TI_HAS_KEEP_RESET
    if (reset && `TI_CORE.ti_keep_reset) n_keep_seen++;
    if (tile_up && busy_now && `TI_CORE.ti_keep_reset) err("T6", "l1_reset_keep_reset is high during the sequence", e_t6);
`endif
    // T8
    if (tile_up && `TI_CORE.ti_block !== busy_now) err("T8", "l1_reset_block != busy", e_t8);
`ifdef TI_HAS_FREEZE
    if (tile_up && `TI_CORE.ti_freeze !== iso_now) err("T8", "l1_reset_keep_freeze != isolate", e_t8);
`endif
    `TI_EARLY(l1i)
    `TI_EARLY(ptw)
    `TI_EARLY(i_mmio)
    `TI_EARLY(d_mmio)
    `TI_LATE(l1d)
    `TI_LATE(icachectrl)
  end

  task automatic cycles(input int n); repeat (n) @(posedge clock); endtask
  task automatic wait_busy(input logic v, input int maxc, output int waited);
    waited = 0;
    while (busy_now !== v && waited < maxc) begin @(posedge clock); waited++; end
    if (busy_now !== v) begin e_t7++; $display("[%0t] ERROR T7: busy did not become %0d within %0d cycles", $time, v, maxc); end
  endtask
  // one request input (0 debug_reset, 1 hart_reset, 2 core_reset_req, 3 all three), held for hold cycles after busy
  task automatic one_request(input int src, input int hold);
    int n0 = n_seq, w;
    if (src == 0 || src == 3) req_debug = 1'b1;
    if (src == 1 || src == 3) req_hart = 1'b1;
    if (src == 2 || src == 3) req_cluster = 1'b1;
    wait_busy(1'b1, 50, w);
    // T7: the synchroniser (3 flip-flops) and the step of the controller
    if (w < 3 || w > 5) begin e_t7++; $display("[%0t] ERROR T7: request %0d seen as busy after %0d cycles (3..5 expected)", $time, src, w); end
    else $display("T7 request %0d: busy after %0d cycles", src, w);
    cycles(hold);
    req_debug = 1'b0; req_hart = 1'b0; req_cluster = 1'b0;
    wait_busy(1'b0, 5000, w);
    if (n_seq - n0 != 1) begin e_t7++; $display("[%0t] ERROR T7: %0d sequences for request %0d, expected 1", $time, n_seq - n0, src); end
    cycles(30);
  endtask

  int seed;
  initial begin
    if (!$value$plusargs("SEED=%d", seed)) seed = 1;
    void'($urandom(seed));
    $display("=== tile isolation test, configuration %s, seed %0d (gates %0d) ===", `TI_CFG, seed, `TI_N_GATES);
    reset = 1'b1; cycles(30); reset = 1'b0; cycles(60);
    for (int src = 0; src < 4; src++) one_request(src, 150);
    for (int k = 0; k < 6; k++) one_request(k % 3, $urandom_range(110, 600));
    finish();
  end

  task automatic finish();
    int t1, t2, t3, vac; string bad;
    cycles(20);
    t1 = `TI_L2.n_t1 + `TI_CORE.n_t1 + dut.n_t1;
    t2 = `TI_L2.n_t2 + `TI_CORE.n_t2 + dut.n_t2;
    t3 = `TI_L2.n_t3 + `TI_CORE.n_t3 + dut.n_t3;
    vac = `TI_CORE.vacuous();
    $display("tile-iso: sequences=%0d core-resets=%0d isolate-cycles=%0d quiesce-cycles=%0d drain-cycles=%0d flush-en-in-quiesce=%0d keep-reset-in-tile-reset=%0d",
             n_seq, n_core_resets, n_iso_cycles, n_quiesce, n_drain, `TI_CORE.n_flush_quiesce, n_keep_seen);
    $display("tile-iso errors: T1=%0d T2=%0d T3=%0d T5=%0d T6=%0d T7=%0d T8=%0d vacuous=%0d", t1, t2, t3, e_t5, e_t6, e_t7, e_t8, vac);
    bad = "";
    if (t1) bad = {bad, " T1"};
`ifdef TI_HAS_FLUSH
    if (`TI_CORE.n_flush_quiesce == 0) t2++;    // l2_flush_en was never 1 from the core in sQuiesce
`endif
    if (t2) bad = {bad, " T2"};
    if (`TI_T2_SKIP != "") $display("T2 SKIP %s", `TI_T2_SKIP);
    if (t3) bad = {bad, " T3"};
    if (vac) bad = {bad, " (vacuous)"};
    if (e_t5 || n_core_resets != n_seq) bad = {bad, " T5"};
`ifdef TI_HAS_KEEP_RESET
    if (e_t6 || n_keep_seen == 0) bad = {bad, " T6"};
    if (`TI_CFG == "full") bad = {bad, " T6(l1_reset_keep_reset port in FULL)"};
`else
    if (`TI_CFG == "keep") begin bad = {bad, " T6(no l1_reset_keep_reset port in KEEP)"}; end
`endif
    if (e_t7 || n_seq != 10) bad = {bad, " T7"};
    if (e_t8 || n_quiesce == 0 || n_drain == 0 || n_open_l1i == 0 || n_open_ptw == 0 || n_open_i_mmio == 0 || n_open_d_mmio == 0)
      bad = {bad, " T8"};
    if (n_iso_cycles == 0) bad = {bad, " (no isolate)"};
    if (bad == "") $display("RESULT: PASS"); else $display("RESULT: FAIL%s", bad);
    $finish;
  endtask
endmodule

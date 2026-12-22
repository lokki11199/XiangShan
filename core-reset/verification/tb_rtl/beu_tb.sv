// ============================================================================
// beu_tb: the bus error unit is not reset with XSCore (TESTPLAN 7.2), on the RTL of XSTile with the real L2Top; XSCore
// and the L2 are stubs of scripts/make_stubs.py (--cut XSCore,<L2>), run by scripts/run_beu.sh.
//   B0  control of the bench: an error of the DCache is logged, the NMI of the core and the PLIC interrupt rise
//   B5  all six registers read the same before and after a core reset
//   B6  errors held by the core from the first busy cycle (random under its asynchronous reset) are not logged
//   B7  a pending interrupt stays on the NMI and the PLIC line in every busy cycle (not masked, DESIGN 8.1)
//   B8  the firmware order after the reset: read cause and value, clear accrued and cause -> both lines 0; the next
//       error is logged again
//   B9  the tile reset clears cause, accrued, plic, local
//   B10 an ECC error of the L2 while busy is logged
// Registers (TL-UL, 8 bytes, through d_mmio): cause 0x00, value 0x08 (no reset: compared only after a logged error),
// enable 0x10, plic 0x18, accrued 0x20, local 0x28. One line at the end: RESULT: PASS | RESULT: FAIL <list>.
// ============================================================================
`timescale 1ns/1ps
`include "beu_names.svh"
module beu_tb;
  logic clock = 1'b0; always #5 clock = ~clock;
  logic reset = 1'b1, req_cluster = 1'b0;
  wire beu_busy, beu_plic;
  beu_dut dut (.clock, .reset, .req_cluster, .beu_busy, .beu_plic);

  // driven into the stubs
  logic a_valid = 1'b0; logic [3:0] a_opcode = '0; logic [47:0] a_address = '0; logic [63:0] a_data = '0;
  logic err_mode = 1'b0; logic [2:0] err_pulse = '0; logic [47:0] err_addr = '0; logic l2_err_valid = 1'b0;
  wire busy_now = beu_busy;

  localparam logic [47:0] BASE = 48'h38010000;
  localparam logic [47:0] CAUSE = 48'h00, VALUE = 48'h08, ENABLE = 48'h10, PLIC = 48'h18, ACCRUED = 48'h20, LOCAL = 48'h28;

  int e_b0 = 0, e_b5 = 0, e_b6 = 0, e_b7 = 0, e_b8 = 0, e_b9 = 0, e_b10 = 0, e_bench = 0;
  int n_resets = 0, n_b6 = 0, n_b6_err = 0, n_b7 = 0;
  logic rst_q = 1'b0, watch_low = 1'b0, watch_high = 1'b0;
  wire nmi = `BEU_NMI;

  task automatic cycles(input int n); repeat (n) @(posedge clock); endtask
  task automatic chk(input bit ok, input string t, input string m, inout int n);
    if (!ok) begin n++; if (n <= 10) $display("[%0t] ERROR %s: %s", $time, t, m); end
  endtask

  always @(posedge clock) begin
    rst_q <= `BEU_CORE.ti_reset;
    if (!reset && `BEU_CORE.ti_reset && !rst_q) n_resets++;
    if (watch_low && busy_now) begin   // B6
      n_b6++;
      if (`BEU_ERR_ANY) n_b6_err++;
      chk(nmi === 1'b0 && beu_plic === 1'b0, "B6", $sformatf("NMI %0d, PLIC %0d while busy", nmi, beu_plic), e_b6);
    end
    if (watch_high && busy_now) begin  // B7
      n_b7++;
      chk(nmi === 1'b1 && beu_plic === 1'b1, "B7", $sformatf("NMI %0d, PLIC %0d while busy", nmi, beu_plic), e_b7);
    end
  end

  // one access by the core; not allowed while busy (the gate of d_mmio is closed)
  task automatic access(input bit wr, input logic [47:0] off, input logic [63:0] wdata, output logic [63:0] rdata);
    bit fired = 0, got = 0;
    @(negedge clock);
    a_valid = 1'b1; a_opcode = wr ? 4'd0 : 4'd4; a_address = BASE + off; a_data = wdata;
    for (int i = 0; i < 200 && !got; i++) begin
      @(posedge clock);
      if (a_valid && `BEU_A_READY === 1'b1) fired = 1;
      if (fired && `BEU_D_VALID === 1'b1) begin rdata = `BEU_D_BITS_DATA; got = 1; end
      @(negedge clock);
      if (fired) a_valid = 1'b0;
    end
    a_valid = 1'b0;
    chk(got, "bench", $sformatf("no response to the access at offset %h", off), e_bench);
  endtask
  task automatic wr(input logic [47:0] off, input logic [63:0] v); logic [63:0] d; access(1, off, v, d); endtask
  task automatic rd(input logic [47:0] off, output logic [63:0] v); access(0, off, '0, v); endtask
  task automatic expect_reg(input logic [47:0] off, input logic [63:0] exp, input string t, inout int n);
    logic [63:0] v;
    rd(off, v);
    chk(v === exp, t, $sformatf("register %h = %h, expected %h", off, v, exp), n);
  endtask
  task automatic expect_lines(input bit exp, input string t, inout int n);
    cycles(10);
    chk(nmi === exp && beu_plic === exp, t, $sformatf("NMI %0d, PLIC %0d, expected %0d", nmi, beu_plic, exp), n);
  endtask
  task automatic read_all(output logic [63:0] v [6]);
    for (int i = 0; i < 6; i++) rd(48'(i * 8), v[i]);
  endtask
  // one error of source k (0 icache, 1 dcache, 2 uncache) for one cycle
  task automatic error_pulse(input int k, input logic [47:0] addr);
    @(negedge clock); err_addr = addr; err_pulse[k] = 1'b1;
    @(negedge clock); err_pulse = '0;
  endtask

  task automatic wait_busy(input logic v);
    int w = 0;
    while (busy_now !== v && w < 5000) begin @(posedge clock); w++; end
    chk(busy_now === v, "bench", $sformatf("busy did not become %0d", v), e_bench);
  endtask
  task automatic seq_start(); req_cluster = 1'b1; wait_busy(1'b1); endtask
  task automatic seq_end(); cycles(150); req_cluster = 1'b0; wait_busy(1'b0); cycles(30); endtask

  int seed;
  initial begin
    logic [47:0] a1, a2, a3;
    logic [63:0] regs_old [6], regs_new [6];
    string bad;
    if (!$value$plusargs("SEED=%d", seed)) seed = 1;
    void'($urandom(seed));
    a1 = {$urandom, $urandom}; a2 = {$urandom, $urandom};
    a3 = {$urandom, $urandom}; a3[47:46] = '0;     // the address of the L2 has 46 bits
    $display("=== BEU test, configuration %s, seed %0d ===", `BEU_CFG, seed);
    reset = 1'b1; cycles(30); reset = 1'b0; cycles(100);

    // B0
    wr(ENABLE, 64'hf); wr(PLIC, 64'hf); wr(LOCAL, 64'hf); wr(ACCRUED, 0); wr(CAUSE, 0);
    expect_lines(1'b0, "B0", e_b0);
    error_pulse(1, a1);
    expect_reg(CAUSE, 64'd1, "B0", e_b0);
    expect_reg(VALUE, 64'(a1), "B0", e_b0);
    expect_lines(1'b1, "B0", e_b0);

    // B5, B7
    read_all(regs_old);
    watch_high = 1'b1; seq_start(); seq_end(); watch_high = 1'b0;
    read_all(regs_new);
    for (int i = 0; i < 6; i++)
      chk(regs_new[i] === regs_old[i], "B5", $sformatf("register %h: %h before, %h after the reset", i * 8, regs_old[i], regs_new[i]), e_b5);

    // B8
    expect_reg(CAUSE, 64'd1, "B8", e_b8);
    expect_reg(VALUE, 64'(a1), "B8", e_b8);
    wr(ACCRUED, 0); wr(CAUSE, 0);
    expect_lines(1'b0, "B8", e_b8);
    error_pulse(2, a2);
    expect_reg(CAUSE, 64'd2, "B8", e_b8);
    expect_reg(VALUE, 64'(a2), "B8", e_b8);
    expect_lines(1'b1, "B8", e_b8);

    // B6
    wr(ACCRUED, 0); wr(CAUSE, 0);
    expect_reg(ENABLE, 64'hf, "B6", e_b6);
    expect_lines(1'b0, "B6", e_b6);
    err_mode = 1'b1; watch_low = 1'b1; seq_start(); seq_end(); watch_low = 1'b0; err_mode = 1'b0;
    expect_reg(ACCRUED, 64'd0, "B6", e_b6);
    expect_reg(CAUSE, 64'd0, "B6", e_b6);
    expect_lines(1'b0, "B6", e_b6);

    // B10
    wr(ACCRUED, 0); wr(CAUSE, 0);
    seq_start();
    for (int w = 0; w < 1000 && `BEU_CORE.ti_reset !== 1'b1; w++) @(posedge clock);
    chk(`BEU_CORE.ti_reset === 1'b1, "bench", "XSCore was not reset", e_bench);
    cycles(10);
    @(negedge clock); err_addr = a3; l2_err_valid = 1'b1;
    @(negedge clock); l2_err_valid = 1'b0;
    seq_end();
    expect_reg(CAUSE, 64'd3, "B10", e_b10);
    expect_reg(VALUE, 64'(a3), "B10", e_b10);
    expect_reg(ACCRUED, 64'd8, "B10", e_b10);
    expect_lines(1'b1, "B10", e_b10);

    // B9: with something to clear (cause 3 and accrued from B10, plic and local from B0)
    @(negedge clock); reset = 1'b1; cycles(30); @(negedge clock); reset = 1'b0; cycles(100);
    expect_reg(CAUSE, 64'd0, "B9", e_b9);
    expect_reg(ACCRUED, 64'd0, "B9", e_b9);
    expect_reg(PLIC, 64'd0, "B9", e_b9);
    expect_reg(LOCAL, 64'd0, "B9", e_b9);
    expect_reg(ENABLE, 64'hf, "B9", e_b9);
    expect_lines(1'b0, "B9", e_b9);

    chk(n_resets == 3, "bench", $sformatf("%0d resets of XSCore, 3 expected", n_resets), e_bench);
    chk(n_b6 > 100 && n_b6_err > 0 && n_b7 > 100, "bench",
        $sformatf("vacuous: busy cycles of B6 %0d (with errors %0d), of B7 %0d", n_b6, n_b6_err, n_b7), e_bench);
    $display("beu: core-resets=%0d b6-busy-cycles=%0d b6-error-cycles=%0d b7-busy-cycles=%0d", n_resets, n_b6, n_b6_err, n_b7);
    $display("beu errors: B0=%0d B5=%0d B6=%0d B7=%0d B8=%0d B9=%0d B10=%0d bench=%0d", e_b0, e_b5, e_b6, e_b7, e_b8, e_b9, e_b10, e_bench);
    bad = "";
    if (e_b0) bad = {bad, " B0"};
    if (e_b5) bad = {bad, " B5"};
    if (e_b6) bad = {bad, " B6"};
    if (e_b7) bad = {bad, " B7"};
    if (e_b8) bad = {bad, " B8"};
    if (e_b9) bad = {bad, " B9"};
    if (e_b10) bad = {bad, " B10"};
    if (e_bench) bad = {bad, " bench"};
    if (bad == "") $display("RESULT: PASS"); else $display("RESULT: FAIL%s", bad);
    $finish;
  end
endmodule

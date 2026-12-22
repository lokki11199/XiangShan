// ============================================================================
// Formal harness of the TileLink adapters alone: cr_gate (TL-C with answerProbes, TL-C without, TL-UL), models of
// ../model/cr_ctl_models.sv; no controller. Spec: core-reset/verification/TESTPLAN.md section 4.2,
// core-reset/DESIGN.md section 3.
//
// Purpose: show that the isolation is LOCAL, held by the register `isolate` alone (rule R2): every control input
// (block, isolate) of every gate is FREE in every cycle, with no assumption about the controller. Run with
// -DFORMAL.
//
// Environment: TileLink only, on both sides of every gate (A1..A4 of fv_boundary): legal opcodes, the beats of
// one message keep the opcode, a response only to an open request, at most 5 open transactions of each kind;
// no valid-stability assumption (a sender may retract an unaccepted beat). Opcodes of the model: A 5 = CBO,
// D 2 = CBOAck (see fv_boundary.sv).
//
// Properties (assert; _full / _keep = the TL-C gate with / without answerProbes):
//   L1  TL-C gate, isolate: to L2 a.valid = e.valid = 0, d.ready = 0, c.valid only for the gate's own ProbeAck
//       (pending), b.ready == (answerProbes && !pending); to the core b.valid = d.valid = 0, a, c, e ready = 0
//   L1b TL-C gate, block: b.valid to the core = 0; b.ready to L2 = 0 unless isolate
//   L2  TL-UL gate, isolate: a.valid = 0, d.ready = 0, to the core d.valid = 0, a.ready = 0
//   L4  quiet of EVERY gate: nothing outstanding on its edge and no half message
//   L5  channel A is cut only at a message boundary while isolate is low (a cut by isolate is excluded: the drain
//       leaves nothing half sent when isolate rises, which is P4 / P5 of fv_boundary)
//   L6  the gate's own answer: taken only while isolated with none pending, one at a time, ProbeAck NtoN, the
//       address of the Probe it took; a gate without answerProbes never answers.
//       NOT checked here: "not inside a C message of the core": with a free isolate it cannot hold, it is a
//       controller guarantee (P12_not_inside_c_msg of fv_boundary).
// ============================================================================

// One TL-C gate with its environment (assumptions) and reference trackers; the asserts are in fv_adapters, from
// the ok_* outputs, so that their labels stay at the top level.
module fv_tlc #(parameter bit ANSWER = 0) (
  input logic clk, rst,
  input logic blk, iso,
  // core side
  input logic c_a_v, input logic [2:0] c_a_op, input logic c_b_r,
  input logic c_c_v, input logic [2:0] c_c_op, input logic c_d_r, input logic c_e_v,
  // L2 side
  input logic l_a_r, input logic l_b_v, input logic [3:0] l_b_addr, input logic l_c_r,
  input logic l_d_v, input logic [2:0] l_d_op, input logic l_e_r,
  output logic ok_isolation, ok_block, ok_quiet, ok_take, ok_one, ok_ntn, ok_addr, ok_follow, ok_never
);
  logic quiet, ack_pend;
  logic c_a_r, c_b_v, c_c_r, c_d_v, c_e_r; logic [2:0] c_d_op;
  logic l_a_v, l_b_r, l_c_v, l_d_r, l_e_v; logic [2:0] l_a_op, l_c_op;
  logic [1:0] c_b_par, c_d_par; logic [3:0] c_b_addr, c_d_src, c_d_sink; logic [31:0] c_d_dat;
  logic [1:0] l_a_par; logic [3:0] l_a_src, l_a_addr, l_c_src, l_c_addr, l_e_sink; logic [2:0] l_c_par;
  logic [31:0] l_a_dat, l_c_dat;
  cr_gate #(1, ANSWER, "l1d") g (.clk, .rst, .block(blk), .quiet, .ack_pend, .isolate(iso),
    .ia_valid(c_a_v), .ia_ready(c_a_r), .ia_op(c_a_op), .ia_param(2'd0), .ia_src(4'd1), .ia_addr(4'd0), .ia_data(32'd0),
    .ib_valid(c_b_v), .ib_ready(c_b_r), .ib_param(c_b_par), .ib_addr(c_b_addr),
    .ic_valid(c_c_v), .ic_ready(c_c_r), .ic_op(c_c_op), .ic_param(3'd0), .ic_src(4'd0), .ic_addr(4'd0), .ic_data(32'd0),
    .id_valid(c_d_v), .id_ready(c_d_r), .id_op(c_d_op), .id_param(c_d_par), .id_src(c_d_src), .id_sink(c_d_sink), .id_data(c_d_dat),
    .ie_valid(c_e_v), .ie_ready(c_e_r), .ie_sink(4'd0),
    .oa_valid(l_a_v), .oa_ready(l_a_r), .oa_op(l_a_op), .oa_param(l_a_par), .oa_src(l_a_src), .oa_addr(l_a_addr), .oa_data(l_a_dat),
    .ob_valid(l_b_v), .ob_ready(l_b_r), .ob_param(2'd2), .ob_addr(l_b_addr),
    .oc_valid(l_c_v), .oc_ready(l_c_r), .oc_op(l_c_op), .oc_param(l_c_par), .oc_src(l_c_src), .oc_addr(l_c_addr), .oc_data(l_c_dat),
    .od_valid(l_d_v), .od_ready(l_d_r), .od_op(l_d_op), .od_param(2'd0), .od_src(4'd1), .od_sink(4'd0), .od_data(32'd0),
    .oe_valid(l_e_v), .oe_ready(l_e_r), .oe_sink(l_e_sink));

  wire fa0 = l_a_v && l_a_r, fb0 = l_b_v && l_b_r, fc0 = l_c_v && l_c_r, fd0 = l_d_v && l_d_r, fe0 = l_e_v && l_e_r;
  wire fbc = c_b_v && c_b_r, fcc = c_c_v && c_c_r;
  wire fbg = fb0 && !fbc, fcg = fc0 && !fcc;     // Probe taken by the gate / C beat from the gate
  logic c_mid, d0_mid; logic [2:0] c_mop, d0_mop;
  logic [2:0] r_acq, r_cbo, r_gack, r_prb, r_rel, r_gprb; logic [3:0] gp_addr;
  wire c_last = c_mid || !(c_c_op == 3'd5 || c_c_op == 3'd7);
  wire d0_first = !d0_mid, d0_last = d0_mid || l_d_op != 3'd5;
  always_ff @(posedge clk) begin
    if (rst) begin
      c_mid <= 0; d0_mid <= 0; r_acq <= 0; r_cbo <= 0; r_gack <= 0; r_prb <= 0; r_rel <= 0; r_gprb <= 0;
    end else begin
      if (fcc) begin c_mid <= !c_last; c_mop <= c_c_op; end
      if (fd0) begin d0_mid <= !d0_last; d0_mop <= l_d_op; end
      r_acq  <= r_acq  + 3'(fa0) - 3'(fd0 && d0_last && l_d_op != 3'd6);
      r_cbo  <= r_cbo  + 3'(fa0 && c_a_op == 3'd5) - 3'(fd0 && l_d_op == 3'd2);
      r_gack <= r_gack + 3'(fd0 && d0_first && (l_d_op == 3'd4 || l_d_op == 3'd5)) - 3'(fe0);
      r_prb  <= r_prb  + 3'(fbc) - 3'(fcc && c_last && (c_c_op == 3'd4 || c_c_op == 3'd5));
      r_rel  <= r_rel  + 3'(fcc && c_last && (c_c_op == 3'd6 || c_c_op == 3'd7)) - 3'(fd0 && l_d_op == 3'd6);
      r_gprb <= r_gprb + 3'(fbg) - 3'(fcg);
      if (fbg) gp_addr <= l_b_addr;
    end
  end

  always_comb begin
    // A1 legal opcodes
    assume(l_d_op == 3'd4 || l_d_op == 3'd5 || l_d_op == 3'd6 || l_d_op == 3'd2);
    assume(c_a_op == 3'd6 || c_a_op == 3'd7 || c_a_op == 3'd5);
    assume(c_c_op[2]);
    // A2 the beats of one message keep the opcode
    if (c_mid && c_c_v) assume(c_c_op == c_mop);
    if (d0_mid && l_d_v) assume(l_d_op == d0_mop);
    // A3 responses only to open requests (a message already half transferred may finish)
    if (l_d_v && !d0_mid && (l_d_op == 3'd4 || l_d_op == 3'd5)) assume(r_acq != r_cbo);
    if (l_d_v && l_d_op == 3'd2) assume(r_cbo != 0);
    if (l_d_v && l_d_op == 3'd6) assume(r_rel != 0);
    if (c_e_v) assume(r_gack != 0);
    if (c_c_v && !c_mid && (c_c_op == 3'd4 || c_c_op == 3'd5)) assume(r_prb != 0);
    // A4 finite number of open transactions
    if (c_a_v) assume(r_acq < 3'd6);
    if (l_b_v) assume(r_prb < 3'd6);
    if (c_c_v && !c_mid && (c_c_op == 3'd6 || c_c_op == 3'd7)) assume(r_rel < 3'd6);
  end

  wire take = ANSWER && !ack_pend;   // what b.ready to L2 is while the core side is isolated
  assign ok_isolation = !iso || (!l_a_v && !l_e_v && !l_d_r && (!l_c_v || ack_pend) && l_b_r == take &&
                                 !c_b_v && !c_d_v && !c_a_r && !c_c_r && !c_e_r);
  assign ok_block  = !blk || (!c_b_v && (iso || !l_b_r));
  assign ok_quiet  = !quiet || (r_acq == 0 && r_gack == 0 && r_prb == 0 && r_rel == 0 && !c_mid && !d0_mid);
  assign ok_take   = !fbg || (iso && !ack_pend);
  assign ok_one    = r_gprb <= 3'd1;
  assign ok_ntn    = !fcg || (l_c_op == 3'd4 && l_c_par == 3'd5);
  assign ok_addr   = !fcg || l_c_addr == gp_addr;
  assign ok_follow = !fcg || r_gprb == 3'd1 || fbg;
  assign ok_never  = !fbg && !fcg && !ack_pend;
endmodule

module fv_adapters (
  input logic clk,
  // free control inputs of the three gates
  input logic blk0, iso0,          // TL-C gate, answerProbes (FULL)
  input logic blk2, iso2,          // TL-C gate, no answerProbes (KEEP)
  input logic blk1, iso1,          // TL-UL gate
  // TL-C gate with answerProbes: core side, L2 side
  input logic c_a_v, input logic [2:0] c_a_op, input logic c_b_r,
  input logic c_c_v, input logic [2:0] c_c_op, input logic c_d_r, input logic c_e_v,
  input logic l_a_r, input logic l_b_v, input logic [3:0] l_b_addr, input logic l_c_r,
  input logic l_d_v, input logic [2:0] l_d_op, input logic l_e_r,
  // TL-C gate without answerProbes: core side, L2 side
  input logic k_a_v, input logic [2:0] k_a_op, input logic k_b_r,
  input logic k_c_v, input logic [2:0] k_c_op, input logic k_d_r, input logic k_e_v,
  input logic n_a_r, input logic n_b_v, input logic [3:0] n_b_addr, input logic n_c_r,
  input logic n_d_v, input logic [2:0] n_d_op, input logic n_e_r,
  // TL-UL gate
  input logic u_a_v, input logic [2:0] u_a_op, input logic u_d_r,
  input logic m_a_r, input logic m_d_v, input logic [2:0] m_d_op
);
  logic rst = 1'b1;
  always_ff @(posedge clk) rst <= 1'b0;

  // ---------------- TL-C gates ----------------
  logic f_iso, f_blk, f_qui, f_take, f_one, f_ntn, f_addr, f_follow, f_never;
  fv_tlc #(1) full (.clk, .rst, .blk(blk0), .iso(iso0),
    .c_a_v, .c_a_op, .c_b_r, .c_c_v, .c_c_op, .c_d_r, .c_e_v,
    .l_a_r, .l_b_v, .l_b_addr, .l_c_r, .l_d_v, .l_d_op, .l_e_r,
    .ok_isolation(f_iso), .ok_block(f_blk), .ok_quiet(f_qui), .ok_take(f_take), .ok_one(f_one), .ok_ntn(f_ntn),
    .ok_addr(f_addr), .ok_follow(f_follow), .ok_never(f_never));
  logic n_iso, n_blk, n_qui, n_take, n_one, n_ntn, n_addr, n_follow, n_never;
  fv_tlc #(0) keep (.clk, .rst, .blk(blk2), .iso(iso2),
    .c_a_v(k_a_v), .c_a_op(k_a_op), .c_b_r(k_b_r), .c_c_v(k_c_v), .c_c_op(k_c_op), .c_d_r(k_d_r), .c_e_v(k_e_v),
    .l_a_r(n_a_r), .l_b_v(n_b_v), .l_b_addr(n_b_addr), .l_c_r(n_c_r), .l_d_v(n_d_v), .l_d_op(n_d_op), .l_e_r(n_e_r),
    .ok_isolation(n_iso), .ok_block(n_blk), .ok_quiet(n_qui), .ok_take(n_take), .ok_one(n_one), .ok_ntn(n_ntn),
    .ok_addr(n_addr), .ok_follow(n_follow), .ok_never(n_never));

  // ---------------- TL-UL gate ----------------
  logic quiet1;
  logic u_a_r, u_d_v, m_a_v, m_d_r; logic [2:0] u_d_op, m_a_op;
  logic [1:0] m_a_par, u_d_par; logic [3:0] m_a_src, m_a_addr, u_d_src, u_d_sink; logic [31:0] m_a_dat, u_d_dat;
  logic g1_ibv, g1_icr, g1_ier, g1_obr, g1_ocv, g1_oev; logic [1:0] g1_ibp; logic [3:0] g1_iba, g1_ocs, g1_oca, g1_oes;
  logic [2:0] g1_oco, g1_ocp; logic [31:0] g1_ocd;
  cr_gate #(0, 0, "ul") g1 (.clk, .rst, .block(blk1), .quiet(quiet1), .ack_pend(), .isolate(iso1),
    .ia_valid(u_a_v), .ia_ready(u_a_r), .ia_op(u_a_op), .ia_param(2'd0), .ia_src(4'd0), .ia_addr(4'd0), .ia_data(32'd0),
    .ib_valid(g1_ibv), .ib_ready(1'b1), .ib_param(g1_ibp), .ib_addr(g1_iba),
    .ic_valid(1'b0), .ic_ready(g1_icr), .ic_op(3'd0), .ic_param(3'd0), .ic_src(4'd0), .ic_addr(4'd0), .ic_data(32'd0),
    .id_valid(u_d_v), .id_ready(u_d_r), .id_op(u_d_op), .id_param(u_d_par), .id_src(u_d_src), .id_sink(u_d_sink), .id_data(u_d_dat),
    .ie_valid(1'b0), .ie_ready(g1_ier), .ie_sink(4'd0),
    .oa_valid(m_a_v), .oa_ready(m_a_r), .oa_op(m_a_op), .oa_param(m_a_par), .oa_src(m_a_src), .oa_addr(m_a_addr), .oa_data(m_a_dat),
    .ob_valid(1'b0), .ob_ready(g1_obr), .ob_param(2'd0), .ob_addr(4'd0),
    .oc_valid(g1_ocv), .oc_ready(1'b1), .oc_op(g1_oco), .oc_param(g1_ocp), .oc_src(g1_ocs), .oc_addr(g1_oca), .oc_data(g1_ocd),
    .od_valid(m_d_v), .od_ready(m_d_r), .od_op(m_d_op), .od_param(2'd0), .od_src(4'd0), .od_sink(4'd0), .od_data(32'd0),
    .oe_valid(g1_oev), .oe_ready(1'b1), .oe_sink(g1_oes));

  wire fa1 = m_a_v && m_a_r, fd1 = m_d_v && m_d_r;
  logic a1_mid, d1_mid; logic [2:0] a1_mop, d1_mop, r_get, r_put;
  wire a1_last = a1_mid || m_a_op != 3'd0, d1_last = d1_mid || m_d_op != 3'd1;
  always_ff @(posedge clk) begin
    if (rst) begin a1_mid <= 0; d1_mid <= 0; r_get <= 0; r_put <= 0; end
    else begin
      if (fa1) begin a1_mid <= !a1_last; a1_mop <= m_a_op; end
      if (fd1) begin d1_mid <= !d1_last; d1_mop <= m_d_op; end
      r_get  <= r_get  + 3'(fa1 && m_a_op == 3'd4) - 3'(fd1 && d1_last && m_d_op == 3'd1);
      r_put  <= r_put  + 3'(fa1 && a1_last && m_a_op == 3'd0) - 3'(fd1 && m_d_op == 3'd0);
    end
  end
  always_comb begin
    assume(m_d_op == 3'd0 || m_d_op == 3'd1);                  // A1
    assume(u_a_op == 3'd0 || u_a_op == 3'd4);
    if (a1_mid && u_a_v) assume(u_a_op == a1_mop);             // A2
    if (d1_mid && m_d_v) assume(m_d_op == d1_mop);
    if (m_d_v && !d1_mid && m_d_op == 3'd1) assume(r_get != 0);  // A3
    if (m_d_v && m_d_op == 3'd0) assume(r_put != 0);
    if (u_a_v && !a1_mid) assume(r_get + r_put < 3'd6);        // A4
  end

  // ---------------- properties ----------------
  wire u_edge_idle = r_get == 0 && r_put == 0 && !a1_mid && !d1_mid;
  always_comb if (!rst) begin
    L1_tlc_isolation_full:     assert(f_iso);
    L1_tlc_isolation_keep:     assert(n_iso);
    L1b_tlc_block_full:        assert(f_blk);
    L1b_tlc_block_keep:        assert(n_blk);
    L2_ul_isolation:           assert(!iso1 || (!m_a_v && !m_d_r && !u_d_v && !u_a_r));
    L4_gate_full_quiet_is_sound: assert(f_qui);
    L4_gate_keep_quiet_is_sound: assert(n_qui);
    L4_gate_ul_quiet_is_sound:   assert(!quiet1 || u_edge_idle);
    L5_a_cut_only_at_boundary: assert(!(a1_mid && u_a_v && !iso1) || m_a_v);
    L6_ack_taken_only_isolated: assert(f_take);
    L6_ack_one_at_a_time:      assert(f_one);
    L6_ack_is_NtoN:            assert(f_ntn);
    L6_ack_address:            assert(f_addr);
    L6_ack_follows_probe:      assert(f_follow);
    L6_keep_never_answers:     assert(n_never);
  end
endmodule

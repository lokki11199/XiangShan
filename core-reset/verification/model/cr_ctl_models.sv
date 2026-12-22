// ============================================================================
// Behavioral models of the new boundary logic, one-to-one with the Chisel of DESIGN.md rev. 3:
//   cr_beat      : TileLink first/last beat tracker (edge.firstlast)
//   cr_gate      : TLQuiesceGate (CoreReset.scala), one class for all six edges
//   cr_ctrl      : CoreResetCtrl (CoreReset.scala): six states, level request that is never lost
//   cr_tile_wire : the wiring of XSTile between the controller, the gates, the DCache and Debug (DESIGN 5.10)
// Synthesizable subset: used by the simulation and by the formal proof (formal/).
// Simplified TileLink encoding: see cr_env_models.sv.
// Configuration: KEEP = CoreResetKeepL1 (1: L1D kept; 0 = FULL: L1D reset with the core, the gate of L1D answers
// Probes while isolated); the simulation and the formal harness take it from the define CFG_KEEP.
// Mutants: `define NAME selects a wrong variant of one detail; every one must be caught (see scripts/, formal/).
// ============================================================================

module cr_beat (
  input  logic clk, rst,
  input  logic fire, input logic has_data,
  output logic first, output logic last
);
  logic cnt;
  assign first = !cnt;
  assign last  = !has_data || cnt;
  always_ff @(posedge clk) if (rst) cnt <= 1'b0; else if (fire) cnt <= last ? 1'b0 : 1'b1;
endmodule

// ---------------------------------------------------------------------------
// TLQuiesceGate. block closes A (at a message boundary) and B; isolate closes every channel and the core side is
// not looked at. ANSWER (answerProbes, the gate of L1D in FULL): while isolated the gate takes a Probe and
// answers ProbeAck NtoN itself; that block stands last (last connect), so ob_ready is then never a function of
// the core. ack_pend is an extra output for the checkers.
module cr_gate #(parameter bit BCE = 1, parameter bit ANSWER = 0, parameter NAME = "gate") (
  input  logic clk, rst,
  input  logic block, output logic quiet,
  input  logic isolate,                  // XSCore isolated (sIso, sReset, sRelease): the core side is ignored
  output logic ack_pend,                 // the gate is answering a Probe itself (ProbeAck NtoN pending)
  // core side (in)
  input  logic        ia_valid, output logic ia_ready, input logic [2:0] ia_op, input logic [1:0] ia_param,
  input  logic [3:0]  ia_src, input logic [3:0] ia_addr, input logic [31:0] ia_data,
  output logic        ib_valid, input  logic ib_ready, output logic [1:0] ib_param, output logic [3:0] ib_addr,
  input  logic        ic_valid, output logic ic_ready, input logic [2:0] ic_op, input logic [2:0] ic_param,
  input  logic [3:0]  ic_src, input logic [3:0] ic_addr, input logic [31:0] ic_data,
  output logic        id_valid, input  logic id_ready, output logic [2:0] id_op, output logic [1:0] id_param,
  output logic [3:0]  id_src, output logic [3:0] id_sink, output logic [31:0] id_data,
  input  logic        ie_valid, output logic ie_ready, input logic [3:0] ie_sink,
  // L2 side (out)
  output logic        oa_valid, input  logic oa_ready, output logic [2:0] oa_op, output logic [1:0] oa_param,
  output logic [3:0]  oa_src, output logic [3:0] oa_addr, output logic [31:0] oa_data,
  input  logic        ob_valid, output logic ob_ready, input logic [1:0] ob_param, input logic [3:0] ob_addr,
  output logic        oc_valid, input  logic oc_ready, output logic [2:0] oc_op, output logic [2:0] oc_param,
  output logic [3:0]  oc_src, output logic [3:0] oc_addr, output logic [31:0] oc_data,
  input  logic        od_valid, output logic od_ready, input logic [2:0] od_op, input logic [1:0] od_param,
  input  logic [3:0]  od_src, input logic [3:0] od_sink, input logic [31:0] od_data,
  output logic        oe_valid, input  logic oe_ready, output logic [3:0] oe_sink
);
  logic a_first, a_last, d_first, d_last, c_first, c_last;
  logic a_fire, b_fire, c_fire, d_fire, e_fire;
  cr_beat u_ab (.clk, .rst, .fire(a_fire), .has_data(ia_op == 3'd0), .first(a_first), .last(a_last));
  cr_beat u_db (.clk, .rst, .fire(d_fire), .has_data(od_op == 3'd1 || od_op == 3'd5), .first(d_first), .last(d_last));
  cr_beat u_cb (.clk, .rst, .fire(c_fire), .has_data(ic_op == 3'd5 || ic_op == 3'd7), .first(c_first), .last(c_last));

`ifdef GATE_MUTANT_CUT_A
  wire blk = block;              // mutant: blocks A in the middle of a multi-beat Put
`else
  wire blk = block && a_first;   // block A only at a message boundary
`endif
  // isolation (CoreReset.scala: when (io.isolate) ...), per channel so that each can be removed by a mutant
`ifdef GATE_MUTANT_NO_ISO_A
  wire iso_a = 1'b0;
`else
  wire iso_a = isolate;
`endif
`ifdef GATE_MUTANT_NO_ISO_B
  wire iso_b = 1'b0;             // mutant: isolate neither clamps B nor starts an answer
`else
  wire iso_b = isolate;
`endif
`ifdef GATE_MUTANT_NO_ISO_C
  wire iso_c = 1'b0;
`else
  wire iso_c = isolate;
`endif
`ifdef GATE_MUTANT_NO_ISO_D
  wire iso_d = 1'b0;
`else
  wire iso_d = isolate;
`endif
`ifdef GATE_MUTANT_NO_ISO_E
  wire iso_e = 1'b0;
`else
  wire iso_e = isolate;
`endif
  assign oa_valid = ia_valid && !blk && !iso_a;
  assign ia_ready = oa_ready && !blk && !iso_a;
  assign {oa_op, oa_param, oa_src, oa_addr, oa_data} = {ia_op, ia_param, ia_src, ia_addr, ia_data};
  assign id_valid = od_valid && !iso_d; assign od_ready = id_ready && !iso_d;
  assign {id_op, id_param, id_src, id_sink, id_data} = {od_op, od_param, od_src, od_sink, od_data};
  if (BCE) begin : g_bce
`ifdef GATE_MUTANT_NO_HOLDB
    wire hb = 1'b0;                // mutant: block does not close B
`else
    wire hb = block;
`endif
    // the isolation as seen by the answer block; 0 without answerProbes
`ifdef GATE_MUTANT_NO_ACKB
    wire ans = 1'b0;               // mutant: the answer block is absent (the FULL gate behaves as the KEEP one)
`elsif GATE_MUTANT_ACK_IN_DRAIN
    wire ans = ANSWER && (iso_b || block);   // mutant: the gate answers already in sDrain
`else
    wire ans = ANSWER && iso_b;
`endif
    logic pend; logic [3:0] pend_addr;     // ackPending: may outlive the sequence if L2 is slow on C
    wire take_b = ans && !pend;
    assign ack_pend = pend;
    // B: the clamps of block and isolate, then (last) the answer of the gate; a Probe offered but not taken may
    // be withdrawn from the core (TileLink 4.1)
    assign ib_valid = ob_valid && !hb && !iso_b && !(ans || pend);
    assign ob_ready = (ans || pend) ? take_b : (ib_ready && !hb && !iso_b);
    assign {ib_param, ib_addr} = {ob_param, ob_addr};
`ifdef GATE_MUTANT_ACK_PARAM
    localparam logic [2:0] ACK_PARAM = 3'd1;   // mutant: reports TtoN (it had a copy)
`else
    localparam logic [2:0] ACK_PARAM = 3'd5;   // NtoN
`endif
    assign oc_valid = pend || (ic_valid && !iso_c); assign ic_ready = oc_ready && !pend && !iso_c;
    assign {oc_op, oc_param, oc_src, oc_addr, oc_data} = pend ? {3'd4, ACK_PARAM, 4'd0, pend_addr, 32'd0} :
                                                                {ic_op, ic_param, ic_src, ic_addr, ic_data};
    always_ff @(posedge clk)
      if (rst) pend <= 1'b0;
      else if (ob_valid && take_b) begin pend <= 1'b1; pend_addr <= ob_addr; end
      else if (pend && oc_ready) pend <= 1'b0;
    assign oe_valid = ie_valid && !iso_e; assign ie_ready = oe_ready && !iso_e; assign oe_sink = ie_sink;
  end else begin : g_ul
    assign ack_pend = 1'b0;
    assign ib_valid = 1'b0; assign ob_ready = 1'b1; assign {ib_param, ib_addr} = '0;
    assign oc_valid = 1'b0; assign ic_ready = 1'b1; assign {oc_op, oc_param, oc_src, oc_addr, oc_data} = '0;
    assign oe_valid = 1'b0; assign ie_ready = 1'b1; assign oe_sink = '0;
  end
  assign a_fire = ia_valid && ia_ready;
  assign b_fire = ib_valid && ib_ready;
  assign c_fire = ic_valid && ic_ready && BCE;
  assign d_fire = id_valid && id_ready;
  assign e_fire = ie_valid && ie_ready && BCE;

  wire d_rack  = od_op == 3'd6;
  wire d_grant = od_op == 3'd4 || od_op == 3'd5;
  wire c_pack  = ic_op == 3'd4 || ic_op == 3'd5;
  wire c_rel   = ic_op == 3'd6 || ic_op == 3'd7;
  logic [7:0] reqs, grants, probes, rels;
  always_ff @(posedge clk) begin
    if (rst) begin reqs <= '0; grants <= '0; probes <= '0; rels <= '0; end
    else begin
      reqs   <= reqs   + 8'(a_fire && a_first) - 8'(d_fire && d_last && !d_rack);
      grants <= grants + 8'(d_fire && d_first && d_grant) - 8'(e_fire);
      probes <= probes + 8'(b_fire) - 8'(c_fire && c_last && c_pack);
      rels   <= rels   + 8'(c_fire && c_last && c_rel) - 8'(d_fire && d_rack);
`ifndef FORMAL
      if (d_fire && d_last && !d_rack && reqs == 0 && !(a_fire && a_first)) $error("[%0t] %s: A->D underflow", $time, NAME);
      if (e_fire && grants == 0) $error("[%0t] %s: GrantAck underflow", $time, NAME);
`endif
    end
  end
`ifdef GATE_MUTANT_ALWAYS_QUIET
  assign quiet = 1'b1;           // mutant: reports quiet with transactions outstanding
`else
  assign quiet = reqs == 0 && a_first && d_first && (!BCE || (grants == 0 && probes == 0 && rels == 0 && c_first));
`endif
endmodule

// ---------------------------------------------------------------------------
// CoreResetCtrl, one-to-one with CoreReset.scala. st (state) is an extra output for the checkers (codes:
// 0 sIdle, 1 sQuiesce, 2 sDrain, 3 sIso, 4 sReset, 5 sRelease), not a port of the Scala module.
//   sIdle --req--> sQuiesce --miss_idle && early_quiet--> sDrain --gates_quiet && idle--> sIso --> sReset
//   sReset --cnt >= RST_CYCLES && !req--> sRelease --!core_in_reset--> sIdle
//   (sRelease --req--> sReset at once: still isolated and drained, busy stays 1)
// Registers: state, cnt, busy_r, iso_r (isolate), crst_r (coreReset).
module cr_ctrl #(parameter int RST_CYCLES = 100) (
  input  logic clk, rst,
  input  logic req, miss_idle, idle, core_in_reset, early_quiet, gates_quiet,
  output logic busy, drain, isolate, core_reset,
  output logic [2:0] st
);
  localparam logic [2:0] S_IDLE = 3'd0, S_QUIESCE = 3'd1, S_DRAIN = 3'd2, S_ISO = 3'd3, S_RESET = 3'd4, S_RELEASE = 3'd5;
  logic [2:0] state; logic [7:0] cnt;
  logic busy_r, iso_r, crst_r;
  assign st = state;
`ifdef CTRL_MUTANT_ISO_LATE
  localparam bit ISO_LATE = 1;         // mutant: isolate rises one cycle after the core reset
`else
  localparam bit ISO_LATE = 0;
`endif
`ifdef CTRL_MUTANT_ISO_EARLY_DROP
  localparam bit ISO_EARLY_DROP = 1;   // mutant: isolate drops with the core reset (sReset -> sRelease)
`else
  localparam bit ISO_EARLY_DROP = 0;
`endif
`ifdef CTRL_MUTANT_NO_ISO_LEAD
  localparam bit NO_ISO_LEAD = 1;      // mutant: sDrain -> sReset, isolate and core reset on the same edge
`else
  localparam bit NO_ISO_LEAD = 0;
`endif
  // the core reset is asserted asynchronously: its signals are looked at only while they are synchronous
  wire miss_idle_m = miss_idle && !iso_r;
  wire idle_m = idle && !iso_r;
`ifdef CTRL_MUTANT_NO_FE_WAIT
  wire core_up = !crst_r;                                        // mutant: the frontend is not waited for
`else
  wire core_up = !core_in_reset && !crst_r;
`endif
`ifdef CTRL_MUTANT_NO_EARLY_QUIET
  wire quiesce_end = miss_idle_m;                                // mutant: B closes while a Get may need a Probe
`elsif CTRL_MUTANT_NO_MISS_WAIT
  wire quiesce_end = early_quiet;                                // mutant: B closes while a miss may need a Probe
`elsif CTRL_MUTANT_QUIESCE_WAITS_ALL
  wire quiesce_end = idle_m && early_quiet;                      // mutant: sQuiesce also waits for Releases, Probes
`else
  wire quiesce_end = miss_idle_m && early_quiet;
`endif
  // quiet of this cycle; the mutant decides on the quiet of the PREVIOUS cycle, also in the first cycle of sDrain
  logic gq_q; always_ff @(posedge clk) gq_q <= gates_quiet;
`ifdef CTRL_MUTANT_STALE_QUIET
  wire gq = gq_q;
`else
  wire gq = gates_quiet;
`endif
`ifdef CTRL_MUTANT_NO_DRAIN
  wire drain_end = 1'b1;                                         // mutant: no wait at all
`elsif CTRL_MUTANT_NO_L1_IDLE
  wire drain_end = gq;                                           // mutant: the DCache idle flag is ignored
`else
  wire drain_end = gq && idle_m;
`endif
`ifdef CTRL_MUTANT_RESET_EARLY
  wire may_leave = 1'b1;                                         // mutant: the reset ends with the request high
`else
  wire may_leave = !req;
`endif
  always_ff @(posedge clk) begin
    if (rst) begin state <= S_IDLE; cnt <= '0; busy_r <= 1'b0; iso_r <= 1'b0; crst_r <= 1'b0; end
    else case (state)
      S_IDLE:    if (req) begin state <= S_QUIESCE; busy_r <= 1'b1; end
      S_QUIESCE: if (quiesce_end) state <= S_DRAIN;
      S_DRAIN:   if (drain_end) begin
        if (NO_ISO_LEAD) begin state <= S_RESET; iso_r <= 1'b1; crst_r <= 1'b1; cnt <= '0; end
        else begin state <= S_ISO; iso_r <= !ISO_LATE; end
      end
      S_ISO:     begin state <= S_RESET; crst_r <= 1'b1; cnt <= '0; end
      S_RESET: begin
        if (ISO_LATE) iso_r <= 1'b1;    // mutant ISO_LATE
        if (cnt < 8'(RST_CYCLES)) cnt <= cnt + 1'b1;
        else if (may_leave) begin state <= S_RELEASE; crst_r <= 1'b0; if (ISO_EARLY_DROP) iso_r <= 1'b0; end
      end
      S_RELEASE: begin
`ifdef CTRL_MUTANT_BUSY_GAP
        // mutant: sRelease always ends in sIdle, the request is not looked at
        if (core_up) begin state <= S_IDLE; iso_r <= 1'b0; busy_r <= 1'b0; end
`elsif CTRL_MUTANT_RELEASE_REQ_LOST
        // mutant: the request is looked at only in the cycle the core is up
        if (core_up) begin
          if (req) begin state <= S_RESET; crst_r <= 1'b1; cnt <= '0; end
          else begin state <= S_IDLE; iso_r <= 1'b0; busy_r <= 1'b0; end
        end
`else
        if (req) begin state <= S_RESET; crst_r <= 1'b1; cnt <= '0; end
        else if (core_up) begin state <= S_IDLE; iso_r <= 1'b0; busy_r <= 1'b0; end
`endif
      end
      default:   state <= S_IDLE;
    endcase
  end
  // the six assertions of CoreResetCtrl (not in the formal model: the same facts are properties of fv_boundary)
`ifndef NO_CTRL_ASSERT
`ifndef FORMAL
  logic iso_q, miss_was_idle;
  always_ff @(posedge clk) begin
    iso_q <= rst ? 1'b0 : iso_r;
    miss_was_idle <= rst ? 1'b0 : (busy_r && miss_idle_m);
  end
  always_ff @(posedge clk) if (!rst) begin
    if (busy_r !== (state != S_IDLE)) $error("[%0t] CoreResetCtrl: busy out of step with the state", $time);
    if (iso_r !== (state == S_ISO || state == S_RESET || state == S_RELEASE)) $error("[%0t] CoreResetCtrl: isolate out of step with the state", $time);
    if (crst_r !== (state == S_RESET)) $error("[%0t] CoreResetCtrl: coreReset out of step with the state", $time);
    if (crst_r && !iso_q) $error("[%0t] CoreResetCtrl: XSCore reset without an isolation lead", $time);
    if (iso_r && !gates_quiet) $error("[%0t] CoreResetCtrl: TileLink traffic while XSCore is isolated", $time);
    if (miss_was_idle && !iso_r && !miss_idle_m) $error("[%0t] CoreResetCtrl: a miss started while the DCache was blocked", $time);
  end
`endif
`endif
  assign busy = busy_r;
  assign drain = state == S_DRAIN;
  assign isolate = iso_r;
  assign core_reset = crst_r;
endmodule

// ---------------------------------------------------------------------------
// The wiring of XSTile (DESIGN 5.10): what the registers of the controller drive. The real XSTile is checked by
// the tile test; this module is where the wiring mutants live.
//   early_block : block of the non-coherent agents' gates      gate_block : block of the l1d and icachectrl gates
//   l1_block    : L1ResetIO.block                              freeze     : L1ResetIO.keep.freeze
//   hart_in_reset : hartIsInReset                              in_reset   : core_in_reset
module cr_tile_wire #(parameter bit KEEP = 0) (
  input  logic clk, rst,
  input  logic busy, drain, isolate, core_reset,
  output logic early_block, gate_block, l1_block, freeze, hart_in_reset, in_reset
);
`ifdef CTRL_MUTANT_NO_EARLY_BLOCK
  assign early_block = drain || isolate;       // mutant: A of the non-coherent agents closed only from sDrain
`else
  assign early_block = busy;
`endif
`ifdef CTRL_MUTANT_LATE_HOLDB
  logic drain_q; always_ff @(posedge clk) drain_q <= rst ? 1'b0 : drain;
  assign gate_block = drain && drain_q;        // mutant: closed one cycle late
`else
  assign gate_block = drain;
`endif
`ifdef CTRL_MUTANT_BLOCK_DROPPED_IN_ISO
  assign l1_block = busy && !isolate;          // mutant: the DCache unblocks when isolated
`else
  assign l1_block = busy;
`endif
`ifdef CTRL_MUTANT_LATE_FREEZE
  logic isolate_q; always_ff @(posedge clk) isolate_q <= rst ? 1'b0 : isolate;
  assign freeze = KEEP && isolate && isolate_q;   // mutant: freeze one cycle after isolate
`else
  assign freeze = KEEP && isolate;
`endif
`ifdef CTRL_MUTANT_LATE_HART_IN_RESET
  assign hart_in_reset = isolate;              // mutant: not from the first cycle of the sequence
`else
  assign hart_in_reset = busy;
`endif
`ifdef CTRL_MUTANT_IN_RESET_WIDE
  assign in_reset = isolate;                   // mutant: also in sIso and sRelease
`else
  assign in_reset = core_reset;
`endif
endmodule

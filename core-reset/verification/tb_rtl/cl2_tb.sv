// RTL test of the real CoupledL2: a Release gets its ReleaseAck while a Probe is held by b_ready = 0 (DESIGN 2.2, sDrain).
//   DUT    : CoreResetCL2Harness (elab/CoreResetCL2Harness.scala): TL2CHICoupledL2 + openLLC.RNLinkMonitor
//   client : TL-C master of the stand (Acquire NtoT, GrantAck, Release(Data), ProbeAck(Data)), b_ready = !hold_b
//   HN     : CHI home node of the stand: CompData / Comp / CompDBIDResp, takes write data, sends snoops
//   data   : golden[line] = newest value of the line, mem[line] = value the HN holds
// +CASE=Q1..Q5 +SEED=<n>; +define+FAULT_HOLD_C: a shim blocks channel C while a Probe is offered and not taken
// (checks the stand: Q1..Q4 must fail with "no ReleaseAck"). Last line: `RESULT: PASS ...` or `RESULT: FAIL ...`.
// TESTPLAN section 9.

`timescale 1ns/1ns
module cl2_tb;
`include "params.svh"

  localparam int ACK_BOUND = 500;    // cycles from the last beat of a Release to its ReleaseAck, b_ready = 0
  localparam int TIMEOUT   = 3000;   // every other wait
  localparam int MAXCYC    = 400000;

  // TileLink opcodes / params
  localparam bit [2:0] A_ACQUIRE_BLOCK = 3'd6;
  localparam bit [2:0] C_PROBEACK = 3'd4, C_PROBEACKDATA = 3'd5, C_RELEASE = 3'd6, C_RELEASEDATA = 3'd7;
  localparam bit [2:0] D_GRANT = 3'd4, D_GRANTDATA = 3'd5, D_RELEASEACK = 3'd6;
  localparam bit [2:0] NTOT = 3'd1;
  localparam bit [2:0] TTOB = 3'd0, TTON = 3'd1, BTON = 3'd2, TTOT = 3'd3, BTOB = 3'd4, NTON = 3'd5;
  localparam bit [1:0] CAP_T = 2'd0, CAP_B = 2'd1, CAP_N = 2'd2;
  // CHI E.b opcodes
  localparam int REQ_READUNIQUE = 'h07, REQ_MAKEUNIQUE = 'h0C, REQ_EVICT = 'h0D, REQ_WRITECLEANFULL = 'h17,
                 REQ_WRITEBACKFULL = 'h1B, REQ_READNOTSHAREDDIRTY = 'h26, REQ_WRITEEVICTOREVICT = 'h42;
  localparam int RSP_SNPRESP = 'h1, RSP_COMPACK = 'h2, RSP_COMP = 'h4, RSP_COMPDBIDRESP = 'h5;
  localparam int DAT_SNPRESPDATA = 'h1, DAT_COPYBACKWRDATA = 'h2, DAT_COMPDATA = 'h4;
  localparam int SNP_SHARED = 'h01, SNP_ONCE = 'h03, SNP_UNIQUE = 'h07;
  localparam bit [2:0] CHI_UC = 3'b010;

  typedef logic [511:0] line_t;
  typedef longint unsigned lid_t;   // line number = address >> 6

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic rst = 1'b1;
  int cyc = 0;

  // ------------------------------------------------------------------ DUT ports
  logic a_valid = 0; wire a_ready; logic [2:0] a_opcode = 0, a_param = 0;
  logic [SRC_BITS-1:0] a_source = 0; logic [ADDR_BITS-1:0] a_address = 0;
  wire b_valid; wire b_ready; wire [2:0] b_opcode; wire [1:0] b_param; wire [ADDR_BITS-1:0] b_address;
  logic c_valid = 0; wire c_ready; logic [2:0] c_opcode = 0, c_param = 0;
  logic [SRC_BITS-1:0] c_source = 0; logic [ADDR_BITS-1:0] c_address = 0; logic [DATA_BITS-1:0] c_data = 0;
  wire d_valid; wire d_ready = 1'b1; wire [2:0] d_opcode; wire [1:0] d_param; wire [SRC_BITS-1:0] d_source;
  wire [SINK_BITS-1:0] d_sink; wire d_denied, d_corrupt; wire [DATA_BITS-1:0] d_data;
  logic e_valid = 0; wire e_ready; logic [SINK_BITS-1:0] e_sink = 0;
  logic ul_a_valid = 0; wire ul_a_ready; logic [UL_SRC_BITS-1:0] ul_a_source = 0;
  logic [UL_ADDR_BITS-1:0] ul_a_address = 0; wire ul_d_valid; wire [DATA_BITS-1:0] ul_d_data;
  wire txreq_valid; logic txreq_ready = 0; wire [REQ_OP_BITS-1:0] txreq_opcode;
  wire [REQ_ADDR_BITS-1:0] txreq_addr; wire [TXNID_BITS-1:0] txreq_txnid;
  wire txrsp_valid; logic txrsp_ready = 0; wire [RSP_OP_BITS-1:0] txrsp_opcode; wire [TXNID_BITS-1:0] txrsp_txnid;
  wire [2:0] txrsp_resp; wire [1:0] txrsp_resperr;
  wire txdat_valid; logic txdat_ready = 0; wire [DAT_OP_BITS-1:0] txdat_opcode; wire [TXNID_BITS-1:0] txdat_txnid;
  wire [2:0] txdat_resp; wire [1:0] txdat_resperr, txdat_dataid; wire [CHI_DATA_BITS-1:0] txdat_data;
  logic rxrsp_valid = 0; wire rxrsp_ready; logic [RSP_OP_BITS-1:0] rxrsp_opcode = 0;
  logic [TXNID_BITS-1:0] rxrsp_txnid = 0; logic [DBID_BITS-1:0] rxrsp_dbid = 0; logic [2:0] rxrsp_resp = 0;
  logic rxdat_valid = 0; wire rxdat_ready; logic [DAT_OP_BITS-1:0] rxdat_opcode = 0;
  logic [TXNID_BITS-1:0] rxdat_txnid = 0; logic [DBID_BITS-1:0] rxdat_dbid = 0; logic [2:0] rxdat_resp = 0;
  logic [1:0] rxdat_dataid = 0; logic [CHI_DATA_BITS-1:0] rxdat_data = 0;
  logic rxsnp_valid = 0; wire rxsnp_ready; logic [SNP_OP_BITS-1:0] rxsnp_opcode = 0;
  logic [TXNID_BITS-1:0] rxsnp_txnid = 0; logic [SNP_ADDR_BITS-1:0] rxsnp_addr = 0;
  wire l2_error;

  logic hold_b = 1'b0;
  assign b_ready = !hold_b;

  // the shim of the fault: channel C stalls while a Probe is offered and not taken
`ifdef FAULT_HOLD_C
  wire fault = b_valid && !b_ready;
`else
  wire fault = 1'b0;
`endif
  wire c_valid_dut = c_valid && !fault;
  wire c_ready_cli = c_ready && !fault;

  CoreResetCL2Harness dut (
    .clock(clk), .reset(rst), .l2_error(l2_error),
    .a_valid(a_valid), .a_ready(a_ready), .a_opcode(a_opcode), .a_param(a_param), .a_source(a_source),
    .a_address(a_address),
    .b_valid(b_valid), .b_ready(b_ready), .b_opcode(b_opcode), .b_param(b_param), .b_address(b_address),
    .c_valid(c_valid_dut), .c_ready(c_ready), .c_opcode(c_opcode), .c_param(c_param), .c_source(c_source),
    .c_address(c_address), .c_data(c_data),
    .d_valid(d_valid), .d_ready(d_ready), .d_opcode(d_opcode), .d_param(d_param), .d_source(d_source),
    .d_sink(d_sink), .d_denied(d_denied), .d_corrupt(d_corrupt), .d_data(d_data),
    .e_valid(e_valid), .e_ready(e_ready), .e_sink(e_sink),
    .ul_a_valid(ul_a_valid), .ul_a_ready(ul_a_ready), .ul_a_source(ul_a_source), .ul_a_address(ul_a_address),
    .ul_d_valid(ul_d_valid), .ul_d_data(ul_d_data),
    .txreq_valid(txreq_valid), .txreq_ready(txreq_ready), .txreq_opcode(txreq_opcode), .txreq_addr(txreq_addr),
    .txreq_txnid(txreq_txnid),
    .txrsp_valid(txrsp_valid), .txrsp_ready(txrsp_ready), .txrsp_opcode(txrsp_opcode), .txrsp_txnid(txrsp_txnid),
    .txrsp_resp(txrsp_resp), .txrsp_resperr(txrsp_resperr),
    .txdat_valid(txdat_valid), .txdat_ready(txdat_ready), .txdat_opcode(txdat_opcode), .txdat_txnid(txdat_txnid),
    .txdat_resp(txdat_resp), .txdat_resperr(txdat_resperr), .txdat_dataid(txdat_dataid), .txdat_data(txdat_data),
    .rxrsp_valid(rxrsp_valid), .rxrsp_ready(rxrsp_ready), .rxrsp_opcode(rxrsp_opcode), .rxrsp_txnid(rxrsp_txnid),
    .rxrsp_dbid(rxrsp_dbid), .rxrsp_resp(rxrsp_resp),
    .rxdat_valid(rxdat_valid), .rxdat_ready(rxdat_ready), .rxdat_opcode(rxdat_opcode), .rxdat_txnid(rxdat_txnid),
    .rxdat_dbid(rxdat_dbid), .rxdat_resp(rxdat_resp), .rxdat_dataid(rxdat_dataid), .rxdat_data(rxdat_data),
    .rxsnp_valid(rxsnp_valid), .rxsnp_ready(rxsnp_ready), .rxsnp_opcode(rxsnp_opcode), .rxsnp_txnid(rxsnp_txnid),
    .rxsnp_addr(rxsnp_addr));

  // function int mshr_busy(): number of MSHRs with status_valid (generated by run_cl2.sh from the emitted RTL)
`include "cl2_probes.svh"

  // ------------------------------------------------------------------ result and statistics
  string case_name = "Q1";
  int seed = 1;
  int n_rel_held = 0, n_snp_done = 0, max_ack_lat = 0, min_mshr_q3 = 1000;

  task automatic fail(input string msg);
    $display("ERROR cycle %0d: %s", cyc, msg);
    $display("RESULT: FAIL ERROR cycle %0d: %s", cyc, msg);
    $finish;
  endtask

  // ------------------------------------------------------------------ data
  line_t mem [lid_t];
  line_t gold [lid_t];

  function automatic line_t init_line(lid_t l);
    line_t d;
    for (int i = 0; i < 8; i++) d[64*i +: 64] = {l[31:0], 32'hC0DE0000 + 32'(i)};
    return d;
  endfunction
  function automatic line_t get_mem(lid_t l);
    if (!mem.exists(l)) mem[l] = init_line(l);
    return mem[l];
  endfunction
  function automatic line_t get_gold(lid_t l);
    if (!gold.exists(l)) gold[l] = init_line(l);
    return gold[l];
  endfunction
  function automatic line_t rand_line();
    line_t d;
    for (int i = 0; i < 16; i++) d[32*i +: 32] = $urandom;
    return d;
  endfunction
  function automatic lid_t line_of(int set, int tag);
    return (lid_t'(32'h8000_0000) >> 6) + lid_t'(tag) * NSETS + lid_t'(set);
  endfunction
  function automatic int set_of(lid_t l);
    return int'(l % NSETS);
  endfunction

  // ------------------------------------------------------------------ client state
  int      cst [lid_t];     // 0 = N, 1 = B, 2 = T
  bit      cdirty [lid_t];
  line_t   cdata [lid_t];

  function automatic int state_of(lid_t l);
    return cst.exists(l) ? cst[l] : 0;
  endfunction

  typedef struct { bit [2:0] param; bit [SRC_BITS-1:0] src; lid_t line; } a_t;
  typedef struct { bit [2:0] opcode; bit [2:0] param; bit [SRC_BITS-1:0] src; lid_t line; line_t data; int beats; } c_t;
  typedef struct { lid_t line; bit [1:0] cap; int due; } pb_t;
  a_t  a_q [$];
  c_t  c_q [$];
  int  e_q [$];
  pb_t pb_q [$];
  int  c_beat = 0;

  bit    acq_busy [64];
  lid_t  acq_line [64];
  int    d_beat = 0;
  line_t d_line_buf;
  bit    rel_busy [64];
  bit    rel_sent [64];     // the last beat of the Release was taken
  bit    rel_acked [64];
  int    rel_last_cyc [64];
  int    rel_ack_cyc [64];
  int    next_a = 0, next_c = 32;
  int    n_probe_acked = 0;

  // ------------------------------------------------------------------ home node state
  typedef struct { int op; int txnid; int dbid; bit [2:0] resp; int due; } rsp_t;
  typedef struct { int op; int txnid; int dbid; bit [2:0] resp; bit [1:0] dataid; bit [CHI_DATA_BITS-1:0] data; int due; } dat_t;
  typedef struct { int op; int txnid; lid_t line; int due; } snp_t;
  rsp_t rsp_q [$];
  dat_t dat_q [$];
  snp_t snp_q [$];
  bit   compack_open [int];
  lid_t wr_line [int];
  int   wr_beats [int];
  bit   snp_open [256];
  bit   snp_done [256];
  lid_t snp_line [256];
  int   snp_beats [256];
  int   next_dbid = 0, next_snp = 0;
  int   hn_dmin = 8, hn_dspan = 4;

  function automatic int hn_due();
    return cyc + hn_dmin + int'($urandom % 32'(hn_dspan));
  endfunction

  task automatic on_txreq();
    lid_t l = lid_t'(txreq_addr >> 6);
    int op = int'(txreq_opcode);
    int txn = int'(txreq_txnid);
    int dbid = next_dbid;
    int due = hn_due();
    next_dbid = (next_dbid + 1) % (1 << DBID_BITS);
    case (op)
      REQ_READUNIQUE, REQ_READNOTSHAREDDIRTY: begin
        line_t d = get_mem(l);
        if (d !== get_gold(l)) fail($sformatf("L2 reads line %h while the memory of the HN is stale", l));
        for (int b = 0; b < 2; b++)
          dat_q.push_back('{op: DAT_COMPDATA, txnid: txn, dbid: dbid, resp: CHI_UC, dataid: 2'(2*b),
                            data: d[CHI_DATA_BITS*b +: CHI_DATA_BITS], due: due});
        compack_open[dbid] = 1;
      end
      REQ_MAKEUNIQUE: begin
        rsp_q.push_back('{op: RSP_COMP, txnid: txn, dbid: dbid, resp: CHI_UC, due: due});
        compack_open[dbid] = 1;
      end
      REQ_WRITEBACKFULL, REQ_WRITECLEANFULL: begin
        rsp_q.push_back('{op: RSP_COMPDBIDRESP, txnid: txn, dbid: dbid, resp: 3'b0, due: due});
        wr_line[dbid] = l;
        wr_beats[dbid] = 0;
      end
      REQ_EVICT: rsp_q.push_back('{op: RSP_COMP, txnid: txn, dbid: dbid, resp: 3'b0, due: due});
      REQ_WRITEEVICTOREVICT: begin
        // Comp: the data of the clean line is dropped, L2 answers with CompAck
        rsp_q.push_back('{op: RSP_COMP, txnid: txn, dbid: dbid, resp: 3'b0, due: due});
        compack_open[dbid] = 1;
      end
      default: fail($sformatf("unexpected CHI request opcode %h", op));
    endcase
  endtask

  task automatic finish_snoop(int txn);
    snp_open[txn] = 0;
    snp_done[txn] = 1;
    n_snp_done++;
  endtask

  task automatic on_txrsp();
    int op = int'(txrsp_opcode);
    int txn = int'(txrsp_txnid);
    if (txrsp_resperr != 0) fail("RespErr on TXRSP");
    case (op)
      RSP_COMPACK: begin
        if (!compack_open.exists(txn)) fail($sformatf("CompAck without a transaction, dbid %0d", txn));
        compack_open.delete(txn);
      end
      RSP_SNPRESP: begin
        if (txn > 255 || !snp_open[txn]) fail($sformatf("SnpResp without a snoop, txnid %0d", txn));
        if (get_gold(snp_line[txn]) !== get_mem(snp_line[txn]))
          fail($sformatf("SnpResp without data, but the memory is stale for line %h", snp_line[txn]));
        finish_snoop(txn);
      end
      default: fail($sformatf("unexpected TXRSP opcode %h", op));
    endcase
  endtask

  task automatic on_txdat();
    int op = int'(txdat_opcode);
    int txn = int'(txdat_txnid);
    int beat = int'(txdat_dataid) / 2;
    if (txdat_resperr != 0) fail("RespErr on TXDAT");
    case (op)
      DAT_COPYBACKWRDATA: begin
        lid_t l;
        line_t m, g;
        if (!wr_beats.exists(txn)) fail($sformatf("CopyBackWrData without a write, dbid %0d", txn));
        l = wr_line[txn];
        if (txdat_resp != 0) begin
          g = get_gold(l);
          if (txdat_data !== g[CHI_DATA_BITS*beat +: CHI_DATA_BITS])
            fail($sformatf("CopyBackWrData of line %h has stale data", l));
          m = get_mem(l);
          m[CHI_DATA_BITS*beat +: CHI_DATA_BITS] = txdat_data;
          mem[l] = m;
        end
        wr_beats[txn]++;
        if (wr_beats[txn] == 2) begin wr_beats.delete(txn); wr_line.delete(txn); end
      end
      DAT_SNPRESPDATA: begin
        lid_t l;
        line_t m, g;
        if (txn > 255 || !snp_open[txn]) fail($sformatf("SnpRespData without a snoop, txnid %0d", txn));
        l = snp_line[txn];
        g = get_gold(l);
        if (txdat_data !== g[CHI_DATA_BITS*beat +: CHI_DATA_BITS])
          fail($sformatf("snoop of line %h returns stale data (beat %0d)", l, beat));
        if (txdat_resp[2]) begin   // PassDirty: the HN takes the data over
          m = get_mem(l);
          m[CHI_DATA_BITS*beat +: CHI_DATA_BITS] = txdat_data;
          mem[l] = m;
        end
        snp_beats[txn]++;
        if (snp_beats[txn] == 2) finish_snoop(txn);
      end
      default: fail($sformatf("unexpected TXDAT opcode %h", op));
    endcase
  endtask

  // ------------------------------------------------------------------ client receive
  task automatic on_d();
    int s = int'(d_source);
    if (d_denied || d_corrupt) fail("denied / corrupt on channel D");
    case (d_opcode)
      D_GRANT, D_GRANTDATA: begin
        if (!acq_busy[s]) fail($sformatf("Grant without an Acquire, source %0d", s));
        if (d_opcode == D_GRANTDATA) d_line_buf[DATA_BITS*d_beat +: DATA_BITS] = d_data;
        if (d_opcode == D_GRANTDATA && d_beat == 0) d_beat = 1;
        else begin
          lid_t l = acq_line[s];
          d_beat = 0;
          if (d_param != CAP_T) fail($sformatf("Grant of line %h is not toT", l));
          if (d_opcode == D_GRANTDATA && d_line_buf !== get_gold(l))
            fail($sformatf("GrantData of line %h has stale data", l));
          cst[l] = 2;
          cdata[l] = get_gold(l);
          cdirty[l] = 0;
          e_q.push_back(int'(d_sink));
          acq_busy[s] = 0;
        end
      end
      D_RELEASEACK: begin
        if (!rel_busy[s]) fail($sformatf("ReleaseAck without a Release, source %0d", s));
        if (!rel_sent[s]) fail("ReleaseAck before the last beat of the Release");
        rel_acked[s] = 1;
        rel_ack_cyc[s] = cyc;
        rel_busy[s] = 0;
      end
      default: fail($sformatf("unexpected D opcode %0d", d_opcode));
    endcase
  endtask

  task automatic answer_probe(pb_t p);
    c_t m;
    int st = state_of(p.line);
    m.line = p.line;
    m.src = 0;
    m.opcode = C_PROBEACK;
    m.data = '0;
    m.beats = 1;
    if (st == 2) m.param = (p.cap == CAP_N) ? TTON : (p.cap == CAP_B) ? TTOB : TTOT;
    else if (st == 1) m.param = (p.cap == CAP_N) ? BTON : BTOB;
    else m.param = NTON;
    if (st == 2 && cdirty[p.line]) begin
      m.opcode = C_PROBEACKDATA;
      m.data = cdata[p.line];
      m.beats = 2;
      cdirty[p.line] = 0;
    end
    if (st != 0) cst[p.line] = (p.cap == CAP_N) ? 0 : (p.cap == CAP_B) ? 1 : st;
    c_q.push_back(m);
    n_probe_acked++;
  endtask

  // ------------------------------------------------------------------ handshakes (sampled at the rising edge)
  int mshr_now = 0;
  always @(posedge clk) begin
    cyc++;
    if (cyc > MAXCYC) fail("watchdog");
    if (!rst) begin
      mshr_now = mshr_busy();
      if (l2_error) fail("L2 reports an ECC error");
      if (a_valid && a_ready) void'(a_q.pop_front());
      if (c_valid && c_ready_cli) begin
        c_t m;
        m = c_q[0];
        if (c_beat == m.beats - 1) begin
          if (m.opcode == C_RELEASE || m.opcode == C_RELEASEDATA) begin
            rel_sent[int'(m.src)] = 1;
            rel_last_cyc[int'(m.src)] = cyc;
          end
          c_beat = 0;
          void'(c_q.pop_front());
        end else c_beat++;
      end
      if (e_valid && e_ready) void'(e_q.pop_front());
      if (b_valid && b_ready) begin
        if (b_opcode != 3'd6) fail("B is not a Probe");
        pb_q.push_back('{line: lid_t'(b_address >> 6), cap: b_param, due: cyc + 2 + int'($urandom % 32'd6)});
      end
      if (d_valid && d_ready) on_d();
      if (pb_q.size() > 0 && pb_q[0].due <= cyc) answer_probe(pb_q.pop_front());
      if (txreq_valid && txreq_ready) on_txreq();
      if (txrsp_valid && txrsp_ready) on_txrsp();
      if (txdat_valid && txdat_ready) on_txdat();
      if (rxrsp_valid && rxrsp_ready) void'(rsp_q.pop_front());
      if (rxdat_valid && rxdat_ready) void'(dat_q.pop_front());
      if (rxsnp_valid && rxsnp_ready) void'(snp_q.pop_front());
    end
  end

  // ------------------------------------------------------------------ drivers (falling edge)
  // a head stays valid until taken: it is popped only on a handshake
  always @(negedge clk) begin
    a_valid = a_q.size() > 0;
    if (a_valid) begin
      a_opcode = A_ACQUIRE_BLOCK;
      a_param = a_q[0].param;
      a_source = a_q[0].src;
      a_address = ADDR_BITS'(a_q[0].line << 6);
    end
    c_valid = c_q.size() > 0;
    if (c_valid) begin
      c_opcode = c_q[0].opcode;
      c_param = c_q[0].param;
      c_source = c_q[0].src;
      c_address = ADDR_BITS'(c_q[0].line << 6);
      c_data = c_q[0].data[DATA_BITS*c_beat +: DATA_BITS];
    end
    e_valid = e_q.size() > 0;
    if (e_valid) e_sink = SINK_BITS'(e_q[0]);
    txreq_ready = ($urandom % 32'd4) != 0;
    txrsp_ready = ($urandom % 32'd4) != 0;
    txdat_ready = ($urandom % 32'd4) != 0;
    rxrsp_valid = rsp_q.size() > 0 && rsp_q[0].due <= cyc;
    if (rxrsp_valid) begin
      rxrsp_opcode = RSP_OP_BITS'(rsp_q[0].op);
      rxrsp_txnid = TXNID_BITS'(rsp_q[0].txnid);
      rxrsp_dbid = DBID_BITS'(rsp_q[0].dbid);
      rxrsp_resp = rsp_q[0].resp;
    end
    rxdat_valid = dat_q.size() > 0 && dat_q[0].due <= cyc;
    if (rxdat_valid) begin
      rxdat_opcode = DAT_OP_BITS'(dat_q[0].op);
      rxdat_txnid = TXNID_BITS'(dat_q[0].txnid);
      rxdat_dbid = DBID_BITS'(dat_q[0].dbid);
      rxdat_resp = dat_q[0].resp;
      rxdat_dataid = dat_q[0].dataid;
      rxdat_data = dat_q[0].data;
    end
    rxsnp_valid = snp_q.size() > 0 && snp_q[0].due <= cyc;
    if (rxsnp_valid) begin
      rxsnp_opcode = SNP_OP_BITS'(snp_q[0].op);
      rxsnp_txnid = TXNID_BITS'(snp_q[0].txnid);
      rxsnp_addr = SNP_ADDR_BITS'(snp_q[0].line << 3);   // CHI SNP address: full address >> 3
    end
  end

  // ------------------------------------------------------------------ operations of the test (falling edge)
  task automatic tick(int n = 1);
    repeat (n) @(negedge clk);
  endtask

  task automatic start_acquire(lid_t l, output int src);
    int s = next_a;
    next_a = (next_a + 1) % 32;
    if (acq_busy[s]) fail("no free Acquire source");
    if (state_of(l) != 0) fail("stand error: Acquire of a held line");
    acq_busy[s] = 1;
    acq_line[s] = l;
    a_q.push_back('{param: NTOT, src: SRC_BITS'(s), line: l});
    src = s;
  endtask

  task automatic wait_grant(int src);
    int t = 0;
    while (acq_busy[src]) begin
      tick();
      if (++t > TIMEOUT) fail($sformatf("no Grant for line %h", acq_line[src]));
    end
  endtask

  // the client writes the line it holds with T: it is now the newest value
  task automatic write_line(lid_t l);
    line_t d = rand_line();
    cdata[l] = d;
    cdirty[l] = 1;
    gold[l] = d;
  endtask

  task automatic acquire_dirty(lid_t l);
    int s;
    start_acquire(l, s);
    wait_grant(s);
    write_line(l);
  endtask

  task automatic start_release(lid_t l, output int src);
    c_t m;
    int s = next_c;
    int st = state_of(l);
    next_c = (next_c == 63) ? 32 : next_c + 1;
    if (rel_busy[s]) fail("no free Release source");
    if (st == 0) fail("stand error: Release of a line not held");
    m.line = l;
    m.src = SRC_BITS'(s);
    m.data = (st == 2) ? cdata[l] : '0;
    m.opcode = (st == 2) ? C_RELEASEDATA : C_RELEASE;
    m.param = (st == 2) ? TTON : BTON;
    m.beats = (st == 2) ? 2 : 1;
    cst[l] = 0;
    cdirty[l] = 0;
    rel_busy[s] = 1;
    rel_sent[s] = 0;
    rel_acked[s] = 0;
    c_q.push_back(m);
    src = s;
  endtask

  // Release of l while b_ready = 0 and the Probe is offered: ReleaseAck at most ACK_BOUND cycles after the last beat
  task automatic release_held(lid_t l);
    int s, t, lat;
    if (!hold_b || !b_valid) fail("stand error: no Probe is held at the start of the Release");
    if (state_of(l) != 2) fail("stand error: the released line is not held with T");
    start_release(l, s);
    t = 0;
    while (!rel_sent[s]) begin
      tick();
      if (++t > ACK_BOUND)
        fail($sformatf("no ReleaseAck: the Release of line %h was not even taken in %0d cycles (b_ready=0)", l, ACK_BOUND));
    end
    while (!rel_acked[s]) begin
      tick();
      if (cyc - rel_last_cyc[s] > ACK_BOUND)
        fail($sformatf("no ReleaseAck for line %h within %0d cycles of the last beat (b_ready=0)", l, ACK_BOUND));
    end
    lat = rel_ack_cyc[s] - rel_last_cyc[s];
    if (lat > ACK_BOUND) fail($sformatf("no ReleaseAck in time: %0d cycles", lat));
    if (!b_valid) fail("the held Probe was withdrawn by L2");
    if (lat > max_ack_lat) max_ack_lat = lat;
    n_rel_held++;
  endtask

  task automatic start_snoop(int op, lid_t l, output int txn);
    int t = next_snp;
    next_snp = (next_snp + 1) % 256;
    if (snp_open[t]) fail("no free snoop txnid");
    snp_open[t] = 1;
    snp_done[t] = 0;
    snp_line[t] = l;
    snp_beats[t] = 0;
    snp_q.push_back('{op: op, txnid: t, line: l, due: hn_due()});
    txn = t;
  endtask

  task automatic wait_snoop(int txn);
    int t = 0;
    while (!snp_done[txn]) begin
      tick();
      if (++t > TIMEOUT) fail($sformatf("snoop of line %h is not answered", snp_line[txn]));
    end
  endtask

  task automatic wait_probe(lid_t l);
    int t = 0;
    while (!(b_valid && lid_t'(b_address >> 6) == l)) begin
      tick();
      if (++t > TIMEOUT) fail($sformatf("no Probe for line %h", l));
    end
  endtask

  // all queues empty, nothing open
  function automatic bit idle();
    bit open = 0;
    for (int i = 0; i < 64; i++) open |= acq_busy[i] | rel_busy[i];
    for (int i = 0; i < 256; i++) open |= snp_open[i];
    return !open && a_q.size() == 0 && c_q.size() == 0 && e_q.size() == 0 && pb_q.size() == 0 && rsp_q.size() == 0 &&
           dat_q.size() == 0 && snp_q.size() == 0 && compack_open.num() == 0 && wr_beats.num() == 0;
  endfunction

  task automatic drain();
    int t = 0, calm = 0;
    while (calm < 100) begin
      tick();
      calm = (idle() && !b_valid && !txreq_valid && !txrsp_valid && !txdat_valid && mshr_now == 0) ? calm + 1 : 0;
      if (++t > TIMEOUT * 4) fail($sformatf("the stand does not drain (%0d MSHRs busy)", mshr_now));
    end
  endtask

  // release every line the client holds (b_ready = 1)
  task automatic cleanup();
    lid_t held [$];
    int s;
    drain();
    foreach (cst[l]) if (cst[l] != 0) held.push_back(l);
    foreach (held[i]) begin
      start_release(held[i], s);
      tick();
      while (rel_busy[s]) begin
        tick();
        if (cyc - rel_last_cyc[s] > TIMEOUT && rel_sent[s]) fail("cleanup Release is not acknowledged");
      end
    end
    drain();
  endtask

  function automatic int rand_snoop();
    case ($urandom % 32'd3)
      0: return SNP_UNIQUE;
      1: return SNP_SHARED;
      default: return SNP_ONCE;
    endcase
  endfunction

  // Q1: snoop of X (held dirty with T), Probe held, ReleaseData of the same X
  task automatic q1(int set, int tag, int op);
    lid_t x = line_of(set, tag);
    int txn;
    acquire_dirty(x);
    drain();
    hold_b = 1;
    start_snoop(op, x, txn);
    wait_probe(x);
    tick(int'($urandom % 32'd20));
    release_held(x);
    hold_b = 0;
    wait_snoop(txn);
    cleanup();
  endtask

  // Q2: Probe of X held, ReleaseData of another line of the same set
  task automatic q2(int set, int tag, int op);
    lid_t x = line_of(set, tag), y = line_of(set, tag + 1);
    int txn;
    acquire_dirty(x);
    acquire_dirty(y);
    drain();
    hold_b = 1;
    start_snoop(op, x, txn);
    wait_probe(x);
    tick(int'($urandom % 32'd20));
    release_held(y);
    hold_b = 0;
    wait_snoop(txn);
    cleanup();
  endtask

  // Q3: Probes of many sets held until the MSHRs are used up; Release of a line under Probe and of one without
  task automatic q3(int tag, bit mix);
    localparam int NSNP = 16;
    lid_t l [NSNP + 1];
    int txn [NSNP];
    lid_t x;
    int t = 0, stable = 0, last = -1;
    for (int i = 0; i <= NSNP; i++) begin
      l[i] = line_of(i, tag);
      acquire_dirty(l[i]);
    end
    drain();
    hold_b = 1;
    for (int i = 0; i < NSNP; i++) begin
      start_snoop(mix ? rand_snoop() : SNP_UNIQUE, l[i], txn[i]);
      tick(2);
    end
    while (stable < 200) begin
      tick();
      stable = (mshr_now == last) ? stable + 1 : 0;
      last = mshr_now;
      if (++t > TIMEOUT) fail("the number of busy MSHRs does not settle");
    end
    if (mshr_now < NMSHR - 1)
      fail($sformatf("stand error (non-vacuity): only %0d of %0d MSHRs are busy", mshr_now, NMSHR));
    if (mshr_now < min_mshr_q3) min_mshr_q3 = mshr_now;
    if (!b_valid) fail("stand error: no Probe is offered");
    x = lid_t'(b_address >> 6);
    release_held(x);
    release_held(l[NSNP]);   // no snoop, no Probe
    hold_b = 0;
    for (int i = 0; i < NSNP; i++) wait_snoop(txn[i]);
    cleanup();
  endtask

  // Q4: eviction Probe: Acquire into a set whose 4 ways the client holds, the Probe of the victim is held
  task automatic q4(int set, int tag);
    int held, k, s;
    lid_t v;
    lid_t n;
    k = 0;
    forever begin
      held = 0;
      foreach (cst[l]) if (cst[l] == 2 && set_of(l) == set) held++;
      if (held == NWAYS) break;
      if (k >= 24) fail("stand error: cannot fill the set with lines of the client");
      acquire_dirty(line_of(set, tag + k));
      drain();
      k++;
    end
    n = line_of(set, tag + 30);
    hold_b = 1;
    start_acquire(n, s);
    begin
      int t = 0;
      while (!b_valid) begin
        tick();
        if (++t > TIMEOUT) fail("no eviction Probe");
      end
    end
    v = lid_t'(b_address >> 6);
    if (set_of(v) != set || state_of(v) != 2) fail($sformatf("stand error: the victim %h is not a line of the set", v));
    tick(int'($urandom % 32'd20));
    release_held(v);
    hold_b = 0;
    wait_grant(s);
    write_line(n);
    drain();
    acquire_dirty(v);        // the released data must come back (checked against golden at the Grant)
    cleanup();
  endtask

  task automatic q5();
    int tag = 100;
    hn_dmin = 1;
    hn_dspan = 60;
    for (int it = 0; it < 12; it++) begin
      int c = 1 + int'($urandom % 32'd4);
      int set = int'($urandom % 32'(NSETS));
      $display("Q5 iteration %0d: Q%0d set %0d tag %0d cycle %0d", it, c, set, tag, cyc);
      case (c)
        1: q1(set, tag, rand_snoop());
        2: q2(set, tag, rand_snoop());
        3: q3(tag, 1'b1);
        default: q4(set, tag);
      endcase
      tag += 40;
    end
  endtask

  // ------------------------------------------------------------------ main
  initial begin
    void'($value$plusargs("CASE=%s", case_name));
    void'($value$plusargs("SEED=%d", seed));
    for (int i = 0; i < 64; i++) begin acq_busy[i] = 0; rel_busy[i] = 0; end
    for (int i = 0; i < 256; i++) snp_open[i] = 0;
    tick(20);
    rst = 0;
    tick(300);              // directory reset of L2 and activation of the CHI link
    case (case_name)
      "Q1": q1(3, 1, SNP_UNIQUE);
      "Q2": q2(5, 1, SNP_UNIQUE);
      "Q3": q3(1, 1'b0);
      "Q4": q4(9, 1);
      "Q5": q5();
      default: fail({"unknown CASE ", case_name});
    endcase
    drain();
    $display("RESULT: PASS releases_held=%0d max_ack_latency=%0d snoops=%0d probe_acks=%0d min_mshr_q3=%0d cycles=%0d",
             n_rel_held, max_ack_lat, n_snp_done, n_probe_acked, min_mshr_q3 == 1000 ? 0 : min_mshr_q3, cyc);
    $finish;
  end
endmodule

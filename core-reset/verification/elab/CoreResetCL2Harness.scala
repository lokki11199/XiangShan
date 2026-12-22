/***************************************************************************************
* RTL test bench of the real CoupledL2 (tl2chi): a Release is acknowledged while a Probe is held (b_ready = 0).
* Verification only, not part of the patch. Copy into src/main/scala/xiangshan/ and run:
*   mill -i xiangshan.runMain xiangshan.CoreResetCL2Elab <outdir> cl2_release
* (scripts/run_cl2.sh elab does this). TESTPLAN section 9.
*
* DUT: TL2CHICoupledL2 (one bank, 4 ways x 32 sets, 16 MSHRs, no prefetch; ECC, data check and CHI issue of
* XSNoCTopConfig) + openLLC.RNLinkMonitor (link layer and L-credits of the home node side).
* Upstream: one TL-C client (64 sources) and one TL-UL client, both as flat ports of the module.
* Downstream: the decoupled CHI channels of the link monitor as flat ports, only the fields the stand uses.
* The wiring of the TL side follows coupledL2/src/test/scala/chi/TestTop.scala.
* Also writes params.svh (widths the stand reads from the elaboration).
***************************************************************************************/

package xiangshan

import chisel3._
import chisel3.util._
import _root_.circt.stage.ChiselStage
import org.chipsalliance.cde.config._
import freechips.rocketchip.diplomacy._
import freechips.rocketchip.tile.MaxHartIdBits
import freechips.rocketchip.tilelink._
import huancun.{AliasField, BankBitsKey, PrefetchField}
import coupledL2.{EnableCHI, EnableL2ClockGate, L2ParamKey, VaddrField}
import coupledL2.tl2chi.{CHIAddrWidthKey, CHIIssue, CHIQoSKey, NonSecureKey, TL2CHICoupledL2}
import openLLC.RNLinkMonitor
import utility.{ChiselDB, Constantin, LogUtilsOptionsKey, PerfCounterOptionsKey, ReqSourceField}

object CoreResetCL2Harness {
  // where params.svh goes (set by CoreResetCL2Elab before the module is built)
  var paramsPath: Option[String] = None
  val RN_ID = 5 // node id of L2
  val HN_ID = 0 // node id of the stand (SAM of L2 maps everything to 0)
}

class CoreResetCL2Harness(l2cfg: Parameters)(implicit p: Parameters) extends LazyModule {
  override lazy val desiredName = "CoreResetCL2Harness"

  private val l2p = l2cfg(L2ParamKey)
  private val l2 = LazyModule(new TL2CHICoupledL2()(l2cfg))

  private val l1d = TLClientNode(Seq(TLMasterPortParameters.v2(
    masters = Seq(TLMasterParameters.v1(
      name = "l1d",
      sourceId = IdRange(0, 64),
      supportsProbe = TransferSizes(l2p.blockBytes)
    )),
    channelBytes = TLChannelBeatBytes(l2p.blockBytes),
    minLatency = 1,
    echoFields = Nil,
    requestFields = Seq(AliasField(2), VaddrField(l2p.clientCaches.head.vaddrBitsOpt.get), PrefetchField(), ReqSourceField()),
    responseKeys = l2p.respKey
  )))
  private val l1i = TLClientNode(Seq(TLMasterPortParameters.v1(
    clients = Seq(TLMasterParameters.v1(name = "l1i", sourceId = IdRange(0, 64)))
  )))
  private val mmio = TLClientNode(Seq(TLMasterPortParameters.v1(
    clients = Seq(TLMasterParameters.v1(name = "uncache", sourceId = IdRange(0, 16)))
  )))

  private val binder = BankBinder(1, 64)
  private val xbar = TLXbar()
  xbar := TLBuffer() := l1d
  xbar := TLBuffer() := l1i
  l2.managerNode := TLXbar() :=* binder :*= l2.node :*= xbar
  l2.mmioBridge.mmioNode := mmio

  lazy val module = new LazyModuleImp(this) with RequireAsyncReset {
    val (tl, e) = l1d.out.head
    val (ul, ue) = l1i.out.head
    val (mm, _) = mmio.out.head

    val mon = Module(new RNLinkMonitor()(l2cfg))
    mon.io.out <> l2.module.io_chi
    mon.io.nodeID := CoreResetCL2Harness.HN_ID.U
    mon.io.entranceID := CoreResetCL2Harness.RN_ID.U
    l2.module.io_nodeID := CoreResetCL2Harness.RN_ID.U
    l2.module.io.hartId := 0.U
    l2.module.io.pfCtrlFromCore := DontCare
    l2.module.io.debugTopDown := DontCare
    l2.module.io.l2_tlb_req <> DontCare
    dontTouch(l2.module.io)

    val l2_error = IO(Output(Bool()))
    l2_error := l2.module.io.error.valid

    mm.a.valid := false.B
    mm.a.bits := DontCare
    mm.d.ready := true.B

    // ---------------------------------------------------------------- TL-C client
    val a_valid = IO(Input(Bool()))
    val a_ready = IO(Output(Bool()))
    val a_opcode = IO(Input(UInt(3.W)))
    val a_param = IO(Input(UInt(3.W)))
    val a_source = IO(Input(UInt(e.bundle.sourceBits.W)))
    val a_address = IO(Input(UInt(e.bundle.addressBits.W)))
    tl.a.valid := a_valid
    a_ready := tl.a.ready
    tl.a.bits := 0.U.asTypeOf(tl.a.bits)
    tl.a.bits.opcode := a_opcode
    tl.a.bits.param := a_param
    tl.a.bits.size := log2Ceil(l2p.blockBytes).U
    tl.a.bits.source := a_source
    tl.a.bits.address := a_address
    tl.a.bits.mask := Fill(tl.a.bits.mask.getWidth, 1.U(1.W))

    val b_valid = IO(Output(Bool()))
    val b_ready = IO(Input(Bool()))
    val b_opcode = IO(Output(UInt(3.W)))
    val b_param = IO(Output(UInt(2.W)))
    val b_address = IO(Output(UInt(e.bundle.addressBits.W)))
    b_valid := tl.b.valid
    tl.b.ready := b_ready
    b_opcode := tl.b.bits.opcode
    b_param := tl.b.bits.param
    b_address := tl.b.bits.address

    val c_valid = IO(Input(Bool()))
    val c_ready = IO(Output(Bool()))
    val c_opcode = IO(Input(UInt(3.W)))
    val c_param = IO(Input(UInt(3.W)))
    val c_source = IO(Input(UInt(e.bundle.sourceBits.W)))
    val c_address = IO(Input(UInt(e.bundle.addressBits.W)))
    val c_data = IO(Input(UInt(e.bundle.dataBits.W)))
    tl.c.valid := c_valid
    c_ready := tl.c.ready
    tl.c.bits := 0.U.asTypeOf(tl.c.bits)
    tl.c.bits.opcode := c_opcode
    tl.c.bits.param := c_param
    tl.c.bits.size := log2Ceil(l2p.blockBytes).U
    tl.c.bits.source := c_source
    tl.c.bits.address := c_address
    tl.c.bits.data := c_data

    val d_valid = IO(Output(Bool()))
    val d_ready = IO(Input(Bool()))
    val d_opcode = IO(Output(UInt(3.W)))
    val d_param = IO(Output(UInt(2.W)))
    val d_source = IO(Output(UInt(e.bundle.sourceBits.W)))
    val d_sink = IO(Output(UInt(e.bundle.sinkBits.W)))
    val d_denied = IO(Output(Bool()))
    val d_corrupt = IO(Output(Bool()))
    val d_data = IO(Output(UInt(e.bundle.dataBits.W)))
    d_valid := tl.d.valid
    tl.d.ready := d_ready
    d_opcode := tl.d.bits.opcode
    d_param := tl.d.bits.param
    d_source := tl.d.bits.source
    d_sink := tl.d.bits.sink
    d_denied := tl.d.bits.denied
    d_corrupt := tl.d.bits.corrupt
    d_data := tl.d.bits.data

    val e_valid = IO(Input(Bool()))
    val e_ready = IO(Output(Bool()))
    val e_sink = IO(Input(UInt(e.bundle.sinkBits.W)))
    tl.e.valid := e_valid
    e_ready := tl.e.ready
    tl.e.bits.sink := e_sink

    // ---------------------------------------------------------------- TL-UL client (Get only)
    val ul_a_valid = IO(Input(Bool()))
    val ul_a_ready = IO(Output(Bool()))
    val ul_a_source = IO(Input(UInt(ue.bundle.sourceBits.W)))
    val ul_a_address = IO(Input(UInt(ue.bundle.addressBits.W)))
    val ul_d_valid = IO(Output(Bool()))
    val ul_d_data = IO(Output(UInt(ue.bundle.dataBits.W)))
    ul.a.valid := ul_a_valid
    ul_a_ready := ul.a.ready
    ul.a.bits := 0.U.asTypeOf(ul.a.bits)
    ul.a.bits.opcode := TLMessages.Get
    ul.a.bits.size := log2Ceil(l2p.blockBytes).U
    ul.a.bits.source := ul_a_source
    ul.a.bits.address := ul_a_address
    ul.a.bits.mask := Fill(ul.a.bits.mask.getWidth, 1.U(1.W))
    ul.d.ready := true.B
    ul_d_valid := ul.d.valid
    ul_d_data := ul.d.bits.data

    // ---------------------------------------------------------------- CHI, from L2 (requests, responses, data)
    private val rn = mon.io.in
    val txreq_valid = IO(Output(Bool()))
    val txreq_ready = IO(Input(Bool()))
    val txreq_opcode = IO(Output(UInt(rn.tx.req.bits.opcode.getWidth.W)))
    val txreq_addr = IO(Output(UInt(rn.tx.req.bits.addr.getWidth.W)))
    val txreq_txnid = IO(Output(UInt(rn.tx.req.bits.txnID.getWidth.W)))
    txreq_valid := rn.tx.req.valid
    rn.tx.req.ready := txreq_ready
    txreq_opcode := rn.tx.req.bits.opcode
    txreq_addr := rn.tx.req.bits.addr
    txreq_txnid := rn.tx.req.bits.txnID

    val txrsp_valid = IO(Output(Bool()))
    val txrsp_ready = IO(Input(Bool()))
    val txrsp_opcode = IO(Output(UInt(rn.tx.rsp.bits.opcode.getWidth.W)))
    val txrsp_txnid = IO(Output(UInt(rn.tx.rsp.bits.txnID.getWidth.W)))
    val txrsp_resp = IO(Output(UInt(3.W)))
    val txrsp_resperr = IO(Output(UInt(2.W)))
    txrsp_valid := rn.tx.rsp.valid
    rn.tx.rsp.ready := txrsp_ready
    txrsp_opcode := rn.tx.rsp.bits.opcode
    txrsp_txnid := rn.tx.rsp.bits.txnID
    txrsp_resp := rn.tx.rsp.bits.resp
    txrsp_resperr := rn.tx.rsp.bits.respErr

    val txdat_valid = IO(Output(Bool()))
    val txdat_ready = IO(Input(Bool()))
    val txdat_opcode = IO(Output(UInt(rn.tx.dat.bits.opcode.getWidth.W)))
    val txdat_txnid = IO(Output(UInt(rn.tx.dat.bits.txnID.getWidth.W)))
    val txdat_resp = IO(Output(UInt(3.W)))
    val txdat_resperr = IO(Output(UInt(2.W)))
    val txdat_dataid = IO(Output(UInt(2.W)))
    val txdat_data = IO(Output(UInt(rn.tx.dat.bits.data.getWidth.W)))
    txdat_valid := rn.tx.dat.valid
    rn.tx.dat.ready := txdat_ready
    txdat_opcode := rn.tx.dat.bits.opcode
    txdat_txnid := rn.tx.dat.bits.txnID
    txdat_resp := rn.tx.dat.bits.resp
    txdat_resperr := rn.tx.dat.bits.respErr
    txdat_dataid := rn.tx.dat.bits.dataID
    txdat_data := rn.tx.dat.bits.data

    // ---------------------------------------------------------------- CHI, to L2 (responses, data, snoops)
    val rxrsp_valid = IO(Input(Bool()))
    val rxrsp_ready = IO(Output(Bool()))
    val rxrsp_opcode = IO(Input(UInt(rn.rx.rsp.bits.opcode.getWidth.W)))
    val rxrsp_txnid = IO(Input(UInt(rn.rx.rsp.bits.txnID.getWidth.W)))
    val rxrsp_dbid = IO(Input(UInt(rn.rx.rsp.bits.dbID.getWidth.W)))
    val rxrsp_resp = IO(Input(UInt(3.W)))
    rn.rx.rsp.valid := rxrsp_valid
    rxrsp_ready := rn.rx.rsp.ready
    rn.rx.rsp.bits := 0.U.asTypeOf(rn.rx.rsp.bits)
    rn.rx.rsp.bits.opcode := rxrsp_opcode
    rn.rx.rsp.bits.txnID := rxrsp_txnid
    rn.rx.rsp.bits.dbID := rxrsp_dbid
    rn.rx.rsp.bits.resp := rxrsp_resp

    val rxdat_valid = IO(Input(Bool()))
    val rxdat_ready = IO(Output(Bool()))
    val rxdat_opcode = IO(Input(UInt(rn.rx.dat.bits.opcode.getWidth.W)))
    val rxdat_txnid = IO(Input(UInt(rn.rx.dat.bits.txnID.getWidth.W)))
    val rxdat_dbid = IO(Input(UInt(rn.rx.dat.bits.dbID.getWidth.W)))
    val rxdat_resp = IO(Input(UInt(3.W)))
    val rxdat_dataid = IO(Input(UInt(2.W)))
    val rxdat_data = IO(Input(UInt(rn.rx.dat.bits.data.getWidth.W)))
    rn.rx.dat.valid := rxdat_valid
    rxdat_ready := rn.rx.dat.ready
    rn.rx.dat.bits := 0.U.asTypeOf(rn.rx.dat.bits)
    rn.rx.dat.bits.opcode := rxdat_opcode
    rn.rx.dat.bits.txnID := rxdat_txnid
    rn.rx.dat.bits.dbID := rxdat_dbid
    rn.rx.dat.bits.homeNID := CoreResetCL2Harness.HN_ID.U
    rn.rx.dat.bits.resp := rxdat_resp
    rn.rx.dat.bits.dataID := rxdat_dataid
    rn.rx.dat.bits.data := rxdat_data
    rn.rx.dat.bits.be := Fill(rn.rx.dat.bits.be.getWidth, 1.U(1.W))
    // odd parity per byte, as RXDAT of CoupledL2 checks it (dataCheck = "oddparity")
    rn.rx.dat.bits.dataCheck.foreach(_ := VecInit((0 until rxdat_data.getWidth / 8).map(i =>
      !rxdat_data(8 * i + 7, 8 * i).xorR)).asUInt)

    val rxsnp_valid = IO(Input(Bool()))
    val rxsnp_ready = IO(Output(Bool()))
    val rxsnp_opcode = IO(Input(UInt(rn.rx.snp.bits.opcode.getWidth.W)))
    val rxsnp_txnid = IO(Input(UInt(rn.rx.snp.bits.txnID.getWidth.W)))
    val rxsnp_addr = IO(Input(UInt(rn.rx.snp.bits.addr.getWidth.W)))
    rn.rx.snp.valid := rxsnp_valid
    rxsnp_ready := rn.rx.snp.ready
    rn.rx.snp.bits := 0.U.asTypeOf(rn.rx.snp.bits)
    rn.rx.snp.bits.opcode := rxsnp_opcode
    rn.rx.snp.bits.txnID := rxsnp_txnid
    rn.rx.snp.bits.addr := rxsnp_addr
    rn.rx.snp.bits.doNotGoToSD := true.B

    CoreResetCL2Harness.paramsPath.foreach { path =>
      val lines = Seq(
        "ADDR_BITS"      -> e.bundle.addressBits,
        "DATA_BITS"      -> e.bundle.dataBits,
        "SRC_BITS"       -> e.bundle.sourceBits,
        "SINK_BITS"      -> e.bundle.sinkBits,
        "UL_SRC_BITS"    -> ue.bundle.sourceBits,
        "UL_ADDR_BITS"   -> ue.bundle.addressBits,
        "REQ_OP_BITS"    -> rn.tx.req.bits.opcode.getWidth,
        "REQ_ADDR_BITS"  -> rn.tx.req.bits.addr.getWidth,
        "RSP_OP_BITS"    -> rn.tx.rsp.bits.opcode.getWidth,
        "DAT_OP_BITS"    -> rn.tx.dat.bits.opcode.getWidth,
        "SNP_OP_BITS"    -> rn.rx.snp.bits.opcode.getWidth,
        "SNP_ADDR_BITS"  -> rn.rx.snp.bits.addr.getWidth,
        "TXNID_BITS"     -> rn.tx.req.bits.txnID.getWidth,
        "DBID_BITS"      -> rn.rx.dat.bits.dbID.getWidth,
        "CHI_DATA_BITS"  -> rn.rx.dat.bits.data.getWidth,
        "BLOCK_BYTES"    -> l2p.blockBytes,
        "NSETS"          -> l2p.sets,
        "NWAYS"          -> l2p.ways,
        "NMSHR"          -> l2p.mshrs
      )
      val text = "// written by CoreResetCL2Harness: widths of the elaborated L2\n" +
        lines.map { case (n, v) => s"localparam int $n = $v;\n" }.mkString
      java.nio.file.Files.write(java.nio.file.Paths.get(path), text.getBytes("UTF-8"))
    }
  }
}

object CoreResetCL2Elab {
  private val firtoolOpts = Array("-O=release", "--disable-annotation-unknown",
    "--lowering-options=explicitBitcast,disallowLocalVariables,disallowPortDeclSharing,locationInfoStyle=none")

  def emit(dir: String): Unit = {
    // --issue E.b: the default ISSUE of `make verilog` (Makefile), which builds XSNoCTopConfig
    val (config, _, _) = top.ArgParser.parse(
      Array("--config", "XSNoCTopConfig", "--issue", "E.b", "--fpga-platform", "--dfx", "false"))
    val base = config(XSTileKey).head.L2CacheParamsOpt.get
    val l2param = base.copy(
      name = "L2", ways = 4, sets = 32, mshrs = 16, prefetch = Nil, hartId = 0,
      FPGAPlatform = true, enablePerf = false, enableRollingDB = false, enableMonitor = false,
      enableTLLog = false, enableCHILog = false, elaboratedTopDown = false,
      hasMbist = false, hasSramCtl = false, PrivateClintRange = None)
    // the same set of keys L2Top gives to the L2 (xiangshan/L2Top.scala)
    val l2cfg = new Config((_, _, _) => {
      case L2ParamKey => l2param
      case EnableCHI => true
      case EnableL2ClockGate => true
      case CHIIssue => config(CHIIssue)
      case CHIAddrWidthKey => config(CHIAddrWidthKey)
      case NonSecureKey => config(NonSecureKey)
      case CHIQoSKey => config(CHIQoSKey)
      case BankBitsKey => 0
      case MaxHartIdBits => config(MaxHartIdBits)
      case LogUtilsOptionsKey => config(LogUtilsOptionsKey)
      case PerfCounterOptionsKey => config(PerfCounterOptionsKey)
    })
    Constantin.init(false)
    ChiselDB.init(false)
    new java.io.File(dir).mkdirs()
    CoreResetCL2Harness.paramsPath = Some(s"$dir/params.svh")
    println(s"CoreResetCL2Elab: CHI issue ${config(CHIIssue)}, L2 $l2param")
    val h = DisableMonitors(p => LazyModule(new CoreResetCL2Harness(l2cfg)(p)))(config)
    ChiselStage.emitSystemVerilogFile(h.module, Array("--target-dir", dir), firtoolOpts)
  }

  def main(args: Array[String]): Unit = {
    val outDir = args.headOption.getOrElse("build/core_reset_elab")
    val targets = if (args.length > 1) args(1).split(",").toSeq else Seq("cl2_release")
    targets.foreach {
      case "cl2_release" => emit(s"$outDir/cl2_release")
      case t => println(s"CoreResetCL2Elab: unknown target $t")
    }
  }
}

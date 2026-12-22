/***************************************************************************************
* Copyright (c) 2020-2021 Institute of Computing Technology, Chinese Academy of Sciences
* Copyright (c) 2020-2021 Peng Cheng Laboratory
*
* XiangShan is licensed under Mulan PSL v2.
* You can use this software according to the terms and conditions of the Mulan PSL v2.
* You may obtain a copy of Mulan PSL v2 at:
*          http://license.coscl.org.cn/MulanPSL2
*
* THIS SOFTWARE IS PROVIDED ON AN "AS IS" BASIS, WITHOUT WARRANTIES OF ANY KIND,
* EITHER EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO NON-INFRINGEMENT,
* MERCHANTABILITY OR FIT FOR A PARTICULAR PURPOSE.
*
* See the Mulan PSL v2 for more details.
***************************************************************************************/

package xiangshan

import org.chipsalliance.cde.config.{Config, Parameters}
import chisel3._
import chisel3.util.{Valid, ValidIO, log2Up}
import freechips.rocketchip.diplomacy._
import freechips.rocketchip.interrupts._
import freechips.rocketchip.tile.{BusErrorUnit, BusErrorUnitParams, BusErrors}
import freechips.rocketchip.tilelink._
import freechips.rocketchip.amba.axi4._
import system.HasSoCParameter
import top.{ArgParser, BusPerfMonitor, Generator}
import utility._
import freechips.rocketchip.util.AsyncResetSynchronizerShiftReg
import utility.sram.SramBroadcastBundle
import coupledL2.{EnableCHI, L2ParamKey, PrefetchRecv}
import coupledL2.tl2chi.{PortIO, LCrdyIn}
import xiangshan.backend.trace.TraceCoreInterface

class XSTile()(implicit p: Parameters) extends LazyModule
  with HasXSParameter
  with HasSoCParameter
{
  override def shouldBeInlined: Boolean = false
  val core = LazyModule(new XSCore())
  val l2top = LazyModule(new L2Top())

  val enableL2 = coreParams.L2CacheParamsOpt.isDefined
  val txSourceReady = p(L2ParamKey).txSourceReady
// =========== Public Ports ============
  val memBlock = core.memBlock.inner
  val core_l3_pf_port = memBlock.l3_pf_sender_opt
  val memory_port = if (enableCHI && enableL2) None else Some(l2top.inner.memory_port.get)
  val tl_uncache = l2top.inner.mmio_port
  val sep_tl_opt = l2top.inner.sep_tl_port_opt
  val beu_int_source = l2top.inner.beu_int_node
  val core_reset_sink = BundleBridgeSink(Some(() => Reset()))
  val clint_int_node = l2top.inner.clint_int_node
  val plic_int_node = l2top.inner.plic_int_node
  val debug_int_node = l2top.inner.debug_int_node
  val nmi_int_node = l2top.inner.nmi_int_node
  memBlock.clint_int_sink := IntBuffer() := clint_int_node
  memBlock.plic_int_sink :*= IntBuffer() :*= plic_int_node
  memBlock.debug_int_sink := IntBuffer() := debug_int_node
  memBlock.nmi_int_sink   := IntBuffer() := nmi_int_node
  memBlock.beu_local_int_sink := l2top.inner.beu_local_int_source_buffer

  // =========== Core-only reset (EnableCoreReset, see CoreReset.scala) ============
  if (EnableCoreReset) {
    require(enableL2 && coreParams.dcacheParametersOpt.nonEmpty, "EnableCoreReset needs L2 and a real DCache")
    require(memBlock.l3_pf_sender_opt.isEmpty, "EnableCoreReset: L1 prefetch to a TileLink L3 is not supported")
  }
  // a gate on every TileLink edge of XSCore; without EnableCoreReset the edge is upstream's
  val coreGates = scala.collection.mutable.ListBuffer[TLQuiesceGate]()
  private def gated(name: String, early: Boolean)(source: TLOutwardNode): TLOutwardNode =
    if (!EnableCoreReset) source
    else {
      val gate = LazyModule(new TLQuiesceGate(name, early, answerProbes = name == "l1d" && !CoreResetKeepL1))
        .suggestName(s"gate_$name")
      coreGates += gate
      gate.node := source
      gate.node
    }
  // the bridge of the L1 -> L2 prefetch hints is cut in two, so that XSTileImp can mask it
  val l2_pf_cut = Option.when(EnableCoreReset && l2top.inner.l2cache.exists(_.pf_recv_node.nonEmpty)) {
    val l2_pf_from_core = BundleBridgeSink(Some(() => new PrefetchRecv))
    val l2_pf_to_l2 = BundleBridgeSource(() => new PrefetchRecv)
    l2_pf_from_core := memBlock.l2_pf_sender_opt.get
    (l2_pf_from_core, l2_pf_to_l2)
  }

  // =========== Components' Connection ============
  // L1 to l1_xbar
  coreParams.dcacheParametersOpt.map { _ =>
    l2top.inner.misc_l2_pmu := l2top.inner.l1d_logger := gated("l1d", early = false)(
      memBlock.dcache_port := memBlock.l1d_to_l2_buffer.node := memBlock.dcache.clientNode)
  }

  l2top.inner.misc_l2_pmu := l2top.inner.l1i_logger := gated("l1i", early = true)(memBlock.frontendBridge.icache_node)
  if (!coreParams.softPTW) {
    l2top.inner.misc_l2_pmu := l2top.inner.ptw_logger := l2top.inner.ptw_to_l2_buffer.node :=
      gated("ptw", early = true)(memBlock.ptw_to_l2_buffer.node)
  }

  // L2 Prefetch
  l2top.inner.l2cache match {
    case Some(l2) =>
      l2.pf_recv_node.foreach(recv => {
        println("Connecting L1 prefetcher to L2!")
        recv := l2_pf_cut.map(_._2).getOrElse(memBlock.l2_pf_sender_opt.get)
      })
    case None =>
  }

  val core_l3_tpmeta_source_port = l2top.inner.l2cache match {
    case Some(l2) => l2.tpmeta_source_node
    case None => None
  }
  val core_l3_tpmeta_sink_port = l2top.inner.l2cache match {
    case Some(l2) => l2.tpmeta_sink_node
    case None => None
  }

  // mmio
  l2top.inner.i_mmio_port := l2top.inner.i_mmio_buffer.node :=
    gated("i_mmio", early = true)(memBlock.frontendBridge.instr_uncache_node)
  if (soc.EnableICacheCtrl) {
    // the core is the manager here. Not early: the MMIO access of the core itself must still reach it in sQuiesce
    memBlock.frontendBridge.icachectrl_node := gated("icachectrl", early = false)(l2top.inner.icachectrl_port_opt.get)
  }
  l2top.inner.d_mmio_port := gated("d_mmio", early = true)(memBlock.uncache_port)

  // =========== IO Connection ============
  class XSTileImp(wrapper: LazyModule) extends LazyModuleImp(wrapper) {
    val io = IO(new Bundle {
      val cold_reset = Option.when(EnableColdReset)(Input(Reset()))
      val hartId = Input(UInt(hartIdLen.W))
      val msiInfo = Input(ValidIO(UInt(soc.IMSICParams.MSI_INFO_WIDTH.W)))
      val msiAck = Output(Bool())
      val teemsiInfo = Option.when(soc.IMSICParams.HasTEEIMSIC)(Input(ValidIO(UInt(soc.IMSICParams.MSI_INFO_WIDTH.W))))
      val teemsiAck = Option.when(soc.IMSICParams.HasTEEIMSIC)(Output(Bool()))
      val reset_vector = Input(UInt(PAddrBits.W))
      val reset_mtvec  = Option.when(enableResetMtvec)(Input(UInt(PAddrBits.W)))
      val cpu_halt = Output(Bool())
      val cpu_crtical_error = Output(Bool())
      val hartIsInReset = Output(Bool())
      val traceCoreInterface = new TraceCoreInterface
      val debugTopDown = new Bundle {
        val robHeadPaddr = Valid(UInt(PAddrBits.W))
        val l3MissMatch = Input(Bool())
      }
      val l3Miss = Input(Bool())
      val chi = if (enableCHI) Some(new PortIO) else None
      val nodeID = if (enableCHI) Some(Input(UInt(NodeIDWidth.W))) else None
      val clintTime = Input(ValidIO(UInt(64.W)))
      val dft = Option.when(hasDFT)(Input(new SramBroadcastBundle))
      val dft_reset = Option.when(hasMbist)(Input(new DFTResetSignals()))
      val l2_flush_en = Option.when(EnablePowerDown) (Output(Bool()))
      val l2_flush_done = Option.when(EnablePowerDown) (Output(Bool()))
      // reset of XSCore alone. Requests: asynchronous levels from flip-flops, held until core_reset_busy; never
      // cancelled. debug_reset: ndmreset, hart_reset: hartreset of this hart, core_reset_req: the cluster
      val debug_reset = Option.when(EnableCoreReset) (Input(Bool()))
      val hart_reset = Option.when(EnableCoreReset) (Input(Bool()))
      val core_reset_req = Option.when(EnableCoreReset) (Input(Bool()))
      // tile clock: the sequence is running / the reset of XSCore is asserted (the core runs only when busy is 0)
      val core_reset_busy = Option.when(EnableCoreReset) (Output(Bool()))
      val core_in_reset = Option.when(EnableCoreReset) (Output(Bool()))
      val lcrdy = Option.when(txSourceReady) (new LCrdyIn)
    })
    l2top.module.io.cold_reset.zip(io.cold_reset).foreach { case (l2topReset, tileReset) =>
      l2topReset := tileReset
    }

    dontTouch(io.hartId)
    dontTouch(io.msiInfo)
    io.teemsiInfo.foreach(dontTouch(_))
    if (!io.chi.isEmpty) { dontTouch(io.chi.get) }

    val core_soft_rst = core_reset_sink.in.head._1 // unused

    l2top.module.io.hartId.fromTile := io.hartId
    core.module.io.hartId := l2top.module.io.hartId.toCore
    core.module.io.reset_vector := l2top.module.io.reset_vector.toCore
    core.module.io.reset_mtvec.foreach(_ := l2top.module.io.reset_mtvec.get.toCore)
    core.module.io.msiInfo := l2top.module.io.msiInfo.toCore
    l2top.module.io.msiInfo.fromTile := io.msiInfo
    core.module.io.teemsiInfo zip l2top.module.io.teemsiInfo foreach { case (core_teemsiInfo, l2top_teemsiInfo) =>
      core_teemsiInfo := l2top_teemsiInfo.toCore
    }
    l2top.module.io.teemsiInfo zip io.teemsiInfo foreach { case (l2top_teemsiInfo, io_teemsiInfo) =>
      l2top_teemsiInfo.fromTile := io_teemsiInfo
    }
    core.module.io.clintTime := l2top.module.io.clintTime.toCore
    l2top.module.io.clintTime.fromTile := io.clintTime
    l2top.module.io.reset_vector.fromTile := io.reset_vector
    l2top.module.io.reset_mtvec.foreach(x => x.fromTile := io.reset_mtvec.get)
    l2top.module.io.cpu_halt.fromCore := core.module.io.cpu_halt
    io.cpu_halt := l2top.module.io.cpu_halt.toTile
    l2top.module.io.cpu_critical_error.fromCore := core.module.io.cpu_critical_error
    io.cpu_crtical_error := l2top.module.io.cpu_critical_error.toTile
    l2top.module.io.msiAck.fromCore := core.module.io.msiAck
    io.msiAck := l2top.module.io.msiAck.toTile
    l2top.module.io.teemsiAck zip core.module.io.teemsiAck foreach { case (l2top_teemsiAck, core_teemsiAck) =>
      l2top_teemsiAck.fromCore := core_teemsiAck
    }
    io.teemsiAck zip l2top.module.io.teemsiAck foreach { case (io_teemsiAck, l2top_teemsiAck) =>
      io_teemsiAck := l2top_teemsiAck.toTile
    }

    l2top.module.io.hartIsInReset.resetInFrontend := core.module.io.resetInFrontend
    io.hartIsInReset := l2top.module.io.hartIsInReset.toTile
    l2top.module.io.traceCoreInterface.fromCore <> core.module.io.traceCoreInterface
    io.traceCoreInterface <> l2top.module.io.traceCoreInterface.toTile

    l2top.module.io.beu_errors.icache <> core.module.io.beu_errors.icache
    l2top.module.io.beu_errors.dcache <> core.module.io.beu_errors.dcache
    l2top.module.io.beu_errors.uncache <> core.module.io.beu_errors.uncache

    l2top.module.io.l2_flush_en.foreach { _ := core.module.io.l2_flush_en }
    io.l2_flush_en.foreach { _ := core.module.io.l2_flush_en }
    core.module.io.l2_flush_done := l2top.module.io.l2_flush_done.getOrElse(false.B)
    io.l2_flush_done.foreach { _ := l2top.module.io.l2_flush_done.getOrElse(false.B) }
    io.lcrdy.foreach { in => l2top.module.io.lcrdy.foreach( out => out := in ) }

    l2top.module.io.dft.zip(io.dft).foreach({ case (a, b) => a := b })
    l2top.module.io.dft_reset.zip(io.dft_reset).foreach({ case (a, b) => a := b })
    core.module.io.dft.zip(io.dft).foreach({ case (a, b) => a := b })
    core.module.io.dft_reset.zip(io.dft_reset).foreach({ case (a, b) => a := b })

    if (enableL2) {
      // TODO: add ECC interface of L2
      l2top.module.io.pfCtrlFromCore := core.module.io.l2PfCtrl

      l2top.module.io.beu_errors.l2 <> 0.U.asTypeOf(l2top.module.io.beu_errors.l2)
      core.module.io.l2_hint.bits.sourceId := l2top.module.io.l2_hint.bits.sourceId
      core.module.io.l2_hint.bits.isKeyword := l2top.module.io.l2_hint.bits.isKeyword
      core.module.io.l2_hint.valid := l2top.module.io.l2_hint.valid

      core.module.io.l2PfqBusy := false.B
      core.module.io.debugTopDown.l2MissMatch := l2top.module.io.debugTopDown.l2MissMatch
      l2top.module.io.debugTopDown.robHeadPaddr := core.module.io.debugTopDown.robHeadPaddr
      l2top.module.io.debugTopDown.robTrueCommit := core.module.io.debugTopDown.robTrueCommit
      l2top.module.io.l2_pmp_resp := core.module.io.l2_pmp_resp
      core.module.io.l2_tlb_req <> l2top.module.io.l2_tlb_req
      core.module.io.topDownInfo.l2Miss := l2top.module.io.l2Miss

      core.module.io.perfEvents <> l2top.module.io.perfEvents
    } else {

      l2top.module.io.beu_errors.l2 <> 0.U.asTypeOf(l2top.module.io.beu_errors.l2)
      core.module.io.l2_hint.bits.sourceId := l2top.module.io.l2_hint.bits.sourceId
      core.module.io.l2_hint.bits.isKeyword := l2top.module.io.l2_hint.bits.isKeyword
      core.module.io.l2_hint.valid := l2top.module.io.l2_hint.valid

      core.module.io.l2PfqBusy := false.B
      core.module.io.debugTopDown.l2MissMatch := false.B
      core.module.io.topDownInfo.l2Miss := false.B

      core.module.io.l2_tlb_req.req.valid := false.B
      core.module.io.l2_tlb_req.req.bits := DontCare
      core.module.io.l2_tlb_req.req_kill := DontCare
      core.module.io.l2_tlb_req.resp.ready := true.B

      core.module.io.perfEvents <> DontCare
    }

    io.debugTopDown.robHeadPaddr := core.module.io.debugTopDown.robHeadPaddr
    core.module.io.debugTopDown.l3MissMatch := io.debugTopDown.l3MissMatch
    l2top.module.io.l3Miss.fromTile := io.l3Miss
    core.module.io.topDownInfo.l3Miss := l2top.module.io.l3Miss.toCore

    io.chi.foreach(_ <> l2top.module.io.chi.get)
    l2top.module.io.nodeID.foreach(_ := io.nodeID.get)

    if (EnableCoreReset) {
      val coreResetCtrl = Module(new CoreResetCtrl())
      val ctl = coreResetCtrl.io
      // one synchroniser per asynchronous source, combined after it
      ctl.req := Seq(io.debug_reset.get, io.hart_reset.get, io.core_reset_req.get)
        .map(AsyncResetSynchronizerShiftReg(_, 3, 0)).reduce(_ || _)
      io.core_reset_busy.get := ctl.busy
      io.core_in_reset.get := ctl.coreReset

      coreGates.foreach { g =>
        g.module.io.block := (if (g.early) ctl.busy else ctl.drain)
        g.module.io.isolate := ctl.isolate
      }
      ctl.earlyQuiet := coreGates.filter(_.early).map(_.module.io.quiet).reduce(_ && _)
      ctl.gatesQuiet := coreGates.map(_.module.io.quiet).reduce(_ && _)

      val l1 = core.module.io.l1_reset.get
      l1.block := ctl.busy
      ctl.missIdle := l1.missIdle
      ctl.idle := l1.idle
      ctl.coreInReset := core.module.io.resetInFrontend

      // the reset of XSCore and of the bus error unit, which holds errors of the software that ran before
      val coreBaseReset = if (debugOpts.ResetGen) l2top.module.reset_core.asBool else reset.asBool
      val xscoreReset =
        withClockAndReset(clock, (coreBaseReset || ctl.coreReset).asAsyncReset) { ResetGen(io.dft_reset) }
      core.module.reset := xscoreReset
      l2top.module.io.beu_ctl.get.reset := xscoreReset
      l2top.module.io.beu_ctl.get.mask := ctl.busy
      l1.keep.foreach { k =>
        k.freeze := ctl.isolate
        k.reset := withClockAndReset(clock, coreBaseReset.asAsyncReset) { ResetGen(io.dft_reset) }
      }

      // Every output of XSCore reads 0 on the tile side while busy (the connections above are upstream's, these
      // win). busy is a register, set long before the core reset and cleared with isolate.
      def mask(x: Data): Unit = when (ctl.busy) { x := 0.U.asTypeOf(x) }
      l2_pf_cut.foreach { case (fromCore, toL2) =>
        toL2.out.head._1 := fromCore.in.head._1
        mask(toL2.out.head._1)
      }
      mask(l2top.module.io.cpu_halt.fromCore)
      mask(l2top.module.io.cpu_critical_error.fromCore)
      mask(l2top.module.io.msiAck.fromCore)
      l2top.module.io.teemsiAck.foreach(a => mask(a.fromCore))
      mask(l2top.module.io.traceCoreInterface.fromCore.toEncoder)
      mask(l2top.module.io.beu_errors.icache)
      mask(l2top.module.io.beu_errors.dcache)
      mask(l2top.module.io.beu_errors.uncache)
      l2top.module.io.l2_flush_en.foreach(mask(_))
      io.l2_flush_en.foreach(mask(_))
      mask(l2top.module.io.pfCtrlFromCore)          // also turns the L2 prefetchers off
      mask(l2top.module.io.debugTopDown.robHeadPaddr)
      mask(l2top.module.io.debugTopDown.robTrueCommit)
      mask(io.debugTopDown.robHeadPaddr)
      // the L2 prefetcher translates through the core. It ignores ready for its requests and repeats one that got
      // no response; ready is masked because it also reaches the ready of its training input
      mask(l2top.module.io.l2_tlb_req.req.ready)
      mask(l2top.module.io.l2_tlb_req.resp.valid)
      // the exception: "in reset" is 1
      when (ctl.busy) {
        l2top.module.io.hartIsInReset.resetInFrontend := true.B
        io.hartIsInReset := true.B
      }
    } else if (debugOpts.ResetGen && enableL2) {
      core.module.reset := l2top.module.reset_core
    }
  }

  lazy val module = new XSTileImp(this)
}

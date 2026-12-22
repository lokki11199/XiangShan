/***************************************************************************************
* Elaboration harness for the core-only reset (verification only, not part of the patch).
* Copy the .scala files of elab/ into src/main/scala/xiangshan/ (CoreResetDCacheHarness.scala, CoreResetIdentElab.scala and
* this file; the three compile together) and run, one target per JVM when the target holds SRAMs:
*   mill -i xiangshan.runMain xiangshan.CoreResetElab <outdir> [ctrl,gates,...]
* Targets (each into its own directory <outdir>/<target>), TESTPLAN section 8.1:
*   ctrl       : CoreResetCtrl (one controller for both configurations)
*   gates      : a TL-C client -> TLQuiesceGate("l1d", early = false, answerProbes = true) -> manager (g_c_full),
*                the same with answerProbes = false (g_c_keep),
*                a TL-UL client -> TLQuiesceGate("l1i", early = true) -> manager (g_ul); asynchronous reset
*   dcache_full, dcache_keep : the RTL test bench of the DCache (CoreResetDCacheHarness.scala); only one per JVM
*   ident_dcache             : the bench of the identity check (CoreResetIdentElab.scala)
* The RTL of ctrl / gates is cut by scripts/extract_rtl.py into rtl/ and compared with the models
* (formal/eq_chisel.sv, formal/run_equiv.sh).
* mill packs three binaries of the ready-to-run submodule as resources; when the submodule is not checked out,
* empty files ready-to-run/riscv64-{nemu-interpreter-dual,nemu-interpreter,spike}-so are enough for elaboration.
***************************************************************************************/

package xiangshan

import chisel3._
import circt.stage.ChiselStage
import org.chipsalliance.cde.config.Parameters
import freechips.rocketchip.diplomacy._
import freechips.rocketchip.tilelink._

class CoreResetGatesHarness(implicit p: Parameters) extends LazyModule {
  private def manager(name: String, acquire: Boolean) = TLManagerNode(Seq(TLSlavePortParameters.v1(
    managers = Seq(TLSlaveParameters.v1(
      address = Seq(AddressSet(0x0, 0xffff)),
      regionType = if (acquire) RegionType.CACHED else RegionType.UNCACHED,
      supportsAcquireT = if (acquire) TransferSizes(1, 16) else TransferSizes.none,
      supportsAcquireB = if (acquire) TransferSizes(1, 16) else TransferSizes.none,
      supportsGet = TransferSizes(1, 16),
      supportsPutFull = TransferSizes(1, 16),
      supportsPutPartial = TransferSizes(1, 16)
    )),
    beatBytes = 8,
    endSinkId = if (acquire) 16 else 0
  )))(ValName(name))
  private def client(name: String, probe: Boolean) = TLClientNode(Seq(TLMasterPortParameters.v1(
    clients = Seq(TLMasterParameters.v1(
      name = name,
      sourceId = IdRange(0, 16),
      supportsProbe = if (probe) TransferSizes(1, 16) else TransferSizes.none
    ))
  )))(ValName(name))

  val c0 = client("l1d", probe = true)
  val m0 = manager("l2_c", acquire = true)
  val g_c_full = LazyModule(new TLQuiesceGate("l1d", early = false, answerProbes = true))
  g_c_full.suggestName("g_c_full")
  m0 := g_c_full.node := c0

  val c1 = client("l1d_keep", probe = true)
  val m1 = manager("l2_c_keep", acquire = true)
  val g_c_keep = LazyModule(new TLQuiesceGate("l1d", early = false, answerProbes = false))
  g_c_keep.suggestName("g_c_keep")
  m1 := g_c_keep.node := c1

  val c2 = client("l1i", probe = false)
  val m2 = manager("l2_ul", acquire = false)
  val g_ul = LazyModule(new TLQuiesceGate("l1i", early = true))
  g_ul.suggestName("g_ul")
  m2 := g_ul.node := c2

  val c0io = InModuleBody { c0.makeIOs() }
  val m0io = InModuleBody { m0.makeIOs() }
  val c1io = InModuleBody { c1.makeIOs() }
  val m1io = InModuleBody { m1.makeIOs() }
  val c2io = InModuleBody { c2.makeIOs() }
  val m2io = InModuleBody { m2.makeIOs() }

  lazy val module = new LazyModuleImp(this) with RequireAsyncReset {
    val g_c_full_io = IO(new QuiesceGateIO)
    val g_c_keep_io = IO(new QuiesceGateIO)
    val g_ul_io = IO(new QuiesceGateIO)
    g_c_full.module.io <> g_c_full_io
    g_c_keep.module.io <> g_c_keep_io
    g_ul.module.io <> g_ul_io
  }
}

object CoreResetElab {
  private val firtoolOpts = Array("-O=release", "--disable-annotation-unknown",
    "--lowering-options=explicitBitcast,disallowLocalVariables,disallowPortDeclSharing,locationInfoStyle=none")
  private val all = Seq("ctrl", "gates")

  def main(args: Array[String]): Unit = {
    val outDir = args.headOption.getOrElse("build/core_reset_elab")
    val targets = if (args.length > 1) args(1).split(",").toSeq else all
    // a configuration only for the Parameters the TileLink nodes of the gates need
    lazy val (config, _, _) = top.ArgParser.parse(Array("--config", "MinimalConfig", "--num-cores", "1"))
    targets.foreach {
      case "ctrl" =>
        ChiselStage.emitSystemVerilogFile(new CoreResetCtrl(), Array("--target-dir", s"$outDir/ctrl"), firtoolOpts)
      case "gates" =>
        val h = DisableMonitors(p => LazyModule(new CoreResetGatesHarness()(p)))(config)
        ChiselStage.emitSystemVerilogFile(h.module, Array("--target-dir", s"$outDir/gates"), firtoolOpts)
      case "dcache_full" => CoreResetDCacheElab.emit(s"$outDir/dcache_full", keep = false)
      case "dcache_keep" => CoreResetDCacheElab.emit(s"$outDir/dcache_keep", keep = true)
      case "ident_dcache" => CoreResetIdentElab.emit(s"$outDir/ident_dcache")
      case t => println(s"CoreResetElab: unknown target $t")
    }
  }
}

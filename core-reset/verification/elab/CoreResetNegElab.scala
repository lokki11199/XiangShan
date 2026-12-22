/***************************************************************************************
* Negative elaboration of the core-only reset (verification only, not part of the patch), TESTPLAN 8.3.
* Builds the diplomacy graph of a configuration that EnableCoreReset does not support (no .module, no Verilog) and
* reports whether a `require` rejects it. One case per JVM (scripts/run_neg_elab.sh):
*   mill -i xiangshan.runMain xiangshan.CoreResetNegElab <N1|N2|N3|N4> <neg|ctl> [config of N3 / N4]
* ctl is the positive control: the same construction with EnableCoreReset = false (and CoreResetKeepL1 = false).
* Prints one line `NEG <case>: ACCEPTED`, `NEG <case>: REJECTED <message of the require>` or `NEG <case>: ERROR <...>`.
***************************************************************************************/

package xiangshan

import org.chipsalliance.cde.config.Parameters
import freechips.rocketchip.diplomacy._
import freechips.rocketchip.tilelink._
import system.SoCParamsKey
import utility.{ChiselDB, Constantin, PerfCounterOptionsKey}

object CoreResetNegElab {
  def main(args: Array[String]): Unit = {
    val name = args(0)
    val ctl = args(1) == "ctl"
    Constantin.init(false)
    ChiselDB.init(false)
    try {
      build(name, !ctl, args.lift(2))
      println(s"NEG $name: ACCEPTED")
    } catch {
      case e: Throwable =>
        Iterator.iterate(e)(_.getCause).takeWhile(_ != null).collectFirst { case r: IllegalArgumentException => r } match {
          case Some(r) =>
            r.printStackTrace()   // a require without a message is found by its place
            println(s"NEG $name: REJECTED ${r.getMessage}")
          case None =>
            println(s"NEG $name: ERROR $e")
            e.printStackTrace()
        }
    }
  }

  // LazyModule is built without a `val` of its own here, so there is no name for the macro to take
  implicit private val valName: ValName = ValName("dut")

  private def config(name: String, enable: Boolean, keep: Boolean): Parameters = {
    val (config0, _, _) = top.ArgParser.parse(Array("--config", name, "--fpga-platform", "--dfx", "false"))
    config0.alter((site, here, up) => {
      case SoCParamsKey => up(SoCParamsKey).copy(EnableCoreReset = enable, CoreResetKeepL1 = keep)
    })
  }

  /** XSTile alone, as XSTop and XSTileWrap build it. */
  private def tile(config: Parameters, noDCache: Boolean = false, noL2: Boolean = false): Unit = {
    val params0 = config(XSTileKey).head
    val params1 = if (noDCache) params0.copy(dcacheParametersOpt = None) else params0
    val params = if (noL2) params1.copy(L2CacheParamsOpt = None) else params1
    val p = config.alter((site, here, up) => {
      case XSCoreParamsKey => params
      case PerfCounterOptionsKey => up(PerfCounterOptionsKey).copy(perfDBHartID = params.HartId)
    })
    // XSTile binds resources while it is built: it needs the BindingScope that the SoC top provides
    DisableMonitors(q => LazyModule(new TileScope()(q)))(p)
  }

  private class TileScope(implicit p: Parameters) extends LazyModule with BindingScope {
    val tile = LazyModule(new XSTile())
    lazy val module = new LazyModuleImp(this) {}
  }

  private def build(name: String, negative: Boolean, other: Option[String]): Unit = name match {
    case "N1" => // CoreResetKeepL1 without EnableCoreReset
      DisableMonitors(q => LazyModule(new top.XSNoCTop()(q)))(config("XSNoCTopConfig", false, negative))
    case "N2" => // XSTop
      DisableMonitors(q => LazyModule(new top.XSTop()(q)))(config("KunminghuV2Config", negative, false))
    case "N3" => // L1 prefetch to a TileLink L3
      tile(config(other.getOrElse("DefaultConfig"), negative, false), noDCache = false)
    case "N4" => // FakeDCache
      tile(config(other.getOrElse("XSNoCTopConfig"), negative, false), noDCache = true)
    case "N5" => // no L2
      tile(config(other.getOrElse("XSNoCTopConfig"), negative, false), noL2 = true)
    case _ => sys.error(s"unknown case $name")
  }
}

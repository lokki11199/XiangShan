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

/***************************************************************************************
* Reset of XSCore (core + L1) alone, while L2 and the CHI port of the tile keep running.
* For the Debug Module resets (ndmreset, hartreset) and a reset controller of the cluster.
*
* A reset in the middle of a TileLink transaction would break L2, so the boundary is drained first, nothing
* crosses it while the core is in reset, and every signal that leaves the core reset domain is masked before
* the reset is asserted. The lines of L1D are not walked or written back.
*   FULL (default)          : L1D is reset with the core and is empty afterwards. Dirty lines are lost and L2's
*                             directory is stale; the gate of L1D answers Probes with NtoN meanwhile.
*   KEEP (CoreResetKeepL1)  : L1D keeps its lines: meta, error flags and tags are on the tile reset, no array is
*                             accessed while the core is isolated (freeze); Probes wait in L2 meanwhile.
*
* Sequence (CoreResetCtrl), started by a level request, held until busy; once seen it is never cancelled:
*   sQuiesce  the non-coherent agents are closed, the DCache takes no new miss; wait for the outstanding ones
*   sDrain    channels A and B of L1D are closed; wait until every gate and the DCache are empty
*   sIso      one cycle: everything is isolated, the core is not yet in reset
*   sReset    XSCore is in reset, at least rstCycles and as long as the request is high
*   sRelease  XSCore leaves reset; ends when the frontend, the last of the chain, is out of reset
*
* Reset domain crossing: the core reset is asserted asynchronously. Every path from the core reset domain into
* the tile reset domain goes through a clamp driven by a register of the tile reset domain (busy, isolate) that
* is set at least one full cycle before the core reset. Do not add an unmasked output to XSCore.
***************************************************************************************/

package xiangshan

import org.chipsalliance.cde.config.Parameters
import chisel3._
import chisel3.util._
import freechips.rocketchip.diplomacy.{LazyModule, LazyModuleImp}
import freechips.rocketchip.tilelink._
import freechips.rocketchip.tilelink.TLMessages._

/** CoreResetCtrl (tile reset domain) <-> DCache (core reset domain). */
class L1ResetIO(keepL1: Boolean) extends Bundle {
  val block    = Output(Bool())   // accept no store, atomic, CMO or new miss
  val missIdle = Input(Bool())    // no miss or CMO pending or outstanding; under block it can only rise
  val idle     = Input(Bool())    // missIdle, and MainPipe and WritebackQueue are empty
  // CoreResetKeepL1: for the arrays that survive the reset
  val keep = Option.when(keepL1)(new Bundle {
    val freeze = Output(Bool())        // XSCore is isolated: no access to the arrays
    val reset  = Output(AsyncReset())  // the tile reset, without the core-only reset
  })
}

class QuiesceGateIO extends Bundle {
  val block   = Input(Bool())   // close A (at a message boundary) and B
  val isolate = Input(Bool())   // nothing crosses, no signal of the core side is looked at
  val quiet   = Output(Bool())  // no transaction outstanding, no message in transfer
}

/** Adapter on one edge between XSCore and L2Top: pass-through that can close the edge and tells when it is empty.
  * The TileLink-to-TileLink adapter of TileLink 3.2.3 that lets one side of the link be reset.
  * early: closed from the first cycle of the sequence (non-coherent agents), otherwise from sDrain.
  * answerProbes: while isolated, answer Probes with ProbeAck NtoN (L1D is reset with the core and holds
  *               nothing) instead of leaving them in L2. */
class TLQuiesceGate(val gateName: String, val early: Boolean, val answerProbes: Boolean = false)
  (implicit p: Parameters) extends LazyModule {
  val node = TLAdapterNode()
  lazy val module = new TLQuiesceGateImp(this)
}

class TLQuiesceGateImp(outer: TLQuiesceGate) extends LazyModuleImp(outer) {
  val io = IO(new QuiesceGateIO)
  private val gname = outer.gateName

  val quiets = (outer.node.in zip outer.node.out).map { case ((in, edgeIn), (out, edgeOut)) =>
    val hasBCE = edgeOut.manager.anySupportAcquireB && edgeOut.client.anySupportProbe
    // the coherent L1D must still answer Probes in sQuiesce
    require(!(outer.early && hasBCE), s"TLQuiesceGate($gname): an early gate must be on a TL-UL edge")

    val (aFirst, _, _)     = edgeIn.firstlast(in.a)
    val (dFirst, dLast, _) = edgeIn.firstlast(in.d)

    out.a <> in.a
    in.d <> out.d
    // block: only between messages, a multi-beat Put is never cut
    when ((io.block && aFirst) || io.isolate) {
      out.a.valid := false.B
      in.a.ready := false.B
    }
    when (io.isolate) {
      in.d.valid := false.B
      out.d.ready := false.B
    }

    if (hasBCE) {
      in.b <> out.b
      out.c <> in.c
      out.e <> in.e
      when (io.isolate) {
        in.c.ready := false.B
        out.c.valid := false.B
        in.e.ready := false.B
        out.e.valid := false.B
      }
      // a Probe offered but not taken may be withdrawn from the core (TileLink 4.1), L2 keeps offering it
      when (io.block || io.isolate) {
        in.b.valid := false.B
        out.b.ready := false.B
      }
      // must stay after the clamps above: the answer of the gate itself passes the isolation
      if (outer.answerProbes) {
        val ackPending = RegInit(false.B)     // may outlive the sequence if L2 is slow on C
        val probe      = Reg(new TLBundleB(edgeOut.bundle))
        when (io.isolate || ackPending) {
          in.b.valid := false.B
          out.b.ready := io.isolate && !ackPending
        }
        when (io.isolate && !ackPending && out.b.valid) {
          ackPending := true.B
          probe := out.b.bits
        }
        when (ackPending) {
          in.c.ready := false.B
          out.c.valid := true.B
          out.c.bits := edgeOut.ProbeAck(probe, TLPermissions.NtoN)
          when (out.c.ready) { ackPending := false.B }
        }
      }
    } else {
      in.b.valid := false.B
      in.c.ready := true.B
      in.e.ready := true.B
      out.b.ready := true.B
      out.c.valid := false.B
      out.e.valid := false.B
    }

    def counter(inc: Bool, dec: Bool, what: String): UInt = {
      val c = RegInit(0.U(8.W))
      c := c + inc.asUInt - dec.asUInt
      assert(!(dec && !inc && c === 0.U), s"TLQuiesceGate($gname): $what underflow")
      assert(!(inc && !dec && c.andR), s"TLQuiesceGate($gname): $what overflow")
      c
    }

    val dIsReleaseAck = in.d.bits.opcode === ReleaseAck
    val dIsGrant      = in.d.bits.opcode === Grant || in.d.bits.opcode === GrantData
    // every request on A gets exactly one response message on D
    val reqs = counter(in.a.fire && aFirst, in.d.fire && dLast && !dIsReleaseAck, "A->D")

    val quietBCE = if (hasBCE) {
      val (cFirst, cLast, _) = edgeIn.firstlast(in.c)
      val cIsProbeAck = in.c.bits.opcode === ProbeAck || in.c.bits.opcode === ProbeAckData
      val cIsRelease  = in.c.bits.opcode === Release || in.c.bits.opcode === ReleaseData
      // counted on the core side of the gate: covers the DCache, its ProbeQueue and l1d_to_l2_buffer
      val grants   = counter(in.d.fire && dFirst && dIsGrant, in.e.fire, "Grant->GrantAck")
      val probes   = counter(in.b.fire && in.b.bits.opcode === Probe, in.c.fire && cLast && cIsProbeAck,
        "Probe->ProbeAck")
      val releases = counter(in.c.fire && cLast && cIsRelease, in.d.fire && dIsReleaseAck, "Release->ReleaseAck")
      grants === 0.U && probes === 0.U && releases === 0.U && cFirst
    } else {
      true.B
    }

    reqs === 0.U && aFirst && dFirst && quietBCE
  }
  io.quiet := quiets.reduce(_ && _)
}

/** Sequencer of the core-only reset (tile clock, tile reset). rstCycles: TileLink 3.2.2 asks for at least 100
  * cycles of reset with the valid signals low, here for the links inside XSCore. */
class CoreResetCtrl(rstCycles: Int = 100) extends Module {
  require(rstCycles >= 100 && rstCycles < 255, "TileLink 3.2.2: at least 100 cycles of reset")
  val io = IO(new Bundle {
    val req         = Input(Bool())   // level, synchronised
    val missIdle    = Input(Bool())   // core reset domain, see L1ResetIO
    val idle        = Input(Bool())   // core reset domain, see L1ResetIO
    val coreInReset = Input(Bool())   // core reset domain: reset of the frontend, the last to leave reset
    val earlyQuiet  = Input(Bool())   // the gates of the non-coherent agents are quiet
    val gatesQuiet  = Input(Bool())   // all gates are quiet
    val busy        = Output(Bool())  // the sequence is running; masks the outputs of XSCore
    val drain       = Output(Bool())  // sDrain: channels A and B of L1D are closed
    val isolate     = Output(Bool())  // from one cycle before the core reset until the core runs again
    val coreReset   = Output(Bool())  // reset of XSCore, a register
  })

  val sIdle :: sQuiesce :: sDrain :: sIso :: sReset :: sRelease :: Nil = Enum(6)
  val state = RegInit(sIdle)
  val cnt   = RegInit(0.U(8.W))
  // qualifiers of the reset domain crossing: registers, a decode of state may glitch
  val busy      = RegInit(false.B)
  val isolate   = RegInit(false.B)
  val coreReset = RegInit(false.B)

  // the core reset is asserted asynchronously: its signals are looked at only while they are synchronous
  val missIdle = io.missIdle && !isolate
  val idle     = io.idle && !isolate
  val coreUp   = !io.coreInReset && !coreReset

  switch (state) {
    is (sIdle) {
      when (io.req) { state := sQuiesce; busy := true.B }
    }
    is (sQuiesce) {
      // B stays open until no request of the core is outstanding on A: L2 may need a Probe of L1D to answer it.
      // Neither condition waits for Probes to end; a refill can only be delayed by them (MainPipe arbitration).
      when (missIdle && io.earlyQuiet) { state := sDrain }
    }
    is (sDrain) {
      // quiet and idle of this very cycle: they include a Probe taken in the last cycle of sQuiesce
      when (io.gatesQuiet && idle) { state := sIso; isolate := true.B }
    }
    is (sIso) {
      state := sReset; coreReset := true.B; cnt := 0.U
    }
    is (sReset) {
      when (cnt < rstCycles.U) { cnt := cnt + 1.U }
        .elsewhen (!io.req) { state := sRelease; coreReset := false.B }
    }
    is (sRelease) {
      // still isolated and drained: a new request can go straight back to reset
      when (io.req) { state := sReset; coreReset := true.B; cnt := 0.U }
        .elsewhen (coreUp) { state := sIdle; isolate := false.B; busy := false.B }
    }
  }

  io.busy := busy
  io.drain := state === sDrain
  io.isolate := isolate
  io.coreReset := coreReset

  assert(busy === (state =/= sIdle), "CoreResetCtrl: busy out of step with the state")
  assert(isolate === (state === sIso || state === sReset || state === sRelease),
    "CoreResetCtrl: isolate out of step with the state")
  assert(coreReset === (state === sReset), "CoreResetCtrl: coreReset out of step with the state")
  assert(!coreReset || RegNext(isolate, false.B), "CoreResetCtrl: XSCore reset without an isolation lead")
  assert(!isolate || io.gatesQuiet, "CoreResetCtrl: TileLink traffic while XSCore is isolated")
  // the DCache is blocked with busy, so its misses can only drain
  val missWasIdle = RegNext(busy && missIdle, false.B)
  assert(!missWasIdle || isolate || missIdle, "CoreResetCtrl: a miss started while the DCache was blocked")
}

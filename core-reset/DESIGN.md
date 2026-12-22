# Сброс XSCore без сброса L2 — дизайн v6

Ветка `core-reset-v6`, база `kunminghu-v2` = f2145ad (CoupledL2 88c39b9). Документ — спецификация для
исполнителя и ревьюера. Номера строк XiangShan — по f2145ad, CoupledL2 — по 88c39b9,
TileLink — по спецификации 1.9.3 (`[@раздел]`). Редакция 4, 22.12.2026; решения — раздел 12.

Режимы: **FULL** — `CoreResetKeepL1 = false` (по умолчанию), **KEEP** — `CoreResetKeepL1 = true`.

---

## 1. Требования и параметры

### 1.1. Требования

1. Сбрасывается только XSCore (ядро + L1) по `ndmreset` / `hartreset` Debug Module или по запросу кластера.
   L2 (CoupledL2, tl2chi) и CHI-порт тайла работают, кредиты и LINKACTIVE не меняются.
2. FULL: L1D после сброса пуста (meta, error, tag — на сбросе ядра, как в upstream). Пока ядро изолировано, гейт
   L1D сам отвечает на каждый Probe `ProbeAck NtoN`. Обхода строк (sweep / flush) нет.
3. KEEP: всё состояние, нужное для целостности строк L1D, — в домене сброса тайла; Probe к L1D во время
   сброса держится; массивы защищены от обращений (freeze).
4. Изоляция домена сброса ядра включается не меньше чем за один полный такт до установки сброса ядра.
5. Сброс-уровень: пока держат запрос, но не меньше `rstCycles` = 100 тактов.
6. A некогерентных агентов закрыт с первого такта последовательности; B закрыт с первого такта sDrain.
7. В точке сброса нет незавершённых транзакций (Acquire / Grant / GrantAck, Release / ReleaseAck, Probe / ProbeAck,
   Get / Put). Это определяется точными флагами и счётчиками, фиксированных ожиданий нет.
8. Ни один запрос сброса не теряется, `busy` между сбросами подряд не падает.
9. Устройство ошибок шины (BEU) с ядром не сбрасывается: причина ошибки, записанная до сброса, доступна после него.
10. `EnableCoreReset = false` — RTL upstream без изменений. Подмодули не меняются.

### 1.2. Параметры

| Параметр | Где | По умолчанию | Что строит |
|---|---|---|---|
| `EnableCoreReset` | `SoCParameters`, `HasSoCParameter`; ключ YAML `EnableCoreReset` | `false` | `true` — гейты, `CoreResetCtrl`, маски, порты запроса |
| `CoreResetKeepL1` | там же; ключ YAML `CoreResetKeepL1` | `false` | `false` — FULL, `true` — KEEP. Без `EnableCoreReset` — ошибка elaboration |
| `rstCycles` | аргумент `CoreResetCtrl` | 100 | минимальная длина сброса, `require(100 ≤ rstCycles < 255)` [@3.2.2]; в YAML не выносится |

Контроллер одинаков для FULL и KEEP. Режим задают два параметра elaboration: `answerProbes` гейта L1D
(= `!CoreResetKeepL1`) и поле `keep` бандла `L1ResetIO` (есть только в KEEP).

`EnableCoreReset` поддержан для XSNoCTop / XSTileWrap с CHI, L2 и настоящей DCache. XSTop, предвыборка L1 → L3
(TL-L3) и FakeDCache — ошибка elaboration (`require`, 5.10, 5.13). С `EnableColdReset` upstream сочетается: холодный
сброс входит в `cpuReset` и сбрасывает весь тайл, а сброс BEU патч не трогает.

---

## 2. Контроллер `CoreResetCtrl`

Модуль в домене такта и сброса тайла.

### 2.1. Код

```scala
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
```

`busy` служит и `hartInReset`, и `core_reset_busy`, и блокировкой DCache, и маской выходов; `coreReset` —
это и `core_in_reset`; `isolate` — и freeze (KEEP).

Почему assert о `missIdle` точен и допусков не требует. `block` = `busy` действует уже в первом такте `busy`.
Запрос, принятый MissQueue тактом раньше, в этом первом такте виден как `miss_req_pipe_reg.reg_valid()`
(`MissQueue.scala:1110–1113`), принятый CMO — как `cmo_unit.io.req.ready` = 0. Значит, `missIdle` = 1 при
`busy` = 1 — состояние, из которого выйти некуда. `RegNext` захватывает `missIdle` только при `busy`, поэтому такт
до начала последовательности не проверяется; после `isolate` вход не читается.

### 2.2. Состояния и выходы

| | sIdle | sQuiesce | sDrain | sIso | sReset | sRelease |
|---|---|---|---|---|---|---|
| `busy` = `hartInReset` = `l1.block` = маска выходов = закрытие A некогерентных | 0 | 1 | 1 | 1 | 1 | 1 |
| `drain`: закрытие A и B L1D, A `icachectrl` | 0 | 0 | 1 | 0 | 0 | 0 |
| `isolate`: все каналы всех гейтов закрыты; KEEP: `freeze` | 0 | 0 | 0 | 1 | 1 | 1 |
| `coreReset` = `core_in_reset` | 0 | 0 | 0 | 0 | 1 | 0 |
| Probe, FULL | к L1D | к L1D | держится | гейт: NtoN | гейт: NtoN | гейт: NtoN |
| Probe, KEEP | к L1D | к L1D | держится | держится | держится | держится |

- **sQuiesce** (опустошение). A некогерентных закрыт, DCache не берёт store / atomic / CMO / новые промахи и
  доводит начатые. B открыт. **Инвариант: B закрывается, только когда у ядра нет ни одного незавершённого
  запроса A** — ни у DCache (`missIdle`), ни у некогерентных агентов (`earlyQuiet`). Get к строке, которую L1D
  держит в TRUNK / TIP, вытеснение в L2 и Acquire с другим алиасом ждут в CoupledL2 Probe к L1D
  (`tl2chi/MainPipe.scala:203, 242–247`); закрыть B раньше — взаимная блокировка.
- **sDrain**. Новой работы у DCache нет, кроме уже принятых Probe. Ждём конца Release и ProbeAck. L2 завершает
  Release и при удержанном Probe: канал C от занятых MSHR не зависит (`tl2chi/MSHRCtl.scala:163`), у C приоритет
  (`RequestArb.scala:141, 155–157`), D открыт. Probe к строке под резервированием LR ждёт счётчик LR/SC
  (`MainPipe.scala:611–639`) — время ограничено.
- **sIso** — ровно один такт: изоляция включена, сброса ещё нет, ядро живо, но снаружи его не видно.
  В FULL гейт отвечает NtoN уже здесь: L1D отрезана и через такт безусловно сбрасывается.
- **sReset** — `rstCycles + 1` тактов или дольше, до снятия запроса.
- **sRelease** — `coreReset` = 0, цепочка ResetGen ядра синхронно выходит из сброса. `coreUp` смотрит только на
  frontend: он выходит последним (DCache — ступень `rightResetTree` в MemBlock, `MemBlock.scala:2128–2138`; затем
  backend, `Backend.scala:895–919`; затем frontend, `Frontend.scala:457`). В первом такте sRelease `coreInReset`
  ещё 1: `ResetGen` в XSTile держит сброс не меньше трёх тактов.

### 2.3. Времянка

```
такт            T-1     T       T+1     T+2 ...  X       X+1 ...  U        U+1
state           sDrain  sDrain  sIso    sReset   sReset  sRelease sRelease sIdle
gatesQuiet&idle   0       1      -       -        -        -        -       -
isolate           0       0      1       1        1        1        1       0
coreReset         0       0      0       1        1        0        0       0
сброс ядра        0       0      0      асинхр.↑  1      синхр.↓ по цепочке ResetGen
coreInReset       0       0      0       1        1        1        0       0
req               -       -      -       -        0        0        0       -
```

- Фронт T→T+1 ставит `isolate`. Весь такт T+1 зажимы стоят, а ядро ещё меняется только синхронно. Фронт
  T+1→T+2 ставит `coreReset`; выходы ядра меняются в произвольный момент такта T+2 за стоящими зажимами.
- Маски боковых сигналов стоят раньше: `busy` поднят не меньше чем за два такта до `isolate`.
- Запись L1D, начатая в s3 в такте T-1, доходит до массива на фронте T→T+1 (одна регистровая ступень:
  `AsynchronousMetaArray.scala:117–122`, `BankedDataArray.scala:940–945`). Freeze в такте T ещё 0, до сброса
  остаётся такт T+1.
- Снятие: в такте U `coreInReset` = 0, `isolate` и `busy` падают на фронте U→U+1 — через полный такт после
  выхода последнего домена ядра.

### 2.4. Запрос

- **Уровень; не отменяется.** Один такт `req` в sIdle запускает всю последовательность.
- **Ни один запрос не теряется.** Запрос в sQuiesce … sReset удовлетворяет идущая последовательность: сброс
  впереди или длится, и снимается только при `req = 0`. Запрос в sRelease, даже в один такт, возвращает в
  sReset с новым счётом `rstCycles`.
- **Сбросы подряд.** Переход sRelease → sReset безопасен: `isolate` = 1 с sIso, через гейты ничего не прошло,
  массивы KEEP под freeze, `ackPending` гейта — на сбросе тайла и границу переживает. B между сбросами не
  открывается, для L2 это одно удержание (8.2). `busy` остаётся 1.
- **`hartInReset` = `busy`** — с первого такта: `haveResetBitRegs` взводится сразу (`Debug.scala:1009–1011`),
  `haltedBitRegs` и `resumeReqRegs` чистятся (`:1317–1326`), halt-on-reset держит debug-прерывание до выхода
  (`:954–960`).
- **`core_in_reset`** = «сброс XSCore установлен» (только sReset). Он падает примерно за 20 тактов до того, как ядро
  заработает; «ядро работает» означает только `busy` = 0.

---

## 3. Гейт `TLQuiesceGate`

Один класс адаптера на все шесть TileLink-рёбер между XSCore и L2Top: `l1d` (TL-C), `l1i`, `ptw`, `i_mmio`,
`d_mmio` и `icachectrl` (TL-UL; на нём ядро — менеджер, вход гейта — сторона тайла).

```scala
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
      val probes   = counter(in.b.fire && in.b.bits.opcode === Probe, in.c.fire && cLast && cIsProbeAck, "Probe->ProbeAck")
      val releases = counter(in.c.fire && cLast && cIsRelease, in.d.fire && dIsReleaseAck, "Release->ReleaseAck")
      grants === 0.U && probes === 0.U && releases === 0.U && cFirst
    } else {
      true.B
    }

    reqs === 0.U && aFirst && dFirst && quietBCE
  }
  io.quiet := quiets.reduce(_ && _)
}
```

- `gname`, а не `name`: `name` занято в `Module`.
- **Порядок `when` существен** (last connect): блок `answerProbes` — последний. При `isolate` `out.b.ready`
  не зависит от ядра: 0 либо функция `isolate` и `ackPending`.
- **ProbeAck гейта** в счётчики `quiet` не входит: счётчики стоят на стороне ядра (`in.*`), это сообщение
  гейта. Пока он не ушёл, B и C ядра закрыты, даже после конца последовательности.
- **Подключение `block`**: `early` — `busy`, остальные — `drain`. Для `icachectrl` `block = busy` был бы
  взаимной блокировкой: начатый MMIO-запрос ядра к регистрам ICache не дошёл бы до ядра, и `d_mmio` не стал бы
  тихим. К sDrain гейты MMIO уже тихие, на ребре `icachectrl` ничего нет.
- Закрытие A у L1D в sDrain избыточно (`missIdle` уже 1, DCache заблокирована) — защита, код общий.

---

## 4. DCache

### 4.1. Интерфейс `L1ResetIO`

```scala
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
```

Один `Option`-порт `l1_reset` идёт XSTile → XSCore → MemBlock → DCache (`Flipped`).

| Флаг | Выражение | Зачем, если есть счётчики гейта |
|---|---|---|
| `missIdle` | `!Cat(entries.map(_.io.req_addr.valid)).orR && !miss_req_pipe_reg.reg_valid() && cmo_unit.io.req.ready` | гейт не видит Acquire, который ещё не отправлен |
| WritebackQueue пуста | `!Cat(entries.map(_.io.block_addr.valid)).orR` | Release, не дошедший до гейта |
| MainPipe пуст | `!(s1_valid \|\| s2_valid \|\| s3_valid)` | refill или store в s3: будущий Release, запись массивов |

Флаг ProbeQueue не нужен: Probe за гейтом держит счётчик `probes` ненулевым, пока его ProbeAck не прошёл гейт
обратно. `MissEntry.io.req_addr.valid` — это `req_valid` (`MissQueue.scala:909`), отдельный порт не нужен. Для
MainPipe нужен свой порт `busy`: `status.s2 / s3.valid` содержат `&& !req.replace`
(`MainPipe.scala:1027, 1030`), а `replace` задан не на всех путях.

Опустошение нужно и в FULL: начатый Acquire обязан получить Grant и GrantAck, ReleaseData не должна
оборваться между beat-ами. Грязные строки оно не спасает (7.2).

### 4.2. Блокировка

Пока `block` = 1, DCache не принимает store, atomic, CMO и новые промахи (load / store / AMO / предвыборка
получают отказ и повторяют); попадания load и Probe обслуживаются. Запрос WFI маскируется: он держит
неотправленные Acquire (`MissQueue.scala:352, 831, 1230`), и `missIdle` не наступил бы. AMO, чей промах не
принят, повторяется (`MainPipe.scala:497, 897`). Блокировка действует и в sReset (безразлична), и в
sRelease: инструкций ещё нет, frontend выходит последним; снимается одним фронтом с `isolate`.

### 4.3. KEEP: что в домене сброса тайла

На сбросе тайла — **meta, error, tag**: `<array>.reset := keep.reset` в `DCacheImp`. `bankedDataArray` — на
сбросе ядра. `keep.reset` строит XSTile отдельным `ResetGen` от базового сброса тайла (без `coreReset`).

| Состояние DCache | Реализация | KEEP | Почему |
|---|---|---|---|
| `metaArray` (`L1CohMetaArray`) | триггеры `RegInit`, 2 бита на путь (`AsynchronousMetaArray.scala:67–71`) | **сброс тайла**; freeze записи и `read.valid` | состояние когерентности — это и есть «L1D держит строку» |
| `errorArray` (`L1ErrorMetaArray`) | триггеры `RegInit` (`AsynchronousMetaArray.scala:204–208`) | **сброс тайла**; freeze записи и `read.valid` | флаги denied / corrupt принадлежат сохранённым строкам |
| `tagArray` (`DuplicatedTagArray`) | SRAM `shouldReset = false`; `TagSRAMBank.rst_cnt` — `RegInit`, после сброса пишет нули во все наборы (`TagArray.scala:66–75`) | **сброс тайла**; freeze записи и чтения | иначе сброс ядра стирает теги при сохранённой meta |
| `bankedDataArray` (`BankedDataArray`; с WPU — `SramedDataArray`) | SRAM `shouldReset = false`; ступень записи `wen_reg` (`BankedDataArray.scala:940–945`) | сброс ядра (как upstream); freeze записи и чтения | SRAM сброса не имеет и данные хранит сама. Перенос модуля на сброс тайла не нужен и создал бы пересечения `rst_core` → `rst_tile` без квалификатора (регистры адресов чтения и конфликтов банков, MBIST). Защиту содержимого даёт зажим разрешений на границе модуля |
| `prefetchArray`, `accessArray` | триггеры | сброс ядра | подсказки предвыборки; после сброса «не предвыбрано / не использовано», на корректность не влияют |
| `replacer` (`DCacheWrapper.scala:1675`) | регистры политики | сброс ядра | выбор жертвы; вытеснение действительной строки идёт через Release независимо от истории |
| WPU (`dwpuParam.enWPU`, по умолчанию `false`, `Parameters.scala:261`) | предсказатель пути | сброс ядра | предсказание проверяется тегом |
| резервирование LR/SC (MainPipe) | регистры | сброс ядра | после сброса резервирования нет — так и должно быть |
| MissQueue, WritebackQueue, ProbeQueue, MainPipe, `l1d_to_l2_buffer` | регистры | сброс ядра | пусты в точке сброса (флаги пустоты, `quiet` гейта) |
| `bloomFilter`, `counterFilter`, мониторы предвыборки, `CtrlUnit` | регистры | сброс ядра | статистика и регистры инъекции ошибок |
| sbuffer | регистры | сброс ядра | закоммиченные, но не записанные в DCache store теряются, как при любом сбросе; L2 их не видела |

Freeze (`keep.freeze` = `isolate`) зажимает разрешения на границе модулей массивов; код — 5.8.

Что даёт каждый зажим:

- **Запись** meta / error / tag — вход ступени записи (`s0_way_wen`, `AsynchronousMetaArray.scala:109–122`;
  `wen` SRAM тегов, `TagArray.scala:81`) не зависит от логики ядра.
- **Запись данных.** Зажат вход ступени (`io.write.valid`, `io.write_dup(i).valid`); сами триггеры ступени
  (`write_valid_dup_reg`, `RegNext(io.write.valid, false.B)`, `BankedDataArray.scala:697–701, 942`) остаются в
  домене ядра. Они равны 0 с такта решения (MainPipe пуст) и получают 0 весь sIso; асинхронный сброс ставит
  их в 0 — значение не меняется, WE SRAM статичен. Это пересечение без квалификатора после триггера,
  оформляется исключением R6 (а).
- **Чтение SRAM тегов и данных.** SRAM однопортовые (`singlePort = true`), CE = `ren || wen`. Чтение формируют
  LoadPipe — они работают до самого сброса. При асинхронной установке сброса `ren` и адрес меняются в
  произвольный момент такта; для SRAM, содержимое которой обязано пережить сброс, это нарушение setup / hold
  на CE и адресе (типовые модели компилируемой SRAM при этом портят содержимое; допущение о библиотеке
  памяти, в RTL-симуляции эффекта нет). Зажим `read.valid` / `readline.valid` на границе модуля держит
  CE = 0 за такт до сброса.
- **`read.valid` meta / error.** Регистры ответа — без сброса, внутри модулей `rst_tile`
  (`RegEnable(…, read.valid)`, `AsynchronousMetaArray.scala:97–101`); при зажатом `read.valid` они не
  захватывают индекс из логики ядра, и в модули на сбросе тайла не остаётся путей без квалификатора.

`SramedDataArray` (ветка `dwpuParam.enWPU`) проверен: разрешения чтения банков строятся из тех же
`io.read(i).valid` и `io.readline.valid` (`BankedDataArray.scala:516–533`), ступень записи — из тех же
`io.write.valid` / `io.write_dup(i).valid` (`:391–397, 602–608`); зажимы на границе действуют так же, отдельной
логики не нужно.

Длина sIso (один такт) в KEEP существенна: чтение SRAM зажато, а LoadPipe ещё работают; s1 сравнивает теги по
выходу SRAM, который модель не обязана держать. Через такт этот s1 уже в сбросе, и его assert
(`LoadPipe.scala:282`) не срабатывает. Наружу результаты таких load не выходят: A закрыт, выходы замаскированы.

### 4.4. FULL: первые такты после сброса

`TagSRAMBank` после сброса до 256 тактов пишет нули во все наборы (`TagArray.scala:66–92`), `tag_read.ready` = 0,
и MainPipe не берёт запросы (`MainPipe.scala:272`). Первый Probe или refill просто ждёт. Это поведение upstream
после любого сброса.

---

## 5. Изменения по файлам (относительно f2145ad)

В патче 13 файлов: 5.1–5.10, 5.12–5.14. Не входят:

- `xiangshan/L2Top.scala` — `git diff f2145ad` пуст (5.11);
- `xiangshan/cache/dcache/mainpipe/Probe.scala` — `git diff f2145ad` пуст;
- `xiangshan/cache/dcache/FakeDCache.scala` — `git diff f2145ad` пуст (новый порт `DCacheIO` закрывает
  имеющееся там `io := DontCare`);
- `xiangshan/cache/dcache/mainpipe/QuiesceUnit.scala` — удалить.

Пути ниже — от `src/main/scala/`. «После стр. N» — номер строки в f2145ad и её текст. Строки upstream не
меняются, если не сказано иное.

### 5.0. Правила идентичности при `EnableCoreReset = false`

Chisel обязан порождать то же RTL, что f2145ad (проверки I1 / I2, раздел 9):

- новые порты и модули — только `Option.when(...)` / `if (EnableCoreReset)`, обращения через `.foreach`;
- изменённые соединения — исходная строка остаётся, поверх неё условное переопределение (last connect);
- в diplomacy — помощник `gated` (5.10): без `EnableCoreReset` он возвращает свой аргумент, и связывание то же.

### 5.1. `system/SoC.scala`

Стр. 154 `EnableColdReset: Boolean = false` — добавить запятую и после неё:

```scala
  // Reset of XSCore (core + L1) alone, L2 and the CHI port keep running (see xiangshan/CoreReset.scala)
  EnableCoreReset: Boolean = false,
  // false: L1D is reset with the core. Dirty lines are lost, and in rare cases so is a write of another hart
  //        to a line this core was overwriting (core-reset/DESIGN.md 7.2). Probes are answered NtoN meanwhile
  // true : L1D keeps its lines, Probes wait in L2 while the core is in reset
  CoreResetKeepL1: Boolean = false
```

В `HasSoCParameter` после стр. 229 `val EnableColdReset = soc.EnableColdReset`:

```scala
  val EnableCoreReset = soc.EnableCoreReset
  val CoreResetKeepL1 = soc.CoreResetKeepL1
```

После стр. 234 (`require(... "KeyIDBits > 0 must set with HasBitmapCheck")`):

```scala
  require(EnableCoreReset || !CoreResetKeepL1, "CoreResetKeepL1 has no effect without EnableCoreReset")
```

Не в конструкторе `SoCParameters`: YAML применяет параметры по одному, проверялось бы промежуточное состояние.

### 5.2. `top/YamlParser.scala`

После стр. 63 `EnableColdReset: Option[Boolean],`:

```scala
  EnableCoreReset: Option[Boolean],
  CoreResetKeepL1: Option[Boolean],
```

После стр. 228 (конец блока `yamlConfig.EnableColdReset.foreach`):

```scala
    yamlConfig.EnableCoreReset.foreach { enable =>
      newConfig = newConfig.alter((site, here, up) => {
        case SoCParamsKey => up(SoCParamsKey).copy(EnableCoreReset = enable)
      })
    }
    yamlConfig.CoreResetKeepL1.foreach { keep =>
      newConfig = newConfig.alter((site, here, up) => {
        case SoCParamsKey => up(SoCParamsKey).copy(CoreResetKeepL1 = keep)
      })
    }
```

### 5.3. `xiangshan/CoreReset.scala` (новый)

По порядку: лицензия Mulan PSL v2 (как в соседних файлах); заголовочный комментарий; `package xiangshan`; импорты;
`L1ResetIO` (4.1); `QuiesceGateIO`, `TLQuiesceGate`, `TLQuiesceGateImp` (3); `CoreResetCtrl` (2.1).

```scala
import org.chipsalliance.cde.config.Parameters
import chisel3._
import chisel3.util._
import freechips.rocketchip.diplomacy.{LazyModule, LazyModuleImp}
import freechips.rocketchip.tilelink._
import freechips.rocketchip.tilelink.TLMessages._
```

```scala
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
```

### 5.4. `xiangshan/cache/dcache/mainpipe/MainPipe.scala`

После стр. 138 `val atomic_resp = ValidIO(new MainPipeResp)`:

```scala
    // a request is in s1, s2 or s3 (core-only reset)
    val busy = Option.when(coreResetEnabled)(Output(Bool()))
```

Перед стр. 906 `io.meta_write.valid := s3_fire && update_meta`:

```scala
  io.busy.foreach(_ := s1_valid || s2_valid || s3_valid)
```

### 5.5. `xiangshan/cache/dcache/mainpipe/MissQueue.scala`

`MissEntry` не меняется. `MissQueue.io`, после стр. 1053 `val wfi = Flipped(new WfiReqBundle)` (не после
одинаковых строк 305 и 469):

```scala
    // no miss and no CMO pending or outstanding (core-only reset)
    val empty = Option.when(coreResetEnabled)(Output(Bool()))
```

После стр. 1239 `io.wfi.wfiSafe := (Seq(cmo_unit...`:

```scala
  io.empty.foreach(_ := !Cat(entries.map(_.io.req_addr.valid)).orR && !miss_req_pipe_reg.reg_valid() && cmo_unit.io.req.ready)
```

### 5.6. `xiangshan/cache/dcache/mainpipe/WritebackQueue.scala`

`WritebackQueue.io`, после стр. 324 `val block_miss_req = ...`:

```scala
    // no Release and no ProbeAck in progress (core-only reset)
    val empty = Option.when(coreResetEnabled)(Output(Bool()))
```

Перед стр. 388 `TLArbiter.robin(...)`:

```scala
  io.empty.foreach(_ := !Cat(entries.map(_.io.block_addr.valid)).orR)
```

### 5.7. `xiangshan/cache/dcache/DCacheWrapper.scala`: параметр и порт

`HasDCacheParameters`, после стр. 94 `def blockProbeAfterGrantCycles = 8 ...` (`SoCParamsKey` в файле уже
импортирован):

```scala
  // not named EnableCoreReset: this trait is mixed into classes that also have HasSoCParameter
  def coreResetEnabled = p(SoCParamsKey).EnableCoreReset
```

`DCacheIO`, после стр. 854 `val wfi = Flipped(new WfiReqBundle)`:

```scala
  val l1_reset = Option.when(coreResetEnabled)(Flipped(new L1ResetIO(p(SoCParamsKey).CoreResetKeepL1)))
```

### 5.8. `DCacheWrapper.scala`: `DCacheImp`

Один блок после стр. 1711 `replacer.access(touchSets, touchWays)`, перед комментарием `// assertions`. К этому
месту все соединения затрагиваемых портов уже сделаны (последние: массивы — стр. 1333, `missQueue` — 1532–1534,
`store_req` — 1586, `atomic_req` — 1592).

```scala
  //----------------------------------------
  // core-only reset (see xiangshan/CoreReset.scala). Must stay after every connection of the ports below: the
  // last connection wins
  io.l1_reset.foreach { r =>
    r.missIdle := missQueue.io.empty.get
    r.idle := missQueue.io.empty.get && wb.io.empty.get && !mainPipe.io.busy.get

    when (r.block) {
      missQueue.io.wfi.wfiReq := false.B      // a WFI request holds unsent Acquires, the drain would never end
      missQueue.io.req.valid := false.B
      missReqArb.io.out.ready := false.B
      missReadyGen.io.queryMQ.foreach(_.ready := false.B)
      missQueue.io.cmo_req.valid := false.B
      io.cmoOpReq.ready := false.B
      mainPipe.io.store_req.valid := false.B
      io.lsu.store.req.ready := false.B
      mainPipe.io.atomic_req.valid := false.B
      io.lsu.atomics.req.ready := false.B
    }

    r.keep.foreach { k =>
      // the tag array clears itself after its reset; the data SRAMs have no reset and stay as they are
      metaArray.reset := k.reset
      errorArray.reset := k.reset
      tagArray.reset := k.reset
      // the core reset changes enables and addresses asynchronously, the contents must survive that
      when (k.freeze) {
        metaArray.io.write.foreach(_.valid := false.B)
        metaArray.io.read.foreach(_.valid := false.B)
        errorArray.io.write.foreach(_.valid := false.B)
        errorArray.io.read.foreach(_.valid := false.B)
        tagArray.io.write.valid := false.B
        tagArray.io.read.foreach(_.valid := false.B)
        bankedDataArray.io.write.valid := false.B
        bankedDataArray.io.write_dup.foreach(_.valid := false.B)
        bankedDataArray.io.read.foreach(_.valid := false.B)
        bankedDataArray.io.readline.valid := false.B
      }
      // on the tile reset, so that it is checked during the core reset too
      withReset(k.reset) {
        assert(!(k.freeze && (tag_write_arb.io.out.valid || dataWriteArb.io.out.valid ||
          mainPipe.io.meta_write.valid || mainPipe.io.error_flag_write.valid)),
          "DCache: L1D array write while XSCore is isolated")
      }
    }
  }
```

Assert смотрит на сигналы до зажима: попытки записи тоже быть не должно.

### 5.9. `xiangshan/mem/MemBlock.scala`, `xiangshan/XSCore.scala`

`MemBlockInlinedImp.io`, после стр. 371 `val wfi = Flipped(new WfiReqBundle)`, и `XSCoreImp.io`, после стр. 119
`val dft_reset = ...` — одна и та же строка:

```scala
    val l1_reset = Option.when(p(SoCParamsKey).EnableCoreReset)(Flipped(new L1ResetIO(p(SoCParamsKey).CoreResetKeepL1)))
```

`MemBlock.scala`, после стр. 635 `dcache.io.wfi.wfiReq := io.wfi.wfiReq`:

```scala
  dcache.io.l1_reset.foreach(_ <> io.l1_reset.get)
```

`XSCore.scala`, после стр. 210 `memBlock.io.l2_flush_done := io.l2_flush_done`:

```scala
  memBlock.io.l1_reset.foreach(_ <> io.l1_reset.get)
```

Импорты есть (`SoCParamsKey`, `xiangshan._`). Внешний `MemBlockImp.io` — `cloneType` внутреннего. Дерево сброса
MemBlock не меняется.

### 5.10. `xiangshan/XSTile.scala`

**Импорты.** `import freechips.rocketchip.util.AsyncResetSynchronizerShiftReg`; к `coupledL2.{EnableCHI, L2ParamKey}`
добавить `PrefetchRecv`.

**Diplomacy.** После стр. 61 (`memBlock.beu_local_int_sink := ...`):

```scala
  // =========== Core-only reset (EnableCoreReset, see CoreReset.scala) ============
  if (EnableCoreReset) {
    require(enableL2 && coreParams.dcacheParametersOpt.nonEmpty, "EnableCoreReset needs L2 and a real DCache")
    require(memBlock.l3_pf_sender_opt.isEmpty, "EnableCoreReset: L1 prefetch to a TileLink L3 is not supported")
  }
  // a gate on every TileLink edge of XSCore; without EnableCoreReset the edge is upstream's
  val coreGates = scala.collection.mutable.ListBuffer[TLQuiesceGate]()
  private def gated(name: String, early: Boolean, answerProbes: Boolean = false)(source: TLOutwardNode): TLOutwardNode =
    if (!EnableCoreReset) source
    else {
      val gate = LazyModule(new TLQuiesceGate(name, early, answerProbes))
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
```

Соединения (стр. 65–99); меняются только эти строки, порядок прежний:

```scala
  coreParams.dcacheParametersOpt.map { _ =>
    l2top.inner.misc_l2_pmu := l2top.inner.l1d_logger := gated("l1d", early = false, answerProbes = !CoreResetKeepL1)(
      memBlock.dcache_port := memBlock.l1d_to_l2_buffer.node := memBlock.dcache.clientNode)
  }

  l2top.inner.misc_l2_pmu := l2top.inner.l1i_logger := gated("l1i", early = true)(memBlock.frontendBridge.icache_node)
  if (!coreParams.softPTW) {
    l2top.inner.misc_l2_pmu := l2top.inner.ptw_logger := l2top.inner.ptw_to_l2_buffer.node :=
      gated("ptw", early = true)(memBlock.ptw_to_l2_buffer.node)
  }
  ...
        recv := l2_pf_cut.map(_._2).getOrElse(memBlock.l2_pf_sender_opt.get)     // was: recv := memBlock.l2_pf_sender_opt.get
  ...
  l2top.inner.i_mmio_port := l2top.inner.i_mmio_buffer.node :=
    gated("i_mmio", early = true)(memBlock.frontendBridge.instr_uncache_node)
  if (soc.EnableICacheCtrl) {
    // the core is the manager here. Not early: the MMIO access of the core itself must still reach it in sQuiesce
    memBlock.frontendBridge.icachectrl_node := gated("icachectrl", early = false)(l2top.inner.icachectrl_port_opt.get)
  }
  l2top.inner.d_mmio_port := gated("d_mmio", early = true)(memBlock.uncache_port)
```

`core_l3_pf_port` (стр. 47) — как в upstream. Комментарий `// was` в код не переносить.

**Порты** `XSTileImp.io`, после стр. 127 `val l2_flush_done = ...`:

```scala
      // reset of XSCore alone. Requests: asynchronous levels from flip-flops, held until core_reset_busy
      // and for at least 16 tile cycles; once seen a request is never cancelled.
      // debug_reset: ndmreset, hart_reset: hartreset of this hart, core_reset_req: the cluster
      val debug_reset = Option.when(EnableCoreReset) (Input(Bool()))
      val hart_reset = Option.when(EnableCoreReset) (Input(Bool()))
      val core_reset_req = Option.when(EnableCoreReset) (Input(Bool()))
      // tile clock: the sequence is running / the reset of XSCore is asserted (the core runs only when busy is 0)
      val core_reset_busy = Option.when(EnableCoreReset) (Output(Bool()))
      val core_in_reset = Option.when(EnableCoreReset) (Output(Bool()))
```

**Логика.** Стр. 235–237 (`if (debugOpts.ResetGen && enableL2) { core.module.reset := l2top.module.reset_core }`)
заменить на:

```scala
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

      // the reset of XSCore alone: the bus error unit keeps the errors logged before
      val coreBaseReset = if (debugOpts.ResetGen) l2top.module.reset_core.asBool else reset.asBool
      val xscoreReset =
        withClockAndReset(clock, (coreBaseReset || ctl.coreReset).asAsyncReset) { ResetGen(io.dft_reset) }
      core.module.reset := xscoreReset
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
```

- `io.hartIsInReset` перекрывается напрямую: регистр в L2Top (`L2Top.scala:323–325`) дал бы 1 на такт позже.
- Новый выход XSCore обязан получить `mask` или строку в таблице 6.2 с обоснованием.

### 5.11. `xiangshan/L2Top.scala`

Файл в патч не входит. BEU остаётся на своём сбросе upstream: сброс тайла, а с `EnableColdReset` — холодный сброс
(стр. 259–260). Ошибки ядра маскирует XSTile (5.10), прерывания BEU не маскируются (8.1).

TileLink-запрос к BEU в точке сброса невозможен: к нему ведут только `i_mmio` и `d_mmio` (стр. 157–159; `mmio_port`
диапазон BEU отфильтровывает, 173–177), и оба гейта тихие.

### 5.12. `xiangshan/XSTileWrap.scala`

`XSTileWrapImp.io`, после стр. 109 `val l2_flush_done = ...`:

```scala
      // reset of XSCore alone (see XSTile); hartreset of the hart is hartResetReq, which then resets only XSCore
      val debug_reset = Option.when(EnableCoreReset) (Input(Bool()))
      val core_reset_req = Option.when(EnableCoreReset) (Input(Bool()))
      val core_reset_busy = Option.when(EnableCoreReset) (Output(Bool()))
      val core_in_reset = Option.when(EnableCoreReset) (Output(Bool()))
```

Стр. 122 заменить на:

```scala
    // a tile reset by hartResetReq in the middle of CHI traffic would break the link
    val reset_sync = if (EnableCoreReset) withClockAndReset(clock, reset)(ResetGen(io.dft_reset))
      else withClockAndReset(clock, (reset.asBool || io.hartResetReq).asAsyncReset)(ResetGen(io.dft_reset))
```

После стр. 180 `io.l2_flush_done.foreach { ... }`:

```scala
    tile.module.io.debug_reset.foreach(_ := io.debug_reset.get)
    tile.module.io.hart_reset.foreach(_ := io.hartResetReq)
    tile.module.io.core_reset_req.foreach(_ := io.core_reset_req.get)
    io.core_reset_busy.foreach(_ := tile.module.io.core_reset_busy.get)
    io.core_in_reset.foreach(_ := tile.module.io.core_in_reset.get)
```

### 5.13. `top/Top.scala`

В `class XSTop`, после стр. 93 (`require(!useExternalLLC || enableCHI, ...)`):

```scala
  require(!EnableCoreReset, "EnableCoreReset is supported by XSNoCTop only")
```

Других изменений нет: без `EnableCoreReset` новых портов у XSTile нет.

### 5.14. `top/XSNoCTop.scala`

`tileio`, после стр. 249 `val nodeID = ...`:

```scala
    // reset of XSCore alone (see XSTileWrap)
    val debug_reset = Option.when(socParams.EnableCoreReset)(Input(Bool()))
    val core_reset_req = Option.when(socParams.EnableCoreReset)(Input(Bool()))
    val core_reset_busy = Option.when(socParams.EnableCoreReset)(Output(Bool()))
    val core_in_reset = Option.when(socParams.EnableCoreReset)(Output(Bool()))
```

После стр. 264 `core_with_l2.module.io.nodeID.get := tileio.nodeID`:

```scala
  core_with_l2.module.io.debug_reset.foreach(_ := tileio.debug_reset.get)
  core_with_l2.module.io.core_reset_req.foreach(_ := tileio.core_reset_req.get)
  tileio.core_reset_busy.foreach(_ := core_with_l2.module.io.core_reset_busy.get)
  tileio.core_in_reset.foreach(_ := core_with_l2.module.io.core_in_reset.get)
```

`buildLowPower`, ветвь `if (socParams.WFIClockGate)`, стр. 168 `wfiState := ...` заменить на:

```scala
      // the sequence runs on the Core+L2 clock: a request wakes it like a flit, busy keeps it running (the request
      // may drop while isWFI is still 1 in its synchroniser). One synchroniser per source
      val coreResetWake = Option.when(socParams.EnableCoreReset) {
        withClockAndReset(clock, cpuReset_sync) {
          Seq(tileio.debug_reset.get, tileio.hartResetReq, tileio.core_reset_req.get, core.io.core_reset_busy.get)
            .map(AsyncResetSynchronizerShiftReg(_, 3, 0)).reduce(_ || _)
        }
      }
      wfiState := withClockAndReset(clock, cpuReset_sync) {
        coreResetWake.map(w => WfiStateNext(wfiState, isWFI && !w, isNormal, flitpend || w, false.B))
          .getOrElse(WfiStateNext(wfiState, isWFI, isNormal, flitpend, false.B))
      }
```

**Ошибки upstream.** (1) С `WFIClockGate: true` XSNoCTop не собирается и без сброса ядра: `msip_mux` / `mtip_mux` (стр. 144–155)
читают `out` узла внутри XSTileWrap, elaboration падает на стр. 159 («cannot be read»). (2) Собранный `intSrc` (стр. 167) никуда не идёт: в `WfiStateNext`
вместо него передан `false.B` (стр. 168), и после исправления (1) прерывания, в том числе отладочное и NMI, остановленный такт не
разбудят — только флит или запрос сброса ядра. Исправлений в патче нет (решение пользователя 22.12.2026 — по (1)); логика
пробуждения проверяется на временной копии (TESTPLAN 7.3).

---

## 6. Изоляция домена сброса ядра

### 6.1. TileLink

| Ребро | Роль ядра | Гейт | `block` | При `isolate` |
|---|---|---|---|---|
| l1d (TL-C) | клиент | `early = false`, `answerProbes` в FULL | `drain` | к L2: `a / c / e.valid` = 0 (C — кроме ProbeAck самого гейта), `d.ready` = 0, `b.ready` = 0, в FULL — от регистров гейта; к ядру: `b / d.valid` = 0, `a / c / e.ready` = 0 |
| l1i, ptw, i_mmio, d_mmio (TL-UL) | клиент | `early = true` | `busy` | к L2: `a.valid` = 0, `d.ready` = 0; к ядру: `d.valid` = 0, `a.ready` = 0 |
| icachectrl (TL-UL) | менеджер | `early = false` | `drain` | к ядру: `a.valid` = 0, `d.ready` = 0; к тайлу: `a.ready` = 0, `d.valid` = 0 |

`bits` квалифицированы своим `valid`. Регистры управления DCache подключены к `uncache_xbar` внутри MemBlock
(`MemBlock.scala:286–290`) и границу не пересекают.

### 6.2. Боковые сигналы

Правило: **каждый выход `XSCoreImp.io` на стороне тайла читается как 0, пока `busy` = 1.** Исключения — в таблице.

| Выход ядра | Потребитель | Почему 0 годится |
|---|---|---|
| `cpu_halt`, `cpu_critical_error` | порты тайла, L2, `isWFI` в XSNoCTop | значение в сбросе |
| `msiAck`, `teemsiAck` | IMSIC, четырёхфазное рукопожатие (`ChiselAIA/…/IMSIC.scala:184–192, 853–883`) | значение в сбросе; удержанная 1 подвесила бы мост |
| `traceCoreInterface.toEncoder` | трассировщик | `valid` = 0; `itype`, `iretire`, `mstatus` L2Top захватывает без `valid` (`L2Top.scala:303–307`) |
| `beu_errors.{icache,dcache,uncache}` | BEU | ошибок нет; иначе асинхронный сброс ядра мог бы записать ложную |
| `l2_flush_en` | L2, порт тайла, автомат питания | новая очистка L2 не начнётся |
| `l2PfCtrl` | предвыборка L2 | `l2_pf_master_en` = 0 выключает BOP, TP и приёмник подсказок (`Prefetcher.scala:241–244`) |
| мост `PrefetchRecv` | приёмник подсказок L2 | `addr_valid` = 0 |
| `debugTopDown.*` | счётчики TopDown | статистика |
| `l2_tlb_req.req.ready` | `train.ready` VBOP (`BestOffsetPrefetch.scala:739`) | обучение приостановлено; свои запросы VBOP выдаёт без оглядки на `ready` (`:459–463`) |
| `l2_tlb_req.resp.valid` | VBOP | запись без ответа повторит запрос (`:563`) |
| **Исключения** | | |
| `resetInFrontend` → L2Top, `io.hartIsInReset` | Debug Module | 1 |
| `resetInFrontend` → `CoreResetCtrl` | `coreUp` | квалификатор `!coreReset` |
| `l1_reset.missIdle`, `.idle` | `CoreResetCtrl` | квалификатор `!isolate` |
| `l2_pmp_resp`, `l2_tlb_req.resp.bits` | VBOP | не маскируются: читаются только при `resp.valid` или `RegNext(resp.valid)` — регистре тайла (`:515–532`). Ответ PMP к последнему `resp` приходит в первом такте `busy`, ядро ещё живо |
| `power_down_en` | не подключён (`XSCore.scala:97`) | — |

Входы ядра (прерывания, `msiInfo`, `clintTime`, `reset_vector`, `l2_hint`, `perfEvents`, `l2_tlb_req.req`, DFT) не
маскируются: приёмник в сбросе, а при снятии сброса они синхронны. Пересечения через `BoringUtils` / ChiselDB /
DiffTest / `XSPerf` — только симуляция.

### 6.3. Правила RDC (для инструмента)

- **Домены.** `rst_core` — выход `ResetGen` в XSTile, вся цепочка под ним; источник —
  `coreBaseReset || coreReset`, оба слагаемых — выходы триггеров такта тайла. Установка асинхронная, снятие
  синхронное. `rst_tile` — сброс тайла (`reset_sync` в XSTileWrap, цепочка L2Top). Такт один.
- **R1.** Любой путь из триггера `rst_core` в триггер или память `rst_tile` (или без сброса, но в логике
  тайла) проходит через вентиль с квалификатором.
- **R2.** Квалификаторы — регистры `rst_tile`: `busy` (боковые сигналы), `isolate` (TileLink,
  freeze, входы контроллера), `coreReset` (`coreInReset`). Декод `state` квалификатором не служит.
- **R3. Опережение.** `isolate` = 1 ровно один полный такт до фронта `coreReset`, `busy` — не меньше трёх
  (assert раздела 2.1).
- **R4. Снятие.** `isolate` и `busy` падают через полный такт после `resetInFrontend` = 0; снятие сброса ядра
  синхронно (ResetGen).
- **R5. KEEP, память.** Модули meta / error / tag — на `rst_tile`; `bankedDataArray` — на `rst_core`. Все входы
  разрешения зажаты `freeze` на границе модулей: запись — всех четырёх массивов, чтение — SRAM тегов и
  данных, `read.valid` — meta и error. Адрес и данные квалифицированы разрешением (CE = 0 ⇒ SRAM не
  обращается; при `EnableClockGate` её такт загейчен).
- **R6. Оставшиеся пересечения (исключения, перечень полный).**
  - (а) **WE SRAM данных**: `wen_reg` (`BankedDataArray.scala:940–945`; `SramedDataArray` — `:602–608`) — функция
    триггеров домена ядра (`RegNext(io.write.valid, false.B)` на `rst_core`, `write_valid_dup_reg`,
    `write_bank_mask_reg`, `write_div_addr_dup_reg` без сброса). Квалификатор стоит до триггера, а не после.
    Обоснование: D-входы зажаты `freeze` с sIso, значение 0 с такта решения, асинхронный сброс значение не
    меняет — сигнал статичен. Подтверждается assert-ом «нет записи при freeze» и формальным свойством.
  - (б) **Адрес и данные SRAM** тегов и данных — комбинационно от триггеров ядра; квалифицированы CE / WE = 0.
  - (в) **Выходы массивов** (ответы чтения meta / error / tag / data) идут в логику `rst_core`, которая в это
    время в сбросе; в домен тайла не возвращаются.
  - (г) **MBIST-цепочка массива тегов** (`MbistPipeline` в `DuplicatedTagArray`, `TagArray.scala:128`) — на `rst_tile`,
    а её входы — от регистров вышестоящего `MbistPipeMemBlk` (`MemBlock.scala:2231`) на `rst_core`. Управляющие
    регистры цепочки сбрасываются в 0 и вне MBIST равны 0 (`MbistPipeline`: `reqReg`, `allReg`, `wenReg`, `renReg`,
    `arrayReg`), поэтому асинхронный сброс их не меняет. Режим MBIST — только при общем сбросе.
  - (д) В FULL массивы остаются на `rst_core`, R5 не применяется.
  - (е) ИЛИ на пути сброса `coreBaseReset || coreReset`: в работе `coreReset` меняется, только когда
    `coreBaseReset` = 0; при установке сброса тайла оба меняются асинхронно, иголка на ИЛИ безвредна — `ResetGen`
    снимает сброс только после трёх фронтов.

---

## 7. Обоснование по TileLink 1.9.3

### 7.1. На что опирается каждый механизм

| Механизм | Правило | Пункт 1.9.3 |
|---|---|---|
| Сброс одной стороны связи через адаптер (гейт), без запросов без ответа в момент сброса | «a TileLink-to-TileLink adapter is needed … ensure that there are no unanswered TileLink requests when one half of the crossing is reset» | [@3.2.3] |
| Сброс ≥ 100 тактов, valid = 0; valid можно поднять после первого фронта без сброса | `rstCycles` ≥ 100; гейт держит `b.valid`, `d.valid` к ядру в 0 от sIso до конца sRelease | [@3.2.2] |
| Сброс устанавливается асинхронно, снимается синхронно | `ResetGen` | [@3.2, таблица сигналов] |
| Закрытие A только на границе сообщения | beat-ы разных сообщений не перемежаются; начатый burst доводится | [@4], [@4.1], правило 2 [@5] |
| Снятие `b.valid` к ядру и `b.ready` к L2 в первом такте sDrain | отправитель вправе снять valid непринятого beat-а на следующем такте; ready = 0 — beat не принят | [@4.1], «retract a beat» [@5.1] |
| Probe, принятый в последнем такте sQuiesce, обязан получить ProbeAck до сброса | агент отвечает на принятый запрос; менеджер ждёт ProbeAck на каждый Probe | правило 3.ii [@5], [@9.2] |
| Grant → GrantAck до сброса (счётчик `grants`) | Grant — и ответ, и запрос | [@9.3.9], [@5] |
| Release → ReleaseAck до сброса (счётчик `releases`) | идентификатор занят до ответа | [@6.4] |
| A закрыт, C / D / E идут | приоритет каналов A < B < C < D < E | [@2.2] |
| Удержание Probe (KEEP; sDrain в FULL) | предложенный beat должен быть принят «eventually» — длительность не ограничена, но конечна | правило 3.i [@5] |
| `ProbeAck NtoN` от гейта (FULL) | ProbeAck несёт Shrink или Report; NtoN — Report; поля `source`, `address`, `size` — из Probe, `corrupt` = 0 | [@9.3.5], табл. 36, [@9.1.4], табл. 31 |
| Probe к клиенту без прав законен и прав не меняет | «Probing Master Agents to cap their permissions at a more permissive level than they currently have is allowed» | [@9.3.3] |
| Нет ProbeAckData с NtoN | гейт данных не шлёт | [@9.3.6] |

### 7.2. Известные нарушения режима FULL

Пользователь о них знает и выбрал FULL по умолчанию; в документации пакета они обязательны.

1. **Потеря грязных данных.** L1D с правом T теряет копию без Release / ProbeAckData. Спецификация уменьшает
   права клиента только сообщениями ([@9.1.1], [@9.3.5], [@9.3.10]) и требует вернуть грязные данные
   ([@9.3.6]; «master agents that cache blocks of data must always restore permissions to their slave upon
   request» [@4.4]). Отчёт NtoN по строке, которую клиент держал Dirty, формально ложен: строка возвращается
   к значению в L2 / памяти.
2. **Устаревшая директория L2.** L2 числит за L1D строки, которых там нет. На проводе всё законно (NtoN на
   Probe, Acquire NtoB / NtoT при промахе), а корректность — свойство менеджера. Для CoupledL2 88c39b9: по
   NtoN MSHR снимает бит клиента и переводит TRUNK → TIP (`tl2chi/MSHR.scala:1098–1112`) и продолжает со
   своей копией из DataStorage / releaseBuf; повторный Acquire сброшенной L1D обслуживается как попадание
   (анализ старого патча, §1.3.2–1.3.3, та же ревизия CoupledL2).
3. **AcquirePerm (NtoT и BtoT).** DCache на промах store, перезаписывающего всю строку, шлёт `AcquirePerm`
   вместо `AcquireBlock` (`MainPipe.scala:850` — `full_overwrite`; `MissQueue.scala:845`, `:265`). CoupledL2 в
   обоих случаях посылает `MakeUnique` (`tl2chi/MSHR.scala:380–381`, `:390`) — владение без данных. По `Comp`
   `gotDirty := false` (`:1206–1214`), строка записывается в директорию как TRUNK, клиент = 1, `dirty` = 0
   (`:776–777`). Спецификация требует от менеджера помнить «data not valid» до ReleaseData / ProbeAckData
   [@9.3.2]; CoupledL2 помнит это неявно — «строка в TRUNK у клиента». Сброс L1D и `ProbeAck NtoN` ломают это
   допущение: строка становится TIP clean без клиента (`:1098–1112`). Два случая:
   - **NtoT, промах в L2 — чужие данные.** DataStorage при `MakeUnique` не пишется (`:492` —
     `mp_release.dsWen := !req_acquirePerm`; `:804` — `mp_grant.dsWen` только при `gotGrantData`): в выбранном
     пути остаются данные вытесненной строки. После NtoN L2 выдаёт их как действительные: в ответ на SnpOnce,
     через DCT (Snp\*Fwd, данные из releaseBuf), при повторном Acquire, на Get от ICache / PTW. Это не
     «старое значение», а содержимое **другой** строки (и канал утечки между адресами).
   - **BtoT, попадание в BRANCH — потеря записи другого харта.** При попадании в BRANCH с `needT` CoupledL2
     идёт в HN (`tl2chi/MainPipe.scala:236` — `acquire_on_hit_s3`) тем же `MakeUnique`. Сценарий: харт X
     записал строку A (у X — UD, в памяти v0); наше ядро её прочитало (X → SD, у нас SC со значением v1);
     store на всю строку → `AcquirePerm BtoT` → `MakeUnique`; HN аннулирует копию X без записи в память
     (по CHI — SnpMakeInvalid; поведение HN кластера требует проверки). L1D пишет v2. Сброс ядра, NtoN: L2
     держит v1 как TIP **clean**; вытеснение чистой строки идёт без WriteBack (`tl2chi/MSHR.scala:357` —
     `isWriteBackFull` требует `meta.dirty`). Пока строка в L2, читатели видят v1; после вытеснения — v0 из
     памяти. Пропадает не только наша запись v2, но и **закоммиченная запись другого харта** v1, причём
     немонотонно (v1 → v0).

   Окно в обоих случаях: от Grant на AcquirePerm до первого ReleaseData / ProbeAckData этой строки. Решение
   пользователя 16.11.2026: **не исправлять, описать** (здесь и в PDF). Вариант исправления — В1 (раздел 10).
4. **Probe в sDrain держится, а не отвечается.** Нарушением не является (правило 3.i), длительность —
   единицы тактов.

В KEEP нарушений протокола нет; цена — удержание Probe на всё время сброса (раздел 8.2).

---

## 8. Ограничения и требования к интеграции

### 8.1. Общие

- **Незавершённая последовательность лишает отладки.** Таймаута нет: если L2 или MMIO-устройство не отвечает,
  последовательность стоит в sQuiesce / sDrain с `busy` = 1 и `core_in_reset` = 0. Гейты при этом закрывают выборку
  команд, в том числе из debug ROM, а Debug Module видит харт в сбросе — подключиться отладчиком нельзя. Помогает
  только сброс тайла. Сторожевой таймер — на кластере.
- **Протокол запроса.** Уровень; держать до `core_reset_busy` = 1 и в любом случае не меньше 16 тактов тайла: `busy` мог
  подняться от другого источника, пока этот запрос ещё в синхронизаторе. Ядро стартует после снятия запроса, когда `busy` упадёт.
- **Короткий запрос при остановленном такте теряется.** Синхронизаторы тайла стоят на такте тайла; при
  `WFIClockGate` XSNoCTop будит его своими синхронизаторами на свободном такте, на это нужно время. Отсюда правило
  «держать до `busy`». Интегратор XSTile / XSTileWrap без XSNoCTop обязан сам разбудить такт по запросу и держать его
  до конца последовательности.
- **Входы запроса — только с выходов триггеров.** Запрос не отменяется: иголка, пойманная синхронизатором,
  запускает полный сброс ядра. Комбинационная логика перед входом запрещена.
- **`reset_vector`** стабилен от снятия запроса до `busy` = 0 (до ядра он идёт через `DelayN(5)`,
  `L2Top.scala:264, 275`). По `core_in_reset` судить о старте ядра нельзя.
- **Состояние вне ядра не сбрасывается, его чистит прошивка.** Частный CLINT / TIMER (`UsePrivateClint`,
  `XSTileWrap.scala:53`): `mtimecmp` и `msip` прежние, прерывание может ждать сразу после старта (пока `mie` = 0, оно не
  берётся). PLIC: незавершённый claim остаётся за хартом, нужен complete. Конфигурация PLIC, IOPMP и устройств —
  прежняя.
- **BEU с ядром не сбрасывается: требование к прошивке.** Разрешения, `accrued`, `cause` и `value` остаются прежними.
  После сброса `mnstatus.NMIE` = 0 (`MachineLevel.scala:616`), и ядро не берёт ни NMI, ни прерывания
  (`InterruptFilter.scala:538–544`), даже если линия BEU стоит. Поэтому **до установки NMIE = 1** прошивка обязана прочитать
  `accrued`, `cause` и `value`, затем обнулить `accrued` и `cause` и прочитать `accrued` обратно: от него до `nmip` три
  регистра, и при ранней установке NMIE ядро взяло бы уже снятый NMI. Следующую ошибку BEU запишет в `cause` / `value`,
  только если `cause` = 0. Пока NMI ждёт, WFI не засыпает (`NewCSR.scala:1157`).
- **`cause` = 0 не означает «ошибок нет»** (поведение upstream): `cause` — номер источника, а у ECC ICache номер 0
  (`L2Top.scala:50–56`). Признак этой ошибки — `accrued[0]` = 1, и её `value` затрёт следующая ошибка другого источника.
- **Линия BEU в PLIC от NMIE не зависит**: при включённом `plic_interrupt` она стоит и во время сброса, до очистки `accrued`;
  её может взять другой харт. Снять её он не может: регистры BEU доступны только своему ядру (`L2Top.scala:157–159`).
  Обработчик на другом харте обязан закрыть источник в PLIC или отложить complete до `busy` = 0, иначе прерывание будет
  приходить снова до конца сброса.
- **Ошибки L1 за время последовательности** (`busy` = 1) в BEU не записываются, ошибки ECC от L2 — записываются.
- **MMIO.** Запросы некогерентных агентов, не прошедшие гейт до начала последовательности, теряются, включая
  закоммиченный MMIO store в ожидании гейта. Начатые завершаются.
- **MSI**, принятые ядром до сброса, теряются вместе с interrupt file ядра. Пришедшие во время последовательности ждут:
  одно в мосте IMSIC и 8 в его очереди (`IMSIC.scala:849–883`); дальше запись MSI на шине стоит до конца сброса.
- **sbuffer.** Закоммиченные store, не записанные в DCache, теряются в обоих режимах.
- **Питание.** Запрос после начала последовательности выключения (`l2_flush_en` = 1, `lpState` ≠ sIDLE,
  `XSNoCTop.scala:110–131`) не поддержан: `l2_flush_en` и `cpu_halt` маскируются, а у `lpStateNext` нет перехода назад в sIDLE
  (`utils/LowPowerState.scala:44–51`). Восстановление — только сбросом тайла.
- **Предвыборка L2 (VBOP) хранит виртуальные адреса** прежней программы и после старта ядра транслирует их уже в
  новом контексте. Следствие — только лишние чтения в L2: ответ проходит проверку PMP / PMA и в ядро не попадает.
- **Трасса и TopDown** молчат с первого такта последовательности; команды, завершённые за время
  опустошения, в трассу не попадают.
- **XSTop**, TL-L3 и FakeDCache не поддержаны (`require`). `hartreset` в XSTop сбрасывает весь тайл, как в upstream.
- **Новая логика в DCache**, способная держать транзакцию, должна войти в `missIdle` или `idle`.

### 8.2. KEEP

- **KEEP не лечит ошибки в L1D.** Строки, теги и флаги ошибок переживают сброс, в том числе испорченные. Если
  причина сброса — ошибка в L1D, нужен сброс тайла или FULL.
- **Удержанный Probe останавливает снупы.** Probe, предложенный в sDrain … sRelease, ждёт в SourceB, его MSHR
  занята.
  - Снуп HN к строке L1D (TRUNK, либо любой с клиентом для SnpUnique\* / SnpCleanInvalid / SnpMakeInvalid\*)
    занимает MSHR до конца сброса; когда свободных нет, RXSNP встаёт (исчерпание MSHR — вывод, по коду до конца
    не сверялось).
  - MSHR предвыборки L2 может выбрать жертвой строку L1D (`Directory.scala:272–287`) и послать rProbe; снуп к этой жертве
    встаёт в RXSNP (`tl2chi/RXSNP.scala:82–87`), а RXSNP — одна очередь: за ним встают **все** снупы к этому RN.
  - В RTL-симуляции сработают assert-ы CoupledL2: `STALL_CNT_MAX` = 28000 тактов (`RXSNP.scala:124`) и
    `VALID_CNT_MAX` = 400000 тактов (`MSHR.scala:1460`).
- **Что уменьшает окно**: подсказки предвыборки L1 → L2, `l2PfCtrl` и ответы TLB замаскированы с первого такта
  последовательности — новых предвыборок L2 не создаёт. MSHR, выделенная раньше, может дойти до rProbe уже во
  время сброса; сигнала «предвыборок в полёте нет» у CoupledL2 нет.
- **Сбросы подряд** для L2 и HN — одно удержание суммарной длины. Сторожевой таймер считает от первого
  запроса; между запросами полезна пауза на разбор очереди снупов.
- **Требование к кластеру:** сторожевой таймер на длительность сброса; снятие запроса не должно зависеть от
  транзакции, которой нужен снуп к этому RN (запись отладчика через SBA при удержанном `ndmreset` — взаимная
  блокировка). Для отладки через SBA при удержанном сбросе — FULL.

### 8.3. FULL

Теряются грязные строки L1D и, в редком случае, **закоммиченная запись другого харта** (7.2 п. 3, BtoT); после
AcquirePerm с промахом в L2 возможна выдача чужих данных (там же, NtoT). После сброса L2 делает лишние Probe к
строкам, которых в L1D уже нет.

---

## 9. Следствия для проверки

Вход для архитектора тестов; подробный план — `core-reset/verification/TESTPLAN.md`.

**Конфигурации:** FULL (по умолчанию) и `CFG_KEEP`. Контроллер один на обе; различаются гейт l1d (`answerProbes`) и
`DCacheImp` (`keep`).

**Удалить:** цели и сборки ISO2, `ISO_SHORT`; `CoreResetCtrl_keep`; модель, миттер и elaboration `DCacheQuiesceUnit`;
модель и миттер `TLResetIsolation`, `ISO_MUTANT_NO_ISO`, L3 (заменяет экземпляр гейта TL-UL); P23; S19, K3
(сигнала `done` нет); T4 (маски `req.valid` нет); `ACK_IN_ISO`, `NO_REQ_IN_ISO`.

**Сохранить** (часть — с новыми именами сигналов): P1–P11, P13–P22, P24; S1–S18, S20–S23; T1–T3, T5–T7; I1, I2;
мутанты `RESET_EARLY`, `NO_EARLY_BLOCK`, `NO_EARLY_QUIET`, `LATE_HOLDB`, `STALE_QUIET`, `NO_DRAIN`, `NO_ISO_LEAD`,
`ISO_EARLY_DROP`, `NO_FE_WAIT`, `LATE_FREEZE`, `FREEZE_*`, `LATE_HART_IN_RESET`, `BUSY_GAP`, `GATE_MUTANT_*`; `_NO_MQ_WAIT`,
`_NO_WBQ_WAIT`, `_NO_MP_WAIT`, `_NO_BLOCK` (место внесения — модель DCache); TM1–TM3; K1, K5, K6, K8–K11; L1, L2, L4–L6.

**Изменить:** P8N, P12, S5, S13, K7 — в FULL гейт отвечает с sIso; P19, K2 — решение по `quiet && idle`; P7, P20, P22,
S8, T5 — без `alive`; P21, S9 — опережение ровно один такт; P25, S12, SCEN 8 — сбросы подряд идут sRelease → sReset;
S18, K4 — блокировка от `busy`; T1–T3 — маски боковых сигналов по `busy`; T6 — порт `l1_reset.keep.reset`.

**Добавить:**

| Функция | Проверка | Мутант |
|---|---|---|
| запрос в sRelease не теряется | импульс `req` в один такт в каждом такте sRelease → новый сброс ≥ `rstCycles` | `RELEASE_REQ_LOST` |
| sQuiesce не зависит от Probe | непрерывный поток SnpOnce; граница времени sQuiesce (Probe может задержать refill в арбитре MainPipe, но не остановить) | `QUIESCE_WAITS_ALL` (выход по `idle`) |
| инвариант «B закрыт ⇒ запросов A ядра нет» | на входе в sDrain нет открытых Acquire / Get | `NO_MQ_WAIT`, `NO_EARLY_QUIET` |
| `missIdle` под блокировкой не падает | assert 2.1; RTL-тест DCache | `_NO_BLOCK` |
| Release завершается при удержанном Probe | Release в sDrain и Probe к той же строке, к тому же набору, при полных MSHR | — (направленный, RTL CoupledL2 желателен) |
| FULL: в sDrain гейт не отвечает | Probe в sDrain ждёт sIso | `ACK_IN_DRAIN` |
| блокировка DCache до конца последовательности | нет приёма store / AMO / CMO / промаха при `busy` | `BLOCK_DROPPED_IN_ISO` |
| BEU | регистры BEU переживают сброс ядра; ложной ошибки за последовательность не записано | `BEU_ERR_NOT_MASKED` |
| маски с первого такта | все выходы ядра по 6.2, в том числе `l2_flush_en` = 1 от ядра в sQuiesce | `MASK_BY_ISOLATE` |
| пробуждение такта | запрос снят сразу после подъёма `busy` при `isWFI` = 1: такт не остановлен до конца | `NO_BUSY_WAKE` |
| `require` | отрицательная elaboration: KEEP без `EnableCoreReset`; XSTop; TL-L3; FakeDCache | — |

Опустошение проверяется на RTL настоящей DCache (AMO-промах, CBO, WFI с неотправленным Acquire, Probe в последнем
такте sQuiesce и в первом такте sDrain). Табло L2 в FULL допускает NtoN по строке, которую L2 числит за L1D. Стенды
elaboration (`verification/elab/`) переводятся на порт `l1_reset` и `new CoreResetCtrl(rstCycles)`.

Эталонные числа регрессии изменятся: новые утверждает пользователь. Эталон идентичности снимается заново, с f2145ad.

---

## 10. Варианты (не входят в дизайн)

| № | Вариант | Что закрывает | Почему не включён |
|---|---|---|---|
| В1 | FULL: не слать `AcquirePerm` (`MissQueue.scala:265, 845` — выбор `acquireBlock`) | 7.2 п. 3, оба случая | ReadUnique с данными на каждый промах полной перезаписи; решение 16.11.2026 |
| В2 | CoupledL2: бит «данные недействительны» после MakeUnique | 7.2 п. 3 без потери скорости | чужой код |
| В4 | KEEP: ядро вне сброса, стоит, DCache отвечает на Probe; после снятия запроса — второй короткий сброс | 8.2 | второй механизм сброса |
| В5 | CoupledL2: выход «нет MSHR предвыборки» | остаток 8.2 | чужой код |
| В8 | таймаут с выходом ошибки | 8.1, незавершённая последовательность | сбрасывать ядро с открытыми транзакциями нельзя; решает кластер |

---

## 11. Места, где возможен отказ сборки

Чтением кода проверено; на базе 7b16188 полная сборка FULL и KEEP и идентичность I1 / I2 прошли, на f2145ad их надо повторить:

- **Типы `gated`.** `NodeHandle`, `TLClientNode`, `TLTempNode`, `TLNameNode` и цепочка `a := b := c` — подтипы
  `TLOutwardNode` (`rocket-chip/…/diplomacy/Nodes.scala:381–431`, `tilelink/package.scala:11`); перегрузка
  `:=` от `OutwardNodeHandle` есть и у `NodeHandle` (`:431`), и у `InwardNodeHandle` (`:551`).
- **Порядок связывания.** `gated("l1d")` связывает `dcache_port := buffer := client` раньше, чем `l1d_logger := …`. Порядок
  рёбер это меняет только внутри одного узла, а у всех этих узлов по одному ребру; порядок входов
  `misc_l2_pmu` (l1d, l1i, ptw) прежний.

Если всё же откажет:

| Что | Что делать |
|---|---|
| I1 / I2 расходятся при `EnableCoreReset = false` | по diff найти ребро; на нём заменить `gated(...)` на `if (EnableCoreReset) <строка с gated> else <строка upstream дословно>`. То же для `recv := …` |
| `gated` не проходит типизацию | то же `if / else` на этом ребре; сигнатуру не усложнять |
| срабатывает assert о `missIdle` | не ослаблять: это означает незаблокированный путь в MissQueue. Найти его и добавить в блок 5.8 |

Отступление от остальных пунктов документа — только через координатора.

---

## 12. Решения

| Дата | Решение |
|---|---|
| 15.11.2026 | FULL по умолчанию, KEEP параметром; без обхода строк; изоляция раньше сброса; сброс-уровень ≥ 100 тактов; раннее закрытие A некогерентных; точные флаги пустоты |
| 16.11.2026 | FULL: `AcquirePerm` (NtoT, BtoT) не менять, описать (7.2 п. 3) |
| 16.11.2026 | KEEP: на сбросе тайла meta / error / tag, `bankedDataArray` — на сбросе ядра; freeze зажимает запись и чтение |
| 16.11.2026 | `hartInReset` = `busy`; набор портов; `core_in_reset` = «сброс установлен»; `rstCycles` в YAML не выносить |
| 16.11.2026 | идентичность RTL при `EnableCoreReset = false` — сравнение полного XSNoCTop с эталоном базы |
| 16.11.2026 | сторожевой таймер — на кластере; питание — ограничение; входы запроса — с триггеров |
| 22.12.2026 | частный TIMER не сбрасывать, описать |
| 22.12.2026 | BEU с ядром **не сбрасывать** (отменяет решение того же дня): при NMIE = 0 его NMI безвреден, а причина ошибки после зависания нужна; прерывания BEU не маскировать |
| 22.12.2026 | база патча f2145ad (CoupledL2 88c39b9); эталон идентичности — от неё |
| 22.12.2026 | ошибка upstream `WFIClockGate` — не исправлять, описать; пробуждение проверять на временной копии |
| 22.12.2026 | запрос в sRelease — сразу в sReset; B между сбросами подряд не открывается |
| 22.12.2026 | выход из sQuiesce — по `missIdle && earlyQuiet`; `DCacheQuiesceUnit` и флаг ProbeQueue удалены |
| 22.12.2026 | FULL: гейт отвечает NtoN с sIso; режим — параметр гейта, контроллер один |
| 22.12.2026 | sIso — ровно один такт, `isoCycles` удалён |
| 22.12.2026 | одна маска выходов ядра по `busy`; трасса и ошибки L1 для BEU за время последовательности теряются |
| 22.12.2026 | один класс адаптера `TLQuiesceGate`; помощник `gated`; один бандл `L1ResetIO` |
| 22.12.2026 | XSTop, TL-L3, FakeDCache — `require`; `CoreResetKeepL1` без `EnableCoreReset` — `require` |
| 22.12.2026 | оставлены: разрез моста предвыборки L1 → L2, `core_reset_busy` как источник пробуждения, `isWFI && !w`, прямое `hartIsInReset` = 1 при `busy` |

Полные отчёты — `core-reset/review/DESIGN_review_1.md`, `DESIGN_review_2.md`.

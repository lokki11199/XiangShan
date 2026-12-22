# Ревью v6 (22.12.2026): исправления и упрощения — предложение архитектора

**Статус: принято пользователем 22.12.2026 целиком, по всем семи вопросам C.7 — «да» (рекомендации архитектора).** Основание — ревью кода и архитектуры
22.12.2026: 0 critical/major, 5 minor (F1–F5) и мелкие замечания (F6). Ниже — отчёт архитектора без изменений,
перед ним — замечания координатора после сверки с кодом (чтение кода, без сборки и прогонов).

## Замечания координатора

- Сверено с кодом и подтверждено: `MissEntry.io.req_addr.valid := req_valid` (`MissQueue.scala:912`);
  `blockC_s1` от MSHR — константа 0 (`MSHRCtl.scala:163`); `pmp_resp` читается только под
  `RegNext(resp.valid)` (`BestOffsetPrefetch.scala:515, 527–532`); frontend выходит из сброса последним;
  регистры BusErrorUnit (`accrued`, `local_interrupt`, `cause`) переживают сброс ядра.
- **Отклонение от отчёта, S8, XSNoCTop:** условие `isWFI && !w` оставить. Без него автомат `WfiStateNext`
  при активном запросе и ещё не снятом `isWFI` проходит sNORMAL → sGCLOCK → sFLITWAKE, то есть лишний раз
  останавливает такт. Это безвредно, но удаление не экономит ни строки.
- В таблице C.5 колонка «Было» для трёх файлов (`XSTile`, `XSTileWrap`, `XSNoCTop`) и для `SoC` включает удалённые
  строки; вставленных строк в патче всего 924 (`git diff --numstat 7b16188`).

---

# Архитектура исправлений и упрощений патча core-reset v6

**Статус.** Только чтение кода: сборок, прогонов и elaboration не было, файлы не менялись. База 7b16188, CoupledL2 55d8e69, HEAD b7c4e148b. Номера строк — по рабочему дереву. «ВЫВОД» — следует из чтения кода, прогоном не подтверждено; перечень таких мест — в C.8.
Сокращения: CR = `src/main/scala/xiangshan/CoreReset.scala`, XT = `.../XSTile.scala`, L2T = `.../L2Top.scala`, MQ = `.../cache/dcache/mainpipe/MissQueue.scala`, MP = `.../mainpipe/MainPipe.scala`, CL2 = `coupledL2/src/main/scala/coupledL2`.

**Итог**
- Патч: 16 файлов, +924 → 14 файлов, ≈ +465 (оценка).
- Контроллер: выходов 9 → 4, регистров 6 → 5, параметров 3 → 1. Один класс адаптера вместо двух, `DCacheQuiesceUnit` исчезает.
- F1–F6 решены. F2, F4 и часть F6 решаются самими упрощениями, F3 — единой маской по `busy`.
- Пользователю: 7 вопросов (C.7). По существу меняют поведение 1–4.

---

## Часть A. Исправления

### F1. BusErrorUnit сбрасывается вместе с ядром

**Проблема.** BEU стоит в L2Top на сбросе тайла (L2T:83). После сброса ядра в нём остаются `cause`, `accrued`, `enable`, `local_interrupt`, `global_interrupt`. Перезапущенное ядро может сразу получить NMI (`MemBlock.scala:2057`) от ошибки прошлой жизни.

**Решение: порт сброса BEU сидит на той же сети, что и сброс ядра.**

XSTile:
```scala
val coreRst = withClockAndReset(clock, (coreBaseReset || ctl.io.coreReset).asAsyncReset) { ResetGen(io.dft_reset) }
core.module.reset := coreRst
l2top.module.io.beu_ctl.get.reset := coreRst.asAsyncReset
l2top.module.io.beu_ctl.get.mask  := ctl.io.busy
```
`L2TopInlined`:
```scala
// diplomacy: level interrupt to the PLIC, masked during the core reset
val beu_int_gate = Option.when(EnableCoreReset)(IntAdapterNode())
beu_int_gate.foreach(_ := beu.intNode)
val beu_int_out_node: IntOutwardNode = beu_int_gate.getOrElse(beu.intNode)   // used by XSTile.beu_int_source
// Imp.io
val beu_ctl = Option.when(EnableCoreReset)(new Bundle { val reset = Input(AsyncReset()); val mask = Input(Bool()) })
// Imp body, after the upstream lines
io.beu_ctl.foreach { c =>
  beu.module.reset := c.reset
  when (c.mask) { beu_int_out(0) := false.B }                                 // NMI of the core
  beu_int_gate.get.in.zip(beu_int_gate.get.out).foreach { case ((i, _), (o, _)) =>
    o := i; when (c.mask) { o.foreach(_ := false.B) } }                        // PLIC
}
```

- **Дерево сброса L2Top.**
  - С `ResetGen`: `ResetGenNode(CellNode(reset_core), ModuleNode(inner.module))` (L2T:411–418) не меняется. BEU получает явный `reset` и выходит из дерева.
  - Без `ResetGen`: `reset_core := DontCare`, `coreBaseReset` берётся от сброса тайла; `ResetGen` в XSTile от `debugOpts` не зависит.
  - Внешний `L2Top.Imp.io` — `cloneType` + `<>`, порт пробросится сам.
- **Сброс тайла** тоже сбрасывает BEU: `coreBaseReset` входит в ИЛИ. BEU выходит из сброса на 3 такта позже остального L2Top, раньше ядра — безвредно.
- **Тип сброса** — AsyncReset, как у остальных триггеров тайла. DFT закрывает `ResetGen`.
- **Источник без иголок**: `coreReset` — регистр. ИЛИ с `coreBaseReset` уже разобрано в R6(е).
- **TileLink-запрос в полёте** невозможен:
  - к BEU приходят только `i_mmio` и `d_mmio` (L2T:151–153), `mmio_port` диапазон BEU отфильтровывает (L2T:167–171);
  - SBA и другие харты до BEU не достают;
  - запрос от входа в гейт до ответа считают гейты i/d_mmio, то есть `earlyQuiet`. В точке сброса и `TLBuffer`, и BEU пусты.
- **RDC**: `d.valid` BEU есть функция `a.valid` из буфера на сбросе тайла (0). Остаются два прерывания — оба зажаты. Входы ошибок идут из домена тайла внутрь, зажим не нужен.
- **Идентичность**: всё под `Option.when(EnableCoreReset)`, `beu_int_source` = `beu.intNode` дословно.
- **Потеря**: ошибка ECC от L2, пришедшая, пока BEU в сбросе, не запишется. Для этого BEU так было и в upstream при `hartResetReq`.
- **Отклонено**:
  - синхронный сброс `reset || coreReset` — смешение типов сброса на одном порту, вероятна ошибка InferResets (не проверялось);
  - `coreReset` на BEU без `ResetGen` — нет DFT-обхода;
  - очистка регистров — нужна правка rocket-chip.

**Частный CLINT/TIMER** (`XSTileWrap.scala:52`, при `UsePrivateClint`) — только документировать: `mtimecmp` и `msip` переживают сброс ядра. Прерывание может ждать сразу после старта, пока `mie` = 0 оно не берётся; прошивка обязана переинициализировать таймер. В upstream `hartResetReq` сбрасывал `reset_sync` тайла.

### F2. Короткий запрос в sRelease теряется
Сейчас `req` проверяется только внутри `when (coreUp)`. Исправление — S1: из sRelease при `req` сразу обратно в sReset (`coreReset := 1`, `cnt := 0`).

Запрос в каждом состоянии: sIdle запускает последовательность; sQuiesce…sReset удовлетворяются текущим сбросом (он ещё впереди или идёт); sRelease даёт новый сброс. Потерянных запросов нет.

### F3. `l2_flush_en` не замаскирован до sIso
Единая маска по `busy` (S8): `l2_flush_en`, `cpu_halt` и остальные выходы ядра равны 0 с первого такта. Ограничение по питанию (DESIGN 8.1: запрос после начала `l2_flush_en` не поддержан) остаётся.

### F4. sQuiesce не кончается под потоком SnpOnce
**Причина.** Выход требует все четыре флага пустоты, а B открыт. Поток Probe держит MainPipe / ProbeQueue / WBQ непустыми, пока HN шлёт снупы.
**Исправление** — S2: выход из sQuiesce при `missIdle && earlyQuiet`. Оба сигнала под блокировкой монотонны и от Probe не зависят. Остальные флаги ждём в sDrain, где новых Probe уже нет.

Инвариант для кода и DESIGN: **B закрывается, только когда у ядра нет ни одного незавершённого запроса A** (такому запросу L2 может быть нужен Probe в L1D).

### F5. `CoreResetKeepL1` без `EnableCoreReset`
`require(EnableCoreReset || !CoreResetKeepL1, "CoreResetKeepL1 has no effect without EnableCoreReset")` в трейте `HasSoCParameter`, рядом с существующими `require` (`SoC.scala:~226`). Вычисляется при построении дизайна, после всех `alter` YAML. В конструкторе `SoCParameters` нельзя: YAML применяет параметры по одному, промежуточное состояние (KEEP раньше Enable) упало бы.

### F6. Мелкие

| Замечание | Исправление |
|---|---|
| assert R3 проверяет только один такт опережения | sIso — ровно один такт (S7), и `!coreReset \|\| RegNext(isolate)` становится точной записью R3 |
| assert freeze отключён, пока DCache в сбросе | обернуть в `withReset(keep.reset)` (сброс тайла): проверяется весь sReset |
| неверный комментарий у `l2_tlb_req.req.ready` | `PrefetchReqBuffer` L2 к `fire` не привязан (`CL2/prefetch/BestOffsetPrefetch.scala:459–463`), без ответа запись повторяет запрос (`:563`). Правильно: маска `ready` нужна для RDC, это комбинационный путь в `train.ready` (`:739`) |
| неверное обоснование R6(г) | входы `MbistPipeline` массива тегов (`TagArray.scala:128`) идут не от DFT-входов тайла, а от регистров вышестоящего `MbistPipeMemBlk` (`MemBlock.scala:2217`) на **сбросе ядра**. Верно так: управляющие регистры цепочки сбрасываются в 0 и вне MBIST равны 0, поэтому асинхронный сброс их не меняет. Исключение остаётся, MBIST — только при общем сбросе |

---

## Часть B. Упрощения

### Сводка

| № | Вердикт | Убирает | Меняет поведение |
|---|---|---|---|
| S1 sRelease → sReset | **брать** | ветка, провал F2 | да: B между сбросами подряд не открывается |
| S2 sQuiesce ждёт только miss | **брать** | `DCacheQuiesceUnit`, 88 строк, файл, автомат | да: B закрывается раньше |
| S3 флаги | **брать частично** | флаг ProbeQueue, порт `busy` MissEntry | нет |
| S4 `block = busy` | **брать** | декод `l1.req` | нет (снаружи) |
| S5 гейт: `block` + `isolate` | **брать** | 4 выхода контроллера | FULL: NtoN на такт раньше |
| S6 один класс адаптера | **брать** | `TLResetIsolation`, ~45 строк | нет |
| S7 без `isoCycles` | **брать** | параметр, 2 конфигурации | нет |
| S8–S10 маска по `busy` | **брать** | `isoHold`, `pmpDeny`, двойные условия, ~50 строк | да: сигналы молчат с первого такта |
| S11 помощник `gated` | **брать** | ~35 строк `if/else` | нет |
| S12 `require` вместо поддержки | **брать** | привязки в Top, мост L3 | конфигурация отвергается явно |
| S13 один бандл | **брать** | 3 порта | нет |
| S14 один блок `when` | **брать** | 3 блока из 4 | нет |
| S15 без `alive` | **брать** | регистр, порт | нет |
| S16 без `releasing` | **брать** | регистр | нет |

### S1. sRelease → sReset
- **Безопасно**: `isolate` = 1 с sIso, через гейты ничего не прошло, массивы KEEP под freeze, `ackPending` гейта переживает. `ResetGen` асинхронно ставит сброс снова, `cnt` с нуля — опять ≥ 100 тактов.
- **KEEP**: исчезает окно B в 3–5 тактов между сбросами (DESIGN 8.2). Оно было не гарантией, а случайностью. Правило прежнее: сторожевой таймер считает от первого запроса.
- **Проверка**: P25 и S12 переписать на sRelease → sReset; новый мутант `RELEASE_REQ_LOST` (импульс в sRelease).

### S2. Разделение ожиданий
- **`missIdle` монотонен под блокировкой.** Запрос, принятый тактом раньше, виден как `miss_req_pipe_reg.reg_valid()`, затем как `req_valid` (MQ:553–555, 1111–1118). AMO с непринятым промахом переигрывается (MP:499, 899). WFI по-прежнему маскируется, иначе неотправленный Acquire не уйдёт.
- **sDrain конечен.** Новой работы нет, кроме принятых Probe. Окно LR/SC ограничено счётчиком (MP:611–639).
- **Release завершится при удержанном Probe:**
  - MSHR не блокируют C (`CL2/tl2chi/MSHRCtl.scala:163`), у C приоритет (`RequestArb.scala:141, 155–157`);
  - остаются только преходящие блокировки: тот же набор в s2 (`tl2chi/MainPipe.scala:933`) и `grantQueue` (`GrantBuffer.scala:295–324`), её опустошает D, а он открыт;
  - для L2 удержанный Probe неотличим от Probe, ждущего в L1D.
- **Нужны два выхода DCache**: `missIdle` и `idle` = miss && wbq && mp. Счётчики гейта их не заменяют: они не видят неотправленный Acquire (C16), Release до гейта и store в s3.
- **Остаток из upstream**: в арбитре MainPipe Probe приоритетнее refill (MP:255–264); на практике частоту Probe ограничивают MSHR L2. Не трогаем.
- **Проверка**:
  - новый сценарий «бесконечный SnpOnce» с границей времени, мутант `QUIESCE_WAITS_ALL`;
  - assert: `missIdle` не падает при `block`;
  - направленные: Release в sDrain при удержанном Probe к той же строке, к тому же набору и при полных MSHR.
  - Уходят модель и миттер `DCacheQuiesceUnit`.

### S3. Флаги
- **ProbeQueue — убрать**: каждый Probe за гейтом считает счётчик `probes` до ухода ProbeAck. `Probe.scala` возвращается к upstream.
- **MissEntry — убрать новый порт**: `io.req_addr.valid := req_valid` уже есть (MQ:912).
- **MainPipe — порт `busy` оставить** (4 строки). `status.s2/s3.valid` содержат `&& !req.replace` (MP:1031, 1034), а `replace` задан не на всех путях. Избыточность здесь дешевле риска.
- **WBQ `empty` — оставить.**

### S4. `l1.block = busy`
В sReset сигнал безразличен. В sRelease frontend выходит из сброса последним, инструкций ещё нет. Блок и изоляция снимаются одним фронтом. P23 исчезает; мутант `NO_REQ_IN_ISO` → `BLOCK_DROPPED_IN_ISO`.

### S5. Гейт с двумя входами
- `block`: A на границе сообщения и B. Для некогерентных = `busy`, для L1D и icachectrl = `drain`.
- `isolate`: закрывает всё.
- `answerProbes` — параметр elaboration гейта l1d (= `!CoreResetKeepL1`), а не сигнал. Гейт отвечает NtoN при `isolate`, то есть уже в sIso.
- **Изменение относительно решения v6** «в sIso Probe держится». L1D уже отрезана и через такт безусловно сбрасывается, снаружи разницы нет. Взамен режим исчезает из контроллера целиком: один контроллер на FULL и KEEP (вопрос 1).
- Закрытие A у L1D в sDrain формально избыточно (`missIdle` + `block`) — **оставить как защиту**, код общий.
- **Проверка**: `ACK_IN_ISO` теряет смысл → `ACK_IN_DRAIN`; P8N, P12, S13, K7 сдвинуть на sIso; `CoreResetCtrl_keep` не нужен.

### S6. Один класс адаптера
Зажимы `TLResetIsolation` совпадают с зажимами A/D гейта; на этом ребре «вход» — сторона тайла. `block` = `drain`, а не `busy`: иначе начатый MMIO-запрос ядра к icachectrl не дойдёт, `d_mmio` не затихнет — взаимная блокировка. **Записать в комментарий у вызова.**
Проверка: L3 `fv_adapters` → экземпляр гейта; `ISO_MUTANT_NO_ISO` исчезает.

### S7. Без `isoCycles`
Параметра никто не задаёт (в YAML не вынесен). Уходят `require` ≤ 2 для KEEP, ISO2-конфигурации, `ISO_SHORT`. `NO_ISO_LEAD` остаётся.

### S8–S10. Одна маска по `busy`
Все выходы ядра: `Mux(busy, 0, x)`; только `resetInFrontend` → 1. `busy` — регистр, встаёт не позже чем за 2 такта до `isolate` и падает вместе с ним, поэтому как квалификатор RDC строже.

| Сигнал | Почему 0 годится |
|---|---|
| `l2PfCtrl` | `master_en` = 0 выключает BOP, TP и приёмник (`CL2/prefetch/Prefetcher.scala:241–245`) |
| трасса `mstatus` | при `valid` = 0 не используется |
| `robTrueCommit` | только статистика; после сброса и так с 0 |
| `l2_pf_en` | в CoupledL2 не используется |
| `msiAck` | рукопожатие четырёхфазное |
| `l2_tlb_req.resp.valid` | запись повторит запрос |

- **`l2_pmp_resp` — зажим не нужен**: читается только с `RegNext(resp.valid)` (`BestOffsetPrefetch.scala:515, 527–532`). Ответ к последнему `resp` приходит в первый такт `busy`, ядро ещё живо.
- **Маска `req.valid` в ядро не нужна**: ответы и `ready` замаскированы.
- **Разрез моста предвыборки L1 → L2 оставить**: функционально хватило бы `master_en`, но без разреза остаётся RDC-путь без квалификатора.
- **`hartIsInReset`**: ИЛИ с `busy` оставить — точность с первого такта, одна строка.
- **Цена**: за такты опустошения теряются трасса и ошибки BEU (BEU всё равно сбрасывается).
- **XSNoCTop**: `isWFI && !w` не нужно, `cpu_halt` уже 0; хватает `flitpend || w`. **`core_reset_busy` из источников пробуждения не убирать**: если запрос снят сразу после подъёма `busy`, `isWFI` ещё ~3 такта равен 1 в синхронизаторе, такт остановится посреди последовательности.
- **Проверка**: T1–T3 по `busy`; T4 убрать; мутант `MASK_BY_ISOLATE`; направленный тест гонки WFI (мутант — убрать `busy` из пробуждения).

### S11. Помощник
```scala
private def gated(name: String, early: Boolean)(core: TLNode): TLNode =
  if (!EnableCoreReset) core
  else { val g = LazyModule(new TLQuiesceGate(name, early, answerProbes = name == "l1d" && !CoreResetKeepL1))
         coreGates += g; g.node := core; g.node }
```
Все шесть рёбер — в одну строку. Для l1d аргумент — цепочка `dcache_port := buffer.node := clientNode`. Типы узлов (`TLTempNode`, `TLNameNode`) и порядок привязки могут потребовать правки. Структурное доказательство — I1/I2: при расхождении вернуть `if/else` на этом ребре.

### S12. `require` вместо поддержки
- **Top.scala**: `require(!EnableCoreReset, "EnableCoreReset needs XSNoCTop")` вместо трёх привязок.
- **Мост L1 → L3**: `l3_pf_sender_opt` есть только при TL-L3 (`MemBlock.scala:272`), его потребитель — только `Top.scala:160–271, 565`. В XSTile — `require(memBlock.l3_pf_sender_opt.isEmpty)` при `EnableCoreReset`, строка моста — как в upstream.
- **FakeDCache**: только `MinimalSimConfig` (`Configs.scala:244–256`), несинтезируемая. `require(coreParams.dcacheParametersOpt.nonEmpty)`, файл возвращается к upstream.

### S13. Один бандл
```scala
class L1ResetIO(keepL1: Boolean) extends Bundle {   // in CoreReset.scala
  val block    = Output(Bool())    // no store, atomic, CMO, new miss
  val missIdle = Input(Bool())     // no request on channel A outstanding or pending
  val idle     = Input(Bool())     // MissQueue, WritebackQueue and MainPipe are empty
  val keep     = Option.when(keepL1)(new Bundle {
    val freeze = Output(Bool()); val reset = Output(AsyncReset()) })
}
```
Один `Option`-порт через XSCore, MemBlock, DCache.

### S14. Один блок блокировок
Один `when (r.block)` после последнего соединения этих портов (~`DCacheWrapper.scala:1726`): WFI, `missQueue.io.req`, `missReqArb`, `queryMQ`, CMO, store, atomic. Действует last connect; комментарий «must stay after all connections» обязателен. K4 и S18 ловят ошибку порядка.

### S15, S16. `alive` и `releasing`
- DCache выходит из сброса раньше frontend: `MemBlock.scala:2120–2130`, затем backend и frontend (`XSCore.scala:306–309`, `Backend.scala:893–917`, `Frontend.scala:452`). Без `ResetGen` сеть общая, `isolate` падает через полный такт — R4 выполнен.
- Вместо `releasing` квалификатор `!coreReset` (регистр) в sRelease; состояние и так проверяет `switch`.
- Мутанты `NO_FE_WAIT`, `ISO_EARLY_DROP` остаются.

### Что намеренно НЕ упрощать
- Регистр `isolate` вместо декода `state` (иголки).
- Независимые гейты вместо доверия флагам DCache: перекрёстная проверка.
- Assert «нет трафика при `isolate`».
- `gatesQuiet` в sDrain, хотя `earlyQuiet` уже был 1.
- По синхронизатору на каждый источник запроса.
- Отдельный sIso: слить его с sReset значит потерять опережение.
- **Комментарии** сократить примерно вдвое; оставить «почему»: порядок `when`, S6, S14, инвариант F4, пробуждение WFI.

---

## Часть C. Итоговый дизайн

### C.1. Контроллер
```scala
class CoreResetCtrl(rstCycles: Int = 100) extends Module {
  require(rstCycles >= 100 && rstCycles < 255)
  val io = IO(new Bundle {
    val req         = Input(Bool())   // level, synchronised
    val missIdle    = Input(Bool())   // core reset domain
    val idle        = Input(Bool())   // core reset domain
    val coreInReset = Input(Bool())   // core reset domain: the frontend, last to leave reset
    val earlyQuiet  = Input(Bool())
    val gatesQuiet  = Input(Bool())
    val busy = Output(Bool()); val drain = Output(Bool()); val isolate = Output(Bool()); val coreReset = Output(Bool())
  })
  val sIdle :: sQuiesce :: sDrain :: sIso :: sReset :: sRelease :: Nil = Enum(6)
  val state = RegInit(sIdle); val cnt = RegInit(0.U(8.W))
  val busy = RegInit(false.B); val isolate = RegInit(false.B); val coreReset = RegInit(false.B)

  val missIdle = io.missIdle && !isolate
  val idle     = io.idle && !isolate
  val coreUp   = !io.coreInReset && !coreReset

  switch (state) {
    is (sIdle)    { when (io.req) { state := sQuiesce; busy := true.B } }
    is (sQuiesce) { when (missIdle && io.earlyQuiet) { state := sDrain } }
    is (sDrain)   { when (io.gatesQuiet && missIdle && idle) { state := sIso; isolate := true.B } }
    is (sIso)     { state := sReset; coreReset := true.B; cnt := 0.U }
    is (sReset)   { when (cnt < rstCycles.U) { cnt := cnt + 1.U }
                    .elsewhen (!io.req) { state := sRelease; coreReset := false.B } }
    is (sRelease) { when (io.req) { state := sReset; coreReset := true.B; cnt := 0.U }
                    .elsewhen (coreUp) { state := sIdle; isolate := false.B; busy := false.B } }
  }
  io.busy := busy; io.drain := state === sDrain; io.isolate := isolate; io.coreReset := coreReset
}
```
Assert-ы: `busy === (state =/= sIdle)`; `isolate === (sIso || sReset || sRelease)`; `coreReset === (state === sReset)`; `!coreReset || RegNext(isolate, false.B)`; `!isolate || io.gatesQuiet`; `missIdle` не падает, пока `busy` и `!isolate`. Последний — с допуском на первый такт `busy`; точную форму подтвердить на RTL-тесте.

### C.2. Выходы по состояниям (FULL и KEEP одинаковы, кроме двух строк)

| | sIdle | sQuiesce | sDrain | sIso | sReset | sRelease |
|---|---|---|---|---|---|---|
| `busy` = `hartInReset` = `l1.block` = маска = A некогерентных | 0 | 1 | 1 | 1 | 1 | 1 |
| `drain` (A и B l1d, A icachectrl) | 0 | 0 | 1 | 0 | 0 | 0 |
| `isolate` | 0 | 0 | 0 | 1 | 1 | 1 |
| `coreReset` = `core_in_reset` = сброс BEU | 0 | 0 | 0 | 0 | 1 | 0 |
| FULL: Probe | к L1D | к L1D | держится | NtoN | NtoN | NtoN |
| KEEP: Probe / `freeze` | к L1D / 0 | к L1D / 0 | держится / 0 | держится / 1 | держится / 1 | держится / 1 |

### C.3. Гейт
```scala
class TLQuiesceGate(val gateName: String, val early: Boolean, answerProbes: Boolean = false)
// io: block, isolate (in); quiet (out). Counters, aFirst, quiet: as now.
out.a <> in.a; in.d <> out.d
when ((io.block && aFirst) || io.isolate) { out.a.valid := false.B; in.a.ready := false.B }
when (io.isolate) { in.d.valid := false.B; out.d.ready := false.B }
if (hasBCE) {
  in.b <> out.b; out.c <> in.c; out.e <> in.e
  when (io.isolate) { /* c, e: valid and ready 0 on both sides */ }
  when (io.block || io.isolate) { in.b.valid := false.B; out.b.ready := false.B }
  if (answerProbes) {                                   // L1D is reset with the core and holds nothing
    when (io.isolate || ackPending) { in.b.valid := false.B; out.b.ready := io.isolate && !ackPending }
    when (ackPending) { in.c.ready := false.B; out.c.valid := true.B; out.c.bits := ackNtoN }
  }                                                     // must stay last
}
```

### C.4. DCacheImp
1. `r.missIdle := missQueue.io.empty.get`; `r.idle := missQueue.io.empty.get && wb.io.empty.get && !mainPipe.io.busy.get`.
2. Блок блокировок (S14).
3. `r.keep.foreach { k => … }`: `reset` трёх массивов := `k.reset`, зажимы `freeze` как сейчас, assert под `withReset(k.reset)`.

Заметка для DESIGN (FULL): после сброса `TagSRAMBank` до 256 тактов пишет нули (`TagArray.scala:66–92`), `tag_read.ready` = 0, MainPipe стоит (MP:274). Первый Probe или refill просто ждёт — корректно.

### C.5. Файлы (вставленные строки, оценка)

| Файл | Было | Станет | | Файл | Было | Станет |
|---|---|---|---|---|---|---|
| `system/SoC.scala` | 11 | 13 | | `cache/dcache/DCacheWrapper.scala` | 84 | 60 |
| `top/Top.scala` | 4 | 1 | | `cache/dcache/FakeDCache.scala` | 7 | 0 |
| `top/XSNoCTop.scala` | 24 | 17 | | `mainpipe/MainPipe.scala` | 4 | 4 |
| `top/YamlParser.scala` | 12 | 12 | | `mainpipe/MissQueue.scala` | 6 | 3 |
| `xiangshan/CoreReset.scala` | 399 | 200 | | `mainpipe/Probe.scala` | 3 | 0 |
| `xiangshan/XSCore.scala` | 7 | 4 | | `mainpipe/QuiesceUnit.scala` | 88 | 0 |
| `xiangshan/XSTile.scala` | 260 | 110 | | `mainpipe/WritebackQueue.scala` | 4 | 3 |
| `xiangshan/XSTileWrap.scala` | 26 | 22 | | `mem/MemBlock.scala` | 6 | 3 |
| `xiangshan/L2Top.scala` | 0 | **12** | | **Всего** | **924** | **≈ 465** |

`L2Top.scala` — новый файл патча. Правило CLAUDE.md §4 «16 файлов» и `make_package.sh` обновить на 14.

### C.6. Сверка

| Требование / правило | Чем обеспечено |
|---|---|
| FULL по умолчанию, KEEP параметром | `answerProbes` и `keep` — параметры elaboration |
| изоляция ≥ 1 такт до сброса (R3) | sIso, регистр, assert |
| сброс-уровень ≥ 100 тактов | `cnt`; и при повторе из sRelease |
| раннее закрытие A некогерентных | `block` = `busy` |
| точная пустота, без фиксированных ожиданий | `missIdle`, `idle`, `quiet`; единственный счётчик — длина сброса |
| быстрое закрытие B | с первого такта sDrain, sDrain наступает раньше прежнего |
| идентичность при `EnableCoreReset = false` | `Option` / `if`; доказывают I1/I2 |
| подмодули не меняются | да |
| R1, R2 | квалификаторы `busy`, `isolate`, `coreReset` — регистры сброса тайла |
| R4 | `coreUp`; полный такт после frontend |
| R5, R6 | без изменений; R6(г) — новое обоснование. Добавить: BEU на `rst_core`, оба прерывания зажаты `busy` |

**Взаимодействия**
- **S1 + KEEP**: `keep.reset` от `coreReset` не зависит, freeze не снимается, строки целы.
- **S2 + S3 + S5**: флага ProbeQueue нет, но принятый Probe держит `probes` ≠ 0, значит `gatesQuiet` = 0. Probe в последнем такте sQuiesce покрыт тем же.
- **S2 + S4**: `missIdle` монотонен только потому, что `block` стоит с того же такта, что `busy`.
- **S8 + F1**: маска ошибок в BEU — `busy`, сброс — `coreReset`; прерывания закрыты весь интервал, после `busy` = 0 BEU чист.
- **S8 + XSNoCTop**: см. пробуждение WFI.
- **S5 + S1**: ответ NtoN через границу sRelease → sReset не рвётся, `ackPending` на сбросе тайла.

### Проверка: что меняется в объёме
- **Удалить**: ISO2-цели и `ISO_SHORT`; модель и миттер `DCacheQuiesceUnit`; отдельный контроллер KEEP; `TLResetIsolation`; P23; T4; `ACK_IN_ISO`, `NO_REQ_IN_ISO`, `ISO_MUTANT_NO_ISO`.
- **Сохранить**: P9, P10, P13, P14, P18, P20–P22, P24; `LATE_HOLDB`, `STALE_QUIET`, `NO_ISO_LEAD`, `ISO_EARLY_DROP`, `NO_FE_WAIT`, `LATE_FREEZE`, `FREEZE_*`, `BUSY_GAP`; `_NO_MQ_WAIT`, `_NO_WBQ_WAIT`, `_NO_MP_WAIT`, `_NO_BLOCK` (место внесения — модель DCache); TM1–TM3.
- **Добавить**:
  - `RELEASE_REQ_LOST`; `QUIESCE_WAITS_ALL` + поток SnpOnce; Release при удержанном Probe; `ACK_IN_DRAIN`;
  - `BEU_NOT_RESET`, `BEU_INT_NOT_MASKED`; `MASK_BY_ISOLATE` (на `l2_flush_en`); гонка WFI;
  - отрицательная elaboration на 4 `require` (F5, XSTop, L3, FakeDCache).
- **Обновить**: эталоны (числа меняются — утверждает пользователь), редкие seed-ы, DESIGN ред. 3, TESTPLAN, таблицу CLAUDE.md §5, PDF, пакет.

### C.7. Вопросы пользователю

| № | Вопрос | Рекомендация |
|---|---|---|
| 1 | FULL: гейт отвечает NtoN уже в sIso, на такт раньше (меняет решение v6) | да |
| 2 | Сбросы подряд: B между ними не открывается; в KEEP Probe ждёт до конца последнего | да; прежнее окно ничего не гарантировало |
| 3 | Трасса и ошибки BEU за время опустошения теряются (маска с первого такта) | да |
| 4 | BEU сбрасывается с ядром; ECC-ошибки L2 во время сброса не записываются | да. Если причину ошибки хотят читать **после** сброса — нет, тогда BEU оставить и описать, что прошивка чистит его сама |
| 5 | `EnableCoreReset` с XSTop, TL-L3 или без DCache — ошибка elaboration вместо частичной поддержки | да |
| 6 | Разрез моста предвыборки L1 → L2 оставить (~8 строк) | да, иначе RDC-исключение |
| 7 | Частный TIMER не сбрасывать, описать | да |

### C.8. Не проверено, подтвердить при реализации
1. Идентичность RTL с помощником `gated` (S11) — I1/I2 первой проверкой после компиляции.
2. `beu.module.reset :=` поверх неявного сброса внутри встраиваемого (`shouldBeInlined`) `L2TopInlined` — elaboration обоих вариантов `debugOpts.ResetGen`.
3. Форма assert о монотонности `missIdle` — RTL-тест DCache.
4. Завершение Release при полных MSHR с удержанным Probe — вывод из чтения CoupledL2, нужен направленный тест.
5. R6(г): регистры `MbistPipeline` прочитаны (сброс в 0), иерархия цепочки в сгенерированном RTL не сверялась.
6. Число строк — оценка.

**Порядок работ после подтверждения:** DESIGN ред. 3 → Chisel → компиляция и I1/I2 → ревью → модели, формальная часть, тесты → `--quick` → `--full` → PDF и пакет.

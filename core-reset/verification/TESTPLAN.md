# План проверки сброса XSCore v6, редакция 3 (22.12.2026)

Вход: `core-reset/DESIGN.md` редакции 4. База патча — f2145ad, CoupledL2 — 88c39b9. Документ — задание исполнителю:
что удалить, что переделать, что добавить, чем проверить и в каком порядке. Код проверки пишется строго по нему; если
что-то не получается, исполнитель сообщает координатору и не меняет смысл проверки сам.

Обозначения:

- **FULL** — `CoreResetKeepL1 = false`, в моделях без define. **KEEP** — `true`, define `CFG_KEEP`. Других конфигураций нет.
- Коды состояний контроллера (числа во всех моделях, мониторах и скриптах):
  0 sIdle, 1 sQuiesce, 2 sDrain, 3 sIso, 4 sReset, 5 sRelease.
- **P** — свойства `formal/fv_boundary.sv`, **L** — `formal/fv_adapters.sv`, **S** — проверки модельного стенда, **SCEN** — его
  сценарии, **C** — классы SCEN 5 и покрытия формальной части, **K** — проверки RTL-теста DCache, **D**, **R** — его случаи,
  **T** — тест тайла, **B** — BEU, **W** — такт WFI, **Q** — Release на RTL CoupledL2, **N** — отрицательная elaboration,
  **E** — структура RTL, **I** — идентичность. Номера удалённых проверок повторно не используются.
- Мутант без префикса — `CTRL_MUTANT_*`. Один define — одна неверная деталь.

Все пути — от `core-reset/verification/`, если не сказано иное.

---

## 1. Трассировка: требование → проверка → мутант

У каждой функции есть направленная проверка и мутант. «—» в последней колонке объяснён в тексте строки.

### 1.1. Требования DESIGN 1.1

| # | Функция | Формально | Модели | RTL | Мутанты |
|---|---|---|---|---|---|
| 1 | Сброс ≥ `rstCycles` и до снятия запроса | P13, P14, P8B, C6 | S6, S7; SCEN 3, 7, 9 | D12 | `RESET_EARLY` |
| 2 | Запрос не отменяется: снятие в любом состоянии | P27, C12 | S12; SCEN 9 | D12 | `RELEASE_REQ_LOST`, `BUSY_GAP` |
| 3 | Раннее закрытие A некогерентных, с первого такта | P9 | S3; SCEN 5 | T8 | `NO_EARLY_BLOCK`; TM8 |
| 4 | Выход из sQuiesce: нет запросов A (промахи L1D и некогерентные) | P10 | S4; SCEN 5 | K2; D1–D7 | `NO_EARLY_QUIET`, `NO_MISS_WAIT` |
| 5 | B закрыт с первого такта sDrain | P18 | S5; SCEN 6 сл. 4 | D9 | `LATE_HOLDB`, `GATE_MUTANT_NO_HOLDB` |
| 6 | Решение по `quiet && idle` текущего такта | P1, P19 | S1; SCEN 6 сл. 5 | K1, K2; D8, D15 | `STALE_QUIET`, `NO_DRAIN`, `NO_L1_IDLE` |
| 7 | Флаги пустоты DCache (MissQueue, WBQ, MainPipe) | — (среда) | S1; SCEN 5 C1–C16 | K1, K2; D1–D11, D15 | `QUIESCE_MUTANT_NO_MQ_WAIT`, `_NO_WBQ_WAIT`, `_NO_MP_WAIT` |
| 8 | Изоляция ровно за такт до сброса | P21, P2, P1 | S9, S2 | K6; T5 | `NO_ISO_LEAD`, `ISO_LATE` |
| 9 | Изоляция снимается после выхода frontend из сброса | P22, P16, P20, P7 | S8, S10 | T5 | `ISO_EARLY_DROP`, `NO_FE_WAIT` |
| 10 | FULL: гейт отвечает NtoN с sIso, по одному ответу на Probe | P8N, P12, P3, P17, L6; C5, C7, C11, C13 | S13, S21; SCEN 6, 7 | K7; D9, D10 | `GATE_MUTANT_NO_ACKB`, `GATE_MUTANT_ACK_PARAM` |
| 11 | FULL: в sDrain гейт не отвечает | P12 `_take_only_isolated`, L6 | S5, S13; SCEN 6 сл. 4 | K7; D9 | `GATE_MUTANT_ACK_IN_DRAIN` |
| 12 | KEEP: Probe ждёт до конца sRelease, потом доходит до L1D | P17, P8, P3, P7; C3, C5, C11 | S14; SCEN 6, 7, 8 | K7; D9, D10 | `GATE_MUTANT_NO_ISO_B` |
| 13 | KEEP: freeze (= `isolate`): нет записи и чтения массивов | P24 | S15 | K5; D13 | `LATE_FREEZE`, `FREEZE_MUTANT_NO_READ_MASK`, `FREEZE_MUTANT_NO_SRAM_MASK` |
| 14 | KEEP: meta / error / tag переживают сброс ядра | — | S16, S20; SCEN 2, 6, 7 | K8; T6, E2 | `META_MUTANT_CORE_RESET`, `TAG_MUTANT_CORE_RESET`; TM3 |
| 15 | FULL: L1D после сброса пуста | — | S17 | K8; E2 | `NOKEEP_MUTANT_META_KEPT` |
| 16 | FULL: известные нарушения 7.2 (учёт, не ошибка) | — | S20, S21, счётчики `full.*` | K10 | — (ожидаемое расхождение) |
| 17 | `hartIsInReset` = 1 всё время `busy` | P11 | S11 | T5 | `LATE_HART_IN_RESET` |
| 18 | `core_in_reset` — только sReset | P6 | S10 | T5 | `IN_RESET_WIDE` |
| 19 | Изоляция всех шести TileLink-рёбер | P2, P15, P17; L1, L2 | S2 | K6; T1 | `GATE_MUTANT_NO_ISO_A` … `_E` |
| 20 | `quiet` гейта честен | P5, L4 | S1 | K1 | `GATE_MUTANT_ALWAYS_QUIET` |
| 21 | A режется только на границе сообщения | P4, L5 | S1, S2 (редкий) | — | `GATE_MUTANT_CUT_A` |
| 22 | Маски боковых сигналов по `busy` (таблица 6.2) | — | — | T1–T3 | TM1, TM2, TM4 |
| 23 | Свой синхронизатор у каждого источника запроса | — | — | T7 | TM9 |
| 24 | `EnableCoreReset = false` — RTL как в f2145ad | — | — | I1, I2, E3 | — (сравнение с эталоном) |

### 1.2. Исправления F1–F6

| F | Функция | Проверка | Мутант |
|---|---|---|---|
| F1 | BEU с ядром не сбрасывается: регистры переживают сброс, ложной ошибки не записано | B5–B10; T1 (`beu_errors`) | TM10 `BEU_ERR_NOT_MASKED` |
| F2 | импульс запроса в любом такте sRelease даёт новый сброс ≥ `rstCycles`; `busy` без провала | P25, P27, C10, C16; S12; SCEN 8, 9 сл. 6; D12 | `RELEASE_REQ_LOST`, `BUSY_GAP` |
| F3 | маски с первого такта `busy`, в том числе `l2_flush_en` = 1 от ядра в sQuiesce | T1, T2 | TM4 `MASK_BY_ISOLATE` |
| F4 | sQuiesce не зависит от Probe | P26, S24; SCEN 10; D14 | `QUIESCE_WAITS_ALL` |
| F4 | «B закрыт ⇒ запросов A ядра нет» | P10, S4, K2 | `NO_MISS_WAIT`, `NO_EARLY_QUIET`, `QUIESCE_MUTANT_NO_MQ_WAIT` |
| F4 | `missIdle` под блокировкой не падает | assert контроллера; S26, K12 | `QUIESCE_MUTANT_NO_BLOCK`; RTL `WIRE_NO_BLOCK` |
| F4 | Release завершается, пока Probe удержан | S27, SCEN 6 сл. 9; D16; Q1–Q5 | — (мутанта дизайна нет, раздел 9.4) |
| F5 | `require` на неподдержанные сочетания | N1–N5 | — (сама проверка отрицательная; положительный контроль) |
| F6 | sIso ровно один такт | P21, S9 | `NO_ISO_LEAD` |
| F6 | блокировка DCache до конца последовательности | P28, S18, S25; K4; T8 | `BLOCK_DROPPED_IN_ISO`; TM7 |
| F6 | assert записи массивов работает и во время сброса ядра | E2 (сброс assert-а — `keep.reset`) | — (структурно) |
| — | пробуждение такта WFI запросом и `busy` (на временной копии, 7.3) | W1–W4, E4 | WM1 `NO_BUSY_WAKE`, WM2 `NO_REQ_WAKE` |

### 1.3. Чего план не проверяет (писать в PDF)

- FULL, `AcquirePerm BtoT`: потеря записи другого харта — модели однохартовые, HN нет.
- Метастабильность и иголки на входах запроса; RDC как временной анализ. Проверяются только функциональные следствия.
- Ядро целиком (LSU, sbuffer, frontend); `SramedDataArray` (`enWPU = false` по умолчанию).
- Остаток DESIGN 8.2: предвыборка L2, начатая до сброса, и удержанный Probe в KEEP.
- Поведение HN кластера и настоящий OpenLLC.
- `WFIClockGate` на исходниках ветки: из-за ошибки upstream XSNoCTop с ним не собирается, W1–W4 идут на исправленной копии (7.3).
- Сборка без `--reset-gen` (`debugOpts.ResetGen = false`).

---

## 2. Что удаляется и почему это не ослабление

| Удаляется | Почему можно | Что проверяет вместо |
|---|---|---|
| Конфигурации `ISO2`, `CFG_KEEP+ISO2`, `f2`, `k2`; мутант `ISO_SHORT`; C14 (формальная) | параметра `isoCycles` нет, sIso всегда один такт | P21, S9 требуют ровно один такт |
| `CoreResetCtrl_keep`, миттер `ctrl_keep` | контроллер один | миттер `ctrl`; разница режимов — миттеры `gate_c_full`, `gate_c_keep` и `dcache_full`, `dcache_keep` |
| `cr_quiesce`, миттер `quiesce`, цель `quiesce` | модуля нет, флаги комбинационные | K2, K12 на RTL DCache; `QUIESCE_MUTANT_*` в модели DCache |
| `cr_iso`, миттер `iso`, L3, `ISO_MUTANT_NO_ISO`, `ISO_MUTANT_ALWAYS_QUIET` | класса нет, на icachectrl стоит гейт TL-UL | L2, L4 и `GATE_MUTANT_*`; экземпляр гейта на icachectrl в P2, P15 |
| P23, `NO_REQ_IN_ISO`, метка `+FORMALONLY` | уровня `l1.req` нет, блокировка = `busy` | P28, S18, S25, K4, `BLOCK_DROPPED_IN_ISO` — ловится и в моделировании |
| S19, K3 (нет Release после `done`) | сигнала `done` нет; Release в sDrain законен | S1, K1, K2: в точке решения Release закрыт; S27, D16: он завершается |
| `NO_ALIVE` | сигнала `alive` нет | `NO_FE_WAIT` |
| `ACK_IN_ISO` | ответ в sIso — теперь правильное поведение | `GATE_MUTANT_ACK_IN_DRAIN` |
| `NOKEEP_HOLDB` | `holdB` нет; то же нарушение вносит `GATE_MUTANT_NO_ACKB` | `GATE_MUTANT_NO_ACKB` |
| `NO_HOLD_IN_RELEASE` | закрытие B в sRelease — это сам `isolate` | `ISO_EARLY_DROP`, `GATE_MUTANT_NO_ISO_B` |
| T4 (маска `l2_tlb_req.req.valid`) | маски в дизайне нет | T2: `req.ready` и `resp.valid` к L2 = 0 |

### Мутанты, эквивалентные по построению: не вводить

| Возможный мутант | Почему эквивалентен | Вместо него |
|---|---|---|
| `coreUp` без `!coreReset` | в sRelease `coreReset` = 0 всегда | `NO_FE_WAIT` |
| `missIdle`, `idle` без маски `!isolate` | при `isolate` контроллер на них не смотрит | — (правило RDC, проверяется чтением кода) |
| `idle` без слагаемого `missIdle` | в sDrain `missIdle` уже 1 и не падает | `QUIESCE_MUTANT_NO_MQ_WAIT` |
| FULL: `isolate` убран только из зажима B | блок ответа гейта стоит ниже и закрывает B сам | `NO_ISO_B` убирает `isolate` и там, и там |

**Замороженный список ожидаемо эквивалентных становится пустым.** Был: `NO_L1_IDLE`, `NO_ALIVE` (моделирование),
`GATE_MUTANT_NO_ISO_A`, `ISO_MUTANT_ALWAYS_QUIET` (`fv_boundary`). Теперь `NO_L1_IDLE` и `GATE_MUTANT_NO_ISO_A` обязаны
ловиться (сигнал `done` и блокировка A по `isolate` их больше не дублируют), двух других нет. Метки `+EQUIV` и
`+FORMALONLY` из скриптов убрать. Немой мутант — дыра: сообщить координатору, сиды и проверки не подгонять.

---

## 3. Модели

### 3.1. `model/cr_ctl_models.sv`

**Удалить:** `cr_iso`, `cr_quiesce`, их мутанты; параметры `KEEP`, `ISO_CYCLES` у `cr_ctrl`.

**`cr_ctrl #(RST_CYCLES = 100)`** — один к одному с DESIGN 2.1.

- Входы: `clk, rst, req, miss_idle, idle, core_in_reset, early_quiet, gates_quiet`.
- Выходы: `busy, drain, isolate, core_reset` и `st[2:0]` (для мониторов).
- Регистры: `state, cnt[7:0], busy_r, iso_r, crst_r`.
- Самопроверки `$error` под `` `ifndef FORMAL `` и `` `ifndef NO_CTRL_ASSERT `` — шесть assert-ов DESIGN 2.1.

| Мутант `CTRL_MUTANT_*` | Что делает | |
|---|---|---|
| `NO_DRAIN` | sDrain → sIso без условий | есть |
| `STALE_QUIET` | решение по `gates_quiet` прошлого такта | есть |
| `NO_L1_IDLE` | sDrain не смотрит на `idle` | есть |
| `NO_FE_WAIT` | `core_up = !crst_r` | есть |
| `NO_EARLY_QUIET` | sQuiesce не смотрит на `early_quiet` | есть |
| `NO_MISS_WAIT` | sQuiesce не смотрит на `miss_idle` | **новый** |
| `QUIESCE_WAITS_ALL` | sQuiesce → sDrain по `idle && early_quiet` | **новый** |
| `RESET_EARLY` | sReset → sRelease без `!req` | есть |
| `ISO_LATE` | `iso_r` поднимается тактом позже `crst_r` | есть |
| `ISO_EARLY_DROP` | `iso_r := 0` на sReset → sRelease | есть |
| `NO_ISO_LEAD` | sDrain → sReset, `iso_r` и `crst_r` на одном фронте | есть |
| `RELEASE_REQ_LOST` | в sRelease `req` смотрится только в такте `core_up` | **новый** |
| `BUSY_GAP` | из sRelease — всегда в sIdle по `core_up`, `req` не смотрится | изменён |

**`cr_tile_wire #(KEEP)`** — новый маленький модуль: проводка XSTile (DESIGN 5.10). Без него мутантам проводки негде жить.
Входы: `clk, rst, busy, drain, isolate, core_reset`. Выходы:

| Выход | Норма | Мутант |
|---|---|---|
| `early_block` | `busy` | `NO_EARLY_BLOCK`: `drain \|\| isolate` |
| `gate_block` (l1d, icachectrl) | `drain` | `LATE_HOLDB`: `drain && drain_q` |
| `l1_block` | `busy` | `BLOCK_DROPPED_IN_ISO`: `busy && !isolate` |
| `freeze` | `KEEP && isolate` | `LATE_FREEZE`: `KEEP && isolate && isolate_q` |
| `hart_in_reset` | `busy` | `LATE_HART_IN_RESET`: `isolate` |
| `in_reset` | `core_reset` | `IN_RESET_WIDE`: `isolate` |

`fv_boundary`, `cr_tb` и `dcache_tb` берут эти сигналы только из `cr_tile_wire`. Проводку настоящего `XSTile` проверяет тест
тайла (T5, T8) — модель её не доказывает.

**`cr_gate #(BCE, ANSWER, NAME)`** — по DESIGN 3. Порты управления: `block, isolate, quiet`, плюс `ack_pend` для мониторов.
`hold_b`, `ack_b` удалить. При `ANSWER` блок ответа стоит последним:
`ib_valid = 0`, `ob_ready = isolate && !ack_pend` при `isolate || ack_pend`; при `ack_pend` — `ic_ready = 0`, `oc` = ProbeAck NtoN.

| Мутант `GATE_MUTANT_*` | Что делает |
|---|---|
| `ALWAYS_QUIET`, `CUT_A`, `ACK_PARAM`, `NO_ISO_A`, `_C`, `_D`, `_E` | как сейчас |
| `NO_ISO_B` | `isolate` убран из зажима B и из блока ответа |
| `NO_HOLDB` | `block` не закрывает B (обе конфигурации) |
| `NO_ACKB` | блок ответа отключён: гейт FULL ведёт себя как KEEP |
| `ACK_IN_DRAIN` | в блоке ответа вместо `isolate` стоит `isolate \|\| block` (**новый**, только `ANSWER`) |

### 3.2. `model/cr_dcache.sv`

- **Порты.** Вместо `quiesce_req, quiesce_done, quiesce_idle, alive` — `block, miss_idle, idle`; `freeze`, `busy_true`,
  `arr_access`, `ev_store`, `ev_miss`, `ld_try` остаются.
- **Флаги** (строки 146–154): `miss_idle = mq_empty`; `idle = mq_empty && wbq_empty && mp_empty`. Флаг ProbeQueue удалить.
  `busy_true` считать независимо от флагов, как сейчас, вместе с ProbeQueue.
- **Блокировка** — комбинационная от `block`: не принимать store, AMO, CMO и новый промах, в том числе load; `wfi` под
  `block` игнорировать. Load по попаданию и Probe идут. Свой автомат и `u_q` убрать.
- **Мутанты:** `QUIESCE_MUTANT_NO_MQ_WAIT` (`mq_empty = 1`, действует на оба выхода), `_NO_WBQ_WAIT`, `_NO_MP_WAIT` (слагаемое
  `idle`), `_NO_BLOCK` (`block` внутри модели = 0). `FREEZE_*`, `META_*`, `TAG_*`, `NOKEEP_META_KEPT` — без изменений.
- **Мусор RDC** (строки 185–203) добавить и на `miss_idle`, `idle`.
- **CBO** не моделируется: SCEN 5 C14 печатает `SKIPPED C14`; CBO проверяют формальная часть и D6.

### 3.3. `model/cr_env_models.sv`, `cr_l2`

1. **Несколько Probe.** Вместо одного `prb_v` — `NPRB = 4` записей для **разных** строк. По умолчанию выдавать по одному, как
   сейчас; вход `storm` разрешает все четыре. Один блок — не больше одной открытой Probe. Acquire и Get строки ждут
   Probe той же строки (как CoupledL2).
2. **Режим `storm`** (аналог потока SnpOnce): Probe toT / toB к строкам L1D идут без пауз, `c_ready` = 1 с вероятностью 1/8.
   Перед стартом SCEN 10 стенд заполняет в L1D не меньше 8 строк.
3. **Acquire ждёт чужой Probe.** С вероятностью 1/4 ответ на Acquire выдаётся только после ProbeAck Probe **другой** строки
   L1D (вытеснение и алиасы в CoupledL2). Так нарушение «B закрыт раньше времени» становится взаимной блокировкой и
   ловится пределом времени.
4. **Release при удержанном Probe.** Release принимать всегда, даже если Probe той же строки предложен и не взят.
   ReleaseAck — не позже `REL_MAX` = 64 тактов. После Release NtoN на этот Probe законен. Счётчик `rel_under_probe`.
5. Режим устаревшей директории (`stale`, `poison`, `fsnp_*`, `a_hold`) — без изменений.

---

## 4. Формальная часть

### 4.1. `formal/fv_boundary.sv`

**Состав.** `g0` — `cr_gate #(1, !KEEP)` (l1d); `g1` — UL ранний; `g2` — UL ранний со стороны клиента icachectrl (оставить как
есть); `g3` — `cr_gate #(0, 0)` на icachectrl вместо `cr_iso` (строка 180): вход — сторона тайла, выход — ядро, `block = gate_block`.
`cr_ctrl` + `cr_tile_wire`. Цепочка сброса (194–208) прежняя.

**Удалить:** параметр `ISO`, define `ISO2`, входы `l1_done`, `alive`, `l1_req*`, допущения A8, A10, A11, A12, cover C14.
**Входы добавить:** `miss_idle`, `l1_idle`.

Допущения среды (остальные — как в файле; каждое новое опирается на проверку RTL):

| A | Допущение | Чем подтверждено |
|---|---|---|
| A5 | окно свободы `core_free = !rst && (s_iso \|\| s_reset)`: все выходы ядра, включая `miss_idle`, `l1_idle`, произвольны | слабее реальности |
| A6 | в сбросе ядра вне окна свободы: `valid` = 0; `miss_idle`, `l1_idle` свободны | значения сброса |
| A14 | `l1_idle → miss_idle` | DESIGN 4.1 |
| A15 | `A.valid` L1D, открытый Acquire (до последнего beat-а ответа) или CBO `→ !miss_idle`. GrantAck **не** включать: он может стоять в `l1d_to_l2_buffer` при пустой MissQueue | K2 |
| A16 | `busy_q && miss_idle_q && !isolate → miss_idle` | K12, assert контроллера |
| A17 | Release на C или открытый Release `→ !l1_idle`. ProbeAck **не** включать: он может стоять в буфере | K2, D15 |
| A18 | открытый Release получает ReleaseAck независимо от B (только для cover, в prove не нужно) | Q1–Q5 |

Release в sDrain разрешён (раньше запрещал A8). Допущения не усиливать; ложная трасса — разбор с координатором.

Свойства:

| P | Изменение |
|---|---|
| P1–P5, P9, P13, P15, P17, P18 | формулы прежние; имена сигналов — из `cr_tile_wire` |
| P6 | `core_reset == s_reset && in_reset == core_reset` |
| P7, P20 | вместо `alive` — `!fe_rst` |
| P8, P8B | B закрыт только в sDrain … sRelease; граница после снятия `req` — `RST + 17` |
| P8N (FULL) | sDrain: Probe не берётся; при `isolate` берётся в том же такте, если нет `ack_pend`; ожидающий ответ всегда предложен |
| P10 | при входе в sDrain: нет открытых Get / Put некогерентных, **нет открытых Acquire и CBO L1D** |
| P11 | `hart_in_reset == busy && busy == !s_idle` |
| P12 | метка `_take_only_in_reset` → `_take_only_isolated`: гейт берёт Probe себе только при `isolate`; остальные метки прежние |
| P14 | ≥ `RST` тактов **каждого** сброса; счёт начинается заново на входе в sReset, в том числе из sRelease |
| P16 | `isolate == (s_iso \|\| s_reset \|\| s_release)`; `core_reset → isolate` |
| P19 | `isolate && !isolate_q → miss_idle_q && l1_idle_q && gq_q` (`gq_q` — `quiet` всех гейтов в такте решения) |
| P21 | `core_reset && !core_reset_q && st_q != 5 → iso_run == 1`; sIso длится ровно один такт |
| P22 | `isolate_q && !isolate → st_q == 5 && !core_in_reset_q && !req_q` |
| P24 | `freeze == (KEEP && isolate)` |
| P25 | `busy_q && !busy → st_q == 5 && !req_q && !core_in_reset_q` |
| **P26** | `st_q == 1 && miss_idle_q && early_quiet_q → s_drain`; `st_q == 1 && !(miss_idle_q && early_quiet_q) → s_quiesce` |
| **P27** | `st_q == 5 && req_q → s_reset` |
| **P28** | `l1_block == busy` |

Покрытия: C1–C9, C11–C13 — как есть (C5, C11 для FULL: в C11 ответ гейта уже в sIso). **C10** — два сброса подряд через
sRelease → sReset, `busy` не падает. **C15** — Release открыт на входе в sDrain, потом sReset. **C16** — `req` на один такт в sRelease,
потом второй сброс и sIdle. Итого f: 14 (C1, C2, C4–C13, C15, C16), k: 13 (C1–C6, C8–C12, C15, C16).

### 4.2. `formal/fv_adapters.sv`

Экземпляры: `cr_gate #(1,1)` (FULL), `cr_gate #(1,0)` (KEEP), `cr_gate #(0,0)`. Входы `block`, `isolate` свободны.

| L | Свойство |
|---|---|
| L1 | TL-C, `isolate`: к L2 `a.valid = e.valid = d.ready = 0`, `c.valid → ack_pend`, `b.ready == (ANSWER && !ack_pend)`; к ядру `b.valid = d.valid = 0`, `a/c/e.ready = 0` |
| L1b | TL-C, `block`: `b.valid` к ядру = 0; `b.ready` к L2 = 0, если нет `isolate` |
| L2 | TL-UL, `isolate`: `a.valid`, `d.ready` = 0; к ядру `d.valid`, `a.ready` = 0 |
| L4 | `quiet` → на ребре нет открытых транзакций и половин сообщений (все три) |
| L5 | A режется только на границе сообщения, пока `isolate` = 0 |
| L6 | ответ гейта: взятие только при `isolate && !ack_pend`; один в полёте; NtoN; адрес принятого Probe |

L6 не проверяет «не внутри C-сообщения ядра»: при свободном `isolate` это невыполнимо, это делает P12 в `fv_boundary`.
Мутанты (11, все обязаны упасть): `NO_ISO_A … NO_ISO_E`, `NO_HOLDB`, `ALWAYS_QUIET`, `CUT_A`, `ACK_PARAM`, `NO_ACKB`, `ACK_IN_DRAIN`.

### 4.3. `formal/run_formal.sh`

- `cfgdefs`, `run_cfg`: только `f`, `k`; ветки `f2`, `k2` и `EQUIV` удалить.
- Мутанты `fv_boundary`: общие 26 — все 13 `CTRL_MUTANT_*` из 3.1; пять проводки (`NO_EARLY_BLOCK`, `LATE_HOLDB`,
  `BLOCK_DROPPED_IN_ISO`, `LATE_HART_IN_RESET`, `IN_RESET_WIDE`); `GATE_MUTANT_ALWAYS_QUIET`, `CUT_A`, `NO_HOLDB`,
  `NO_ISO_A … NO_ISO_E`. **f = 29**: ещё `NO_ACKB`, `ACK_PARAM`, `ACK_IN_DRAIN`. **k = 27**: ещё `LATE_FREEZE`.
- Режим `adapters`: prove + 11 мутантов. `QUICK=1`: prove RST16 (f, k) + prove `adapters`.
- Движки, глубины, `PROVE_TIMEOUT` и формат строк не менять. TIMEOUT — неожиданный результат.

### 4.4. Эквивалентность: `formal/eq_chisel.sv`, `formal/run_equiv.sh`, `scripts/extract_rtl.py`

| Миттер | RTL (`rtl/`) | Сравнивается |
|---|---|---|
| `ctrl` | `CoreResetCtrl.sv` | `busy, drain, isolate, coreReset`; входы `req, missIdle, idle, coreInReset, earlyQuiet, gatesQuiet` |
| `gate_c_full` | `TLQuiesceGate_c_full.sv` | все каналы, `quiet`; поля ProbeAck гейта (opcode, param, source, address, size, corrupt) |
| `gate_c_keep` | `TLQuiesceGate_c_keep.sv` | все каналы, `quiet` |
| `gate_ul` | `TLQuiesceGate_ul.sv` | A, D, `quiet` |

- Удалить `eq_iso`, `eq_quiesce`, параметры `KEEP`, `ISO` у `eq_ctrl`, порты `io_l1_*`, `io_holdB`, `io_ackB`. `eq_gate_c` —
  параметр `ANSWER`. bmc 30 и prove — как сейчас. Итог — `failed miters: 0`, 4/4.
- `extract_rtl.py`: `cfg` (76–79), `quiesce` (81–85) удалить. Гейты искать по **именам экземпляров** harness (`g_c_full`,
  `g_c_keep`, `g_ul`), не по суффиксам `_1`, `_2`, и переименовывать модуль в имя файла.
- Из `rtl/` уходят восемь старых файлов; удаляет координатор после подтверждения пользователя (раздел 13).

---

## 5. Моделирование

### 5.1. `tb/cr_tb.sv`, `tb/cr_monitors.sv`: проверки

Стенд: `u_iso` (строка 217) → `cr_gate #(0,0)` со входом от тайла; `u_ctl` (254–258) → `cr_ctrl` + `cr_tile_wire`; `u_dc.u_q`,
`ISO` и arm-триггеры по ним (309–320) → `st`, `u_dc.miss_idle`, `u_dc.idle`.

`n_resets` считать по **входам в sReset**, а не по фронту `core_rst`: при коротком sRelease синхронизатор сброса может не
успеть снять `core_rst`. Точку сброса для S1, эталона данных и `full.*` брать по входу в sReset **из sIso**.

| S | Проверка | |
|---|---|---|
| S1 | вход в sIso и первый сброс: L2 без открытых транзакций, гейты тихие, буферы B / C пусты, `busy_true` = 0. ProbeAck самого гейта не считается | изм. |
| S2 | sIso … sRelease: между ядром и тайлом ни одного beat-а (кроме ProbeAck гейта) | = |
| S3 | после старта нет новых запросов некогерентных | = |
| S4 | на входе в sDrain нет открытых запросов A: некогерентных, Acquire L1D | изм. |
| S5 | в sDrain Probe не проходит к L1D и не берётся гейтом | изм. |
| S6, S7 | каждый сброс ≥ `RST_CYCLES`; снимается только после снятия запроса | изм. (каждый) |
| S8 | `isolate` падает только на такт после `!fe_rst` | изм. |
| S9 | `isolate` ровно один такт до сброса | изм. |
| S10 | `isolate` только в sIso … sRelease; `in_reset` только в sReset | = |
| S11 | `hart_in_reset == busy` | = |
| S12 | каждый запрос, в том числе импульс в sRelease, даёт сброс; `st_q == 5 && req_q → st == 4`; `busy` не падает между ними | изм. |
| S13 | FULL: с sIso гейт берёт Probe сразу, на каждый — ровно один NtoN; вне `isolate` не берёт | изм. |
| S14 | KEEP: гейт не отвечает; Probe доставлен после | = |
| S15–S17, S20, S21, S23 | массивы под freeze, строки KEEP, пустота FULL, данные, отчёты Probe, load | = |
| S18 | DCache не принимает store / AMO / новый промах **ни в одном такте `busy`**, включая первый, sIso и sRelease | изм. |
| S22 | Probe не ждёт дольше 200 тактов вне сброса | = |
| **S24** | `st_q == 1 && miss_idle_q && early_quiet_q → st == 2`; кроме того, sQuiesce не дольше `Q_MAX` = 2000 тактов | новая |
| **S25** | `l1_block == busy` каждый такт | новая |
| **S26** | `miss_idle` при `busy` после первого 1 держится до `isolate` | новая |
| **S27** | Release, начатый до sIso, получает ReleaseAck, пока Probe удержан | новая |

`cr_monitors.sv`: `l1_done` (177) и `dc_alive` (269, 320) → состояние контроллера и `!fe_rst`; S19 удалить.

**S1 проверяется и в такте решения** (22.12.2026): когда контроллер покидает sDrain, настоящее состояние DCache пусто уже в этом такте —
P19 в моделировании. До этого S1 смотрел только на вход в sIso: запрос в MainPipe s3 к этому такту уже уходил, и мутант `NO_L1_IDLE`
молчал в 5 прогонах из 6.

### 5.2. Сценарии

SCEN 1–4, 7 — без изменений (в SCEN 7 FULL снупы берутся гейтом с sIso).

| SCEN | Что изменить |
|---|---|
| 5 | классы C1–C13, C15, C16 прежние; триггеры, смотревшие на `u_q`, привязать к `st`. Старт в такте приёма store и промаха (первый такт `busy`) — направленно |
| 6 | случаи 0–8 прежние. Ожидания FULL: 4 — ждёт весь sDrain, взят гейтом в sIso; 6 — взят гейтом сразу в sIso; 7 — предложен в такте решения, взят в sIso. **Случай 9**: грязная строка вытеснена, Release принят L2, ReleaseAck задержан на 40 тактов, Probe **той же** строки предложен в первом такте sDrain; варианты: та же строка / другая строка |
| 8 | повторный запрос (а) в первом такте sRelease, (б) в такте `coreUp`, (в) не позже 4 тактов после sIdle, (г) запрос не снимается. (а), (б): sRelease → sReset, `busy` без провала, KEEP — удержанный Probe проходит через оба сброса |
| 9 | **случай 6 переписать:** импульс `req` ровно один такт со смещением k = 0, 1, … от начала sRelease до последнего такта; каждый k — отдельная последовательность; ожидаются два сброса ≥ `RST_CYCLES` и один подъём `busy`. Стенд печатает, сколько смещений пройдено из длины sRelease; неполный перебор — ошибка |
| **10** | поток Probe (`storm`), запрос поднимается, когда `idle` = 0 не меньше 200 тактов подряд; 5 последовательностей; обе конфигурации. Непустота: `idle` = 0 в каждом такте sQuiesce не меньше чем в 3 из 5 последовательностей, взято ≥ 20 Probe; иначе ошибка стенда |

`drop_in` (953–986), `seq_in_row` (917), `directed_probe` (713), `core_reset_on` (613) переписать под новые переходы; `drop_in` больше не
держит запрос в sRelease.

### 5.3. Регрессия: `scripts/regress.sh`

Прогоны дизайна на конфигурацию: SCEN 1–3 × 15 (45), они же `+SLOW` × 5 (15), SCEN 5 × 10, SCEN 6–10 × 5 (25) — **95**, плюс наивный SCEN 4 × 3.
Всего 190 + 6 наивных.

Мутанты, сиды 1–3 (каждый прогон обязан сообщить ошибку; `+NCA` = `+NO_CTRL_ASSERT`):

| Мутант | Конф. | SCEN | Прогонов на конф. |
|---|---|---|---|
| `GATE_MUTANT_ALWAYS_QUIET`; `+NCA` | обе | 2; 5 | 6 |
| `NO_DRAIN`; `+NCA` | обе | 2, 6; 2, 6 | 12 |
| `NO_FE_WAIT` | обе | 2 | 3 |
| `GATE_MUTANT_NO_ISO_A`, `_C`, `_E` | обе | 2 | 9 |
| `GATE_MUTANT_NO_ISO_B`, `GATE_MUTANT_NO_HOLDB` | обе | 6 | 6 |
| `ISO_LATE`, `ISO_EARLY_DROP`, `NO_ISO_LEAD` (все `+NCA`) | обе | 2 | 9 |
| `STALE_QUIET`, `LATE_HOLDB` | обе | 6 | 6 |
| `NO_EARLY_BLOCK`, `NO_EARLY_QUIET` | обе | 2, 5 | 12 |
| `RESET_EARLY` | обе | 3, 7 | 6 |
| `LATE_HART_IN_RESET`, `IN_RESET_WIDE` | обе | 1 | 6 |
| `BUSY_GAP`; `RELEASE_REQ_LOST` | обе | 8; 9 | 6 |
| `QUIESCE_WAITS_ALL` | обе | 10 | 3 |
| `NO_MISS_WAIT`, `QUIESCE_MUTANT_NO_MQ_WAIT` | обе | 5 | 6 |
| `NO_L1_IDLE` | обе | редкий: 5 сидов из `rare_seeds.txt` (объединение `_NO_WBQ_WAIT` и `_NO_MP_WAIT`) | 5 |
| `BLOCK_DROPPED_IN_ISO` | обе | 2 | 3 |
| редкие, по 5 сидов: `GATE_MUTANT_CUT_A+NCA`, `QUIESCE_MUTANT_NO_WBQ_WAIT+NCA`, `_NO_BLOCK`, `_NO_BLOCK+NCA`, `_NO_MP_WAIT`, `GATE_MUTANT_NO_HOLDB` (SCEN 2) | обе | `rare_seeds.txt` | 30 |
| `GATE_MUTANT_NO_ACKB`, `NOKEEP_MUTANT_META_KEPT` | FULL | 2, 6 | 12 |
| `GATE_MUTANT_ACK_PARAM`; `GATE_MUTANT_ACK_IN_DRAIN` | FULL | 6, 7; 6 | 9 |
| `META_MUTANT_CORE_RESET`; `+NO_FREEZE_CHECK` | KEEP | 2; 2, 6, 7 | 12 |
| `TAG_MUTANT_CORE_RESET`, `FREEZE_MUTANT_NO_SRAM_MASK`, `_NO_READ_MASK`, `LATE_FREEZE` | KEEP | 2, 6 | 24 |

Всего: FULL 128 + 21 = **149**, KEEP 128 + 36 = **164**, вместе **313**. `NO_ISO_D` в моделировании ненаблюдаем (зажимает только `ready` к
L2, когда D пуст) — его ловят P15, L1, L2.

Ветви `ISO2`, `+EQUIV`, `+FORMALONLY` удалить и из `regress_summary.py`; `clean_obj` хранит две базовые сборки: `obj`, `obj_CFG_KEEP`.

**Сиды редких мутантов.** Модели меняются, поэтому весь `rare_seeds.txt` недействителен. До регрессии — `seedsearch.sh`: список
`DEFAULT` = шесть редких мутантов, обе конфигурации, SCEN 2 и 5, сиды 1–60, по 5 ловящих. Строку `ACK_IN_ISO` убрать,
`FULL GATE_MUTANT_NO_HOLDB` добавить. Нет сидов — строка `SKIPPED`, дыра в отчёте.

### 5.4. Остальные скрипты

- `scripts/soak.sh`: нынешние 540 прогонов и SCEN 10 × сиды 11–35 = **565** на конфигурацию.
- `scripts/run.sh`: SCEN 10, убрать `ISO2`. `scripts/coverage.py`: удалить ключи `ISO2`; добавить разбор строк:

```
storm: seqs=N idle-low-seqs=N probes-in-sQuiesce=N max-sQuiesce=N
req-pulse-sRelease: offsets=N of N second-resets=N
rel-under-probe: same-line=N other-line=N
```

- Имена счётчиков, не связанных с удалённым, не менять: их читает `core-reset/doc/results.py`.

---

## 6. RTL-тест DCache

### 6.1. Harness: `elab/CoreResetDCacheHarness.scala`

- `quiesce: Flipped(L1QuiesceIO)` и `d.io.keepReset` → `d.io.l1_reset.get`. Наружу вывести `l1_reset_block` (in), `l1_reset_missIdle`,
  `l1_reset_idle` (out), в KEEP — `l1_reset_freeze` (in). `keep.reset := ResetGen(сброс тайла)` внутри harness.
- `new TLQuiesceGate("l1d", early = false, answerProbes = !keep)`; порты гейта `gate_block`, `gate_isolate`, `gate_quiet`.
- Остальное (Parameters, менеджер L2, драйверы, `params.svh`, `core_in_reset`, один JVM на цель) — без изменений.

`scripts/dcache_ports.py`, `table()`: заменить строки портов соответственно. `scripts/mem_probes.py` — без изменений.

### 6.2. Стенд

**`tb_rtl/dcache_tb.sv`:** удалить `ISO_CYC` (11–15), `core_alive` (80), K3 (231–233). Контроллер (32–62) — `CoreResetCtrl` из `rtl/`
или `cr_ctrl` (`+define+CTRL_MODEL`); в обоих случаях проводка — `cr_tile_wire`. Define `WIRE_NO_BLOCK`: порт `l1_reset_block` = 0.
Фаза `ph` (73–77) — из `busy, drain, isolate, core_reset`.

| K | Проверка |
|---|---|
| K1 | вход в sIso: гейт `quiet`, у `rtl_l2` нет открытых Acquire, Grant, Release, Probe, CBO, нет половины сообщения |
| K2 | (а) переход sQuiesce → sDrain: нет открытых Acquire и CBO, ответы на store / AMO / CBO выданы; (б) такт решения: `missIdle = idle = 1`, нет открытого Release; (в) в любом такте вне изоляции: открытый Acquire или CBO → `missIdle = 0`, открытый Release → `idle = 0` |
| K4 | весь `busy`, с первого такта: ни одного `fire` store, AMO, CMO; ни одного нового Acquire, кроме уже принятых в MissQueue |
| K5 | KEEP, `isolate`: нет обращений к массивам (зонды `mem_probes`); инициализация тегов самим `TagSRAMBank` считается отдельно |
| K6 | sIso … sRelease: ничего не пересекает гейт, кроме ProbeAck гейта в FULL |
| K7 | FULL: гейт берёт Probe с sIso до конца sRelease, один NtoN на каждый с полями Probe; в sDrain не берёт. KEEP: не берёт никогда |
| K8–K11 | содержимое L1D после, assert-ы RTL, данные, протокол — как сейчас |
| **K12** | при `busy` `missIdle` после первого 1 держится до `isolate` |

**`tb_rtl/rtl_l2.sv`:** `probe_open` → четыре записи для разных строк (случай D14); `c_stall` по команде; Release принимать и при
предложенном Probe той же строки. Очередь «Acquire и CBO строки после её Probe» сохранить.

**`tb_rtl/dcache_drv.sv`:** режимы Probe `ISO2` удалить, привязки `quiesce_done` → `missIdle`.

| D | Изменение |
|---|---|
| D1–D7, D11 | ставятся как сейчас; ожидание «`done` после …» → «sDrain не раньше …» (D11: «sIso не раньше ReleaseAck») |
| D8 | Probe в последнем такте sQuiesce: `b.valid` в такте `busy && missIdle && earlyQuiet && !drain` |
| D9 | Probe в первом такте sDrain: держится; FULL — гейт берёт его в sIso |
| D10 | Probe в sIso, sReset, sRelease: FULL — гейт отвечает; KEEP — ждёт |
| D12 | повторный запрос: импульс в один такт в первом, среднем и последнем такте sRelease; sRelease → sReset, `busy` без провала; импульс в sIdle |
| D13 | load и store предлагаются каждый такт с последнего такта sIdle до сброса |
| **D14** | поток Probe toT / toB четырёх строк, `c_ready` 1/8, запрос: sDrain на следующий такт после `missIdle && earlyQuiet`; `idle` = 0 в sQuiesce не меньше 50 тактов (непустота) |
| **D15** | Release принят WritebackQueue, `c_ready` = 0 на 60 тактов: гейт тихий, `idle` = 0, решения нет, пока не пришёл ReleaseAck |
| **D16** | как D15, но Release дошёл до L2, ReleaseAck задержан; Probe **той же** строки удержан с первого такта sDrain. Release закрывается; FULL — гейт NtoN; KEEP — L1D после сброса NtoN |
| R | смесь с повторными запросами; WFI — окно без новых операций, как сейчас |

### 6.3. Мутанты и прогоны: `scripts/run_rtl_dcache.sh`, `check.sh:214–216`

Мутанты с `CTRL_MODEL`, сиды 1–3, обе конфигурации: `NO_DRAIN` (D8), `STALE_QUIET` (D8), `LATE_HOLDB` (D9), `NO_L1_IDLE` (D15), `NO_MISS_WAIT`
(D7), `NO_ISO_LEAD` (D1), `BLOCK_DROPPED_IN_ISO` (D13), `WIRE_NO_BLOCK` (D13), `QUIESCE_WAITS_ALL` (D14), `RELEASE_REQ_LOST` (D12); KEEP ещё
`LATE_FREEZE` (D13). Итого 30 + 33 = **63**. `NO_DRAIN` на D1, D11 не запускать: там он ничего не меняет.

Дизайн: FULL и KEEP × (D1–D16 × сиды 1–3 + R × сиды 1–10) = **116**; контроль `CTRL_MODEL` без мутанта: D8, D12, D14, R, сид 1 = **8**. `CFG`
`+ISO2` и `CTRL_MOD=CoreResetCtrl_*` из скрипта убрать.

Мутант `CTRL_MODEL` меняет только define-ы контроллера и проводки. Сборка — `build/rtl_<cfg>+<mutant>`, удаляется после прогонов.

---

## 7. Тайл, BEU, такт

### 7.1. Тест тайла: `tb_rtl/tile_iso_tb.sv`, `scripts/make_stubs.py`, `tile_mutants.py`, `run_tile_iso.sh`

Устройство прежнее: RTL `XSTile`, заглушки `XSCore` и `L2Top`. Изменения заглушки ядра: порт `l1_reset` (`_block`, `_missIdle`, `_idle`,
`_keep_freeze`, `_keep_reset`); `missIdle` поднимается через 20 тактов после `block`, `idle` — ещё через 10, чтобы sQuiesce и sDrain были
длинными; боковые выходы вне `busy` и в `busy` — случайные и единицы, включая `l2_flush_en = 1` с первого такта `busy`.

| T | Проверка |
|---|---|
| T1 | (а) **с первого такта `busy`** до его конца: каждый боковой вход `L2Top` от ядра и порт тайла из таблицы DESIGN 6.2 = 0; (б) при `isolate`: `valid` / `ready` всех TL-рёбер от ядра = 0, кроме гейта l1d. Список сигналов строит скрипт из портов `XSCore`; сигнал, которого нет ни в таблице, ни в `tile_iso_allow.txt`, — ошибка |
| T2 | исключения: `resetInFrontend` в L2Top и `hartIsInReset` = 1; `l2_flush_en` в L2Top и порт тайла = 0 при 1 от ядра уже в sQuiesce; `l2_tlb_req.req.ready`, `.resp.valid` = 0; весь `toEncoder`, включая `mstatus`, = 0 |
| T3 | мост предвыборки (`addr_valid`, `addr`, `pf_source`, `l2_pf_en`) и `pfCtrlFromCore` = 0 при `busy` |
| T5 | сброс ядра — после ровно одного такта `isolate`; `isolate` падает на такт после `!resetInFrontend`; `core_in_reset` = только sReset; `core_reset_busy`, `hartIsInReset` = `busy` |
| T6 | KEEP: `keep_reset` не поднимается в последовательности, поднимается от сброса тайла; FULL: порта нет |
| T7 | каждый из `debug_reset`, `hart_reset`, `core_reset_req` **отдельно** даёт `busy` через 3–5 тактов; вместе — одну последовательность |
| **T8** | проводка: `block` ядру = `busy`; `freeze` = `isolate`; A ранних гейтов закрыт с первого такта `busy`; A l1d и icachectrl открыт в sQuiesce и закрыт в sDrain |

`tile_iso_allow.txt`: `core_in_reset$`, `l2_pmp_resp`, `l2_tlb_req_resp_bits`, `core_reset_busy$`, `bits` TL при `valid = 0`; каждая строка — со ссылкой на
DESIGN 6.2. `T2_KNOWN_ABSENT`: перечислить порты, удалённые firtool; новый отсутствующий порт — ошибка, а не пропуск.

Мутанты — текстовые патчи `XSTile.sv`. Скрипт должен понимать обе формы firtool: `~busy & x` и `busy ? 0 : x`. Патч применяется
ровно к заявленному месту; иначе `SKIPPED` — дыра в отчёте.

| TM | Патч | Ловит |
|---|---|---|
| TM1 `PF_MASK_LATE` | маска моста предвыборки по `isolate` | T3 |
| TM2 `NO_SIDEBAND_ISO` | `cpu_halt` без маски | T1 |
| TM3 `KEEP_RESET_WITH_CORE` (KEEP) | `keep_reset` от сброса ядра | T6 |
| TM4 `MASK_BY_ISOLATE` | все маски боковых сигналов по `isolate`: в `XSTile` заменить `busy` контроллера на `isolate` везде, кроме экземпляра контроллера, гейтов, `block` | T1, T2 |
| TM7 `BLOCK_WIRE_BY_DRAIN` | `l1_reset_block` от `drain` | T8 |
| TM8 `EARLY_WIRE_BY_DRAIN` | `block` гейта `gate_ptw` от `drain` | T8 |
| TM9 `SYNC_SHARED` | вход синхронизатора `hart_reset` привязан к 0 | T7 |

TM1, TM2, TM4, TM7–TM9 — FULL и KEEP, TM3 — KEEP: 13 прогонов.

### 7.2. BEU: `tb_rtl/beu_tb.sv`, `scripts/run_beu.sh` (новые)

RTL `XSTile` с настоящим `L2Top`; заглушки — `XSCore` и модуль CoupledL2 (`make_stubs.py`: параметр `--cut XSCore,<модуль L2>`; имя модуля L2
скрипт берёт из экземпляра `l2cache` в `L2Top.sv`). Заглушка L2 — все выходы 0, `ready` = 1; выход ошибки ECC (`io.error`) ведёт стенд.

Заглушка ядра пишет и читает регистры BEU через `d_mmio` (TL-UL, 8 байт, база `0x38010000`: cause `0x00`, value `0x08`, enable `0x10`, plic `0x18`,
accrued `0x20`, local `0x28`). У `value` нет сброса: сверять его только после записанной ошибки.

| B | Проверка |
|---|---|
| B0 | контроль стенда: plic и local включены, ошибка `beu_errors.dcache` → cause и value записаны, NMI ядра = 1 и прерывание PLIC на выходе тайла = 1 |
| B5 | после B0 — запрос; после `busy` = 0 все шесть регистров прежние |
| B6 | BEU чист, все разрешения включены; ядро держит `beu_errors.{icache,dcache,uncache}.valid` = 1 с первого такта `busy` и случайно меняет их при асинхронном сбросе: accrued = 0, cause = 0, NMI = PLIC = 0 до конца `busy` |
| B7 | после B0 NMI ядра и прерывание PLIC = 1 в каждом такте `busy`: прерывания BEU не маскируются (DESIGN 8.1) |
| B8 | порядок прошивки после сброса: чтение cause и value, очистка accrued и cause → обе линии = 0; следующая ошибка снова записана |
| B9 | сброс тайла чистит cause, accrued, plic, local |
| B10 | ошибка ECC от L2 во время `busy` записана |

Мутант — патч `XSTile.sv`: TM10 `BEU_ERR_NOT_MASKED` (маска снята с `beu_errors.dcache`), ловит B6. FULL и KEEP, по 2 сида: 4 прогона дизайна,
4 мутанта.

Прогон `full_norg` (без `--reset-gen`) убран: он был нужен только для сброса BEU от ядра.

### 7.3. Пробуждение такта: `tb_rtl/wfi_wake_tb.sv`, `scripts/run_wfi_wake.sh` (новые)

RTL — настоящий `XSTop.sv` (XSNoCTop) и его зависимости, модуль `XSTileWrap` заменён заглушкой. Обычный RTL `full` не годится: логика
пробуждения строится только с `WFIClockGate: true`, а с ним XSNoCTop не собирается и без сброса ядра (ошибка upstream: `msip_mux` и
`mtip_mux` читают `out` внутреннего узла XSTileWrap). Поэтому **`full` и `keep` собираются без `WFIClockGate`**, а для W — отдельная сборка на
временной копии. В `src/` ветки правка не вносится (решение пользователя 22.12.2026).

Порядок (`run_wfi_wake.sh`):

1. Копия — `git worktree` от HEAD в scratchpad, подмодули — ссылками, как в `make_ident_ref.sh reference`.
2. В копии `src/main/scala/top/XSNoCTop.scala`, ветви `case false` у `msip_mux` и `mtip_mux`, ровно две строки (иначе — остановка):

   ```scala
   // was: core_with_l2.clintIntNode.get.out.head._1(0)
   wrapper.asInstanceOf[L].clintIntNode.get.out.head._1(0)
   // was: core_with_l2.clintIntNode.get.out.head._1(1)
   wrapper.asInstanceOf[L].clintIntNode.get.out.head._1(1)
   ```

   Это узел самого XSNoCTop (`IntSourceNode` в `HasXSTile`), те же провода `clint_0_0` и `clint_0_1`. Ветви `case true` (`UsePrivateClint`)
   не трогать: по умолчанию не строятся. Неподключённый `intSrc` в копии не исправлять: W1–W4 от него не зависят.
3. Сборка: `CONFIG=XSNoCTopMinimalConfig`, `elab/wfi_copy.yml` (`EnableCoreReset: true`, `WFIClockGate: true`), Chisel и firtool — отдельными процессами.
   Логика такта в XSNoCTop от размера ядра и L2 не зависит. Не собирается — `XSNoCTopConfig` (пик около 8,5 ГБ).
4. Взять `XSTop.sv` и зависимости без поддерева `XSTileWrap` в `build/wfi/rtl`, проверить E4, удалить копию.

Заглушка `XSTileWrap` работает **на такте, который дал XSNoCTop**: `CoreResetCtrl` из `rtl/`, синхронизаторы запроса (3), простой ответчик
`missIdle` / `idle` / `coreInReset` с задержками; `cpu_halt` = регистр от `halt && !busy`, как в L2Top; выходы `core_reset_busy`, `core_in_reset`.

| W | Проверка |
|---|---|
| W0 | контроль: `halt` = 1, снупов нет — такт тайла остановлен; `flitpend` будит. Отдельной строкой, без влияния на PASS: будят ли `clint_0_0`, `clint_0_1`, `debug`, `nmi` — ожидается «нет» (вторая ошибка upstream: `intSrc` не подключён, DESIGN 5.14) |
| W1 | такт остановлен, запрос держится до `busy`: такт пошёл не позже 16 тактов, последовательность дошла до конца. Отдельно для `debug_reset`, `hartResetReq`, `core_reset_req` |
| W2 | запрос снят в первом такте `busy`, `halt` = 1 и остаётся в синхронизаторе: такт не остановлен ни разу до `busy` = 0 |
| W3 | то же, снятие запроса в каждом из 8 тактов после подъёма `busy`; `halt` = 1 до и после |
| W4 | после последовательности и нового `halt` такт снова останавливается |

Мутанты: WM1 `NO_BUSY_WAKE` — `core_reset_busy` на вход логики пробуждения = 0 (заглушка отдаёт стенду настоящий `busy` отдельным
XMR); WM2 `NO_REQ_WAKE` — патч `XSTop.sv`: три запроса не будят. WM1 ловят W2, W3; WM2 — W1. Не сошёлся патч — `SKIPPED`, дыра.

---

## 8. Структура, идентичность, отрицательная elaboration

### 8.1. `elab/CoreResetElabHarness.scala`

Цели: `ctrl` (`new CoreResetCtrl()`), `gates`, `dcache_full`, `dcache_keep`, `ident_dcache`. Удалить `ctrl_full`, `ctrl_keep`, `ctrl_*_iso2`, `quiesce`.
`CoreResetGatesHarness`: экземпляры с `suggestName` — `g_c_full` (`"l1d"`, `early = false`, `answerProbes = true`), `g_c_keep` (то же, `false`),
`g_ul` (`"l1i"`, `early = true`). Порты `block`, `isolate`, `quiet` у каждого.

### 8.2. `scripts/elab_struct.py`

- **E1** (full, keep): один `CoreResetCtrl`; шесть экземпляров `gate_l1d`, `gate_l1i`, `gate_ptw`, `gate_i_mmio`, `gate_icachectrl`, `gate_d_mmio`; порты запроса;
  нет `TLResetIsolation`, `DCacheQuiesceUnit`.
- **E2**: KEEP — `reset` у meta, error, tag от `l1_reset_keep_reset`, у `bankedDataArray` — сброс DCache. FULL — порта нет, все массивы
  на сбросе DCache. Assert записи под freeze искать в RTL цели `dcache_keep` (в XSNoCTop его нет: сборка идёт с `--remove-assert`):
  его условие содержит `keep_reset`, а не сброс DCache.
- **E3** (`EnableCoreReset = false`): нет `CoreReset|QuiesceGate|l1_reset|core_reset_req|core_in_reset`. Сейчас шаблоны ищут старые имена.
- **E4** (RTL копии из 7.3): `debug_reset`, `hartResetReq`, `core_reset_req` и `core_reset_busy` входят каждый в свой синхронизатор логики пробуждения.
- **I1**, **I2** — способ прежний, эталон снимается заново с f2145ad: `elab/ident_ref_f2145ad.txt` (`make_ident_ref.sh reference`, `REF_COMMIT=f2145ad`).
  Числа 7b16188 (1728 файлов, `7a5892bfec7d`; DCache `3ba400278e75`) к новой базе не применять. Расхождение с новым эталоном — ошибка
  дизайна или сборки, эталон не трогать.

### 8.3. Отрицательная elaboration: `elab/CoreResetNegElab.scala`, `scripts/run_neg_elab.sh` (новые)

`object CoreResetNegElab extends App`: аргумент — имя случая; строит `LazyModule(...)` **без** `.module`, ловит `IllegalArgumentException`
(и вложенную причину), печатает `NEG <case>: REJECTED <текст>` или `NEG <case>: ACCEPTED`. Каждый случай — отдельный процесс JVM.

| N | Что строится | Ожидаемый текст содержит |
|---|---|---|
| N1 | `XSNoCTop`, `CoreResetKeepL1 = true`, `EnableCoreReset = false` | `CoreResetKeepL1 has no effect without EnableCoreReset` |
| N2 | `XSTop`, `KunminghuV2Config`, `EnableCoreReset = true` | `EnableCoreReset is supported by XSNoCTop only` |
| N3 | `XSTile`, `L3CacheParamsOpt` задан (`DefaultConfig`), `EnableCoreReset = true` | `L1 prefetch to a TileLink L3 is not supported` |
| N4 | `XSTile`, `XSNoCTopConfig` с `dcacheParametersOpt = None`, `EnableCoreReset = true` | `EnableCoreReset needs L2 and a real DCache` |
| N5 | `XSTile`, `XSNoCTopConfig` с `L2CacheParamsOpt = None`, `EnableCoreReset = true` | `EnableCoreReset needs L2 and a real DCache` |

Скрипт сверяет текст: отказ с другим сообщением — FAIL. Положительный контроль: те же четыре построения с `EnableCoreReset = false`
(и `CoreResetKeepL1 = false`) — `ACCEPTED`. N4 не строится и без сброса ядра
(22.12.2026: `require(cfg.nMissEntries < cfg.nReleaseEntries)`, `DCacheWrapper.scala:122`, upstream), поэтому до `require` в XSTile дело
не доходит; ожидается отказ контроля и отрицательного случая на этой строке. Сам `require` XSTile проверяет N5.

---

## 9. Release при удержанном Probe на RTL CoupledL2 (`cl2_release`)

### 9.1. Решение

Делать **на RTL**, отдельным шагом `--full`. От этого свойства зависит, что sDrain кончается (DESIGN 2.2): B уже закрыт, а Release
ещё может стартовать. Модель L2 написана нами и доказать его не может.

Чтение кода говорит «да»: Release не занимает MSHR (`tl2chi/MSHRCtl.scala:163`, `blockC_s1 = false`), у C приоритет над A и B
(`RequestArb.scala`, `sinkValids`), задержать его могут только конфликт по набору в s2 / s3 и `GrantBuffer` на канале D. Тест это
подтверждает.

Цена: L2 с одним банком без предвыборки — это около 5–10 % RTL тайла. Оценка: elaboration 3–4 мин, Verilator 3–5 мин и до 3 ГБ,
прогоны 5–10 мин. Основная работа — ответчик CHI, около 350 строк SV. Это оценки, не замеры.

### 9.2. Стенд

**`elab/CoreResetCL2Harness.scala`**, цель `cl2_release`: `TL2CHICoupledL2`, `ways = 4`, `sets = 32`, `mshrs = 16`, `prefetch = Nil`, один банк, `channelBytes` 32,
`sam`, ECC и `CHIIssue` — как в `XSNoCTopConfig`; `CHIQoSKey` (новый в 88c39b9) — по умолчанию, 14. Образец подключения — `coupledL2/src/test/scala/chi/TestTop.scala` (`TestTop_CHIL2`); его код не
менять. Один TL-C клиент (64 source) и один TL-UL, выведенные наружу `makeIOs`. Сторона CHI — через `openLLC.RNLinkMonitor`
(`openLLC/src/main/scala/openLLC/chi/LinkLayer.scala:58`): он берёт на себя линк и кредиты и даёт стенду каналы valid / ready. Если он не собирается вне
OpenLLC (ключ `OpenLLCParamKey`), сообщить; писать свой линк — только после согласования.

**`tb_rtl/cl2_tb.sv`**: клиент (Acquire NtoT, GrantAck, Release(Data), ProbeAck(Data), управляемый `b_ready`) и HN: ReadUnique / ReadNotSharedDirty →
CompData, MakeUnique → Comp, WriteBackFull / WriteCleanFull / Evict → CompDBIDResp / Comp и приём данных, выдача SnpUnique, SnpOnce, SnpShared;
данные по строкам с эталоном.

### 9.3. Случаи

Общая проверка: ReleaseAck не позже **500** тактов после последнего beat-а Release, пока `b_ready` = 0; потом `b_ready` = 1, Probe получает
ответ, снуп завершается с последними данными, assert-ы CoupledL2 молчат.

| Q | Случай |
|---|---|
| Q1 | SnpUnique к строке X (L1D держит T, грязная); Probe удержан; ReleaseData TtoN **той же** X |
| Q2 | Probe X удержан; ReleaseData **другой** строки того же набора |
| Q3 | удержаны Probe разных наборов, пока все доступные снупам и Acquire MSHR не заняты; ReleaseData строки под Probe и строки без Probe |
| Q4 | Probe вытеснения: Acquire новой строки в полный набор, жертва — строка L1D, Probe удержан; ReleaseData жертвы |
| Q5 | случайная смесь Q1–Q4 с задержками CHI, 20 сидов |

Q3 проверяет непустоту: счётчик занятых MSHR по сигналам `status_valid` (путь ищет скрипт); меньше 15 — ошибка стенда. Чувствительность:
`+define+FAULT_HOLD_C` — прослойка держит `c_ready` = 0, пока Probe предложен и не взят; Q1–Q4 обязаны упасть.

### 9.4. Чего это не закрывает

Мутанта дизайна нет: свойство принадлежит чужому коду, `FAULT_HOLD_C` проверяет стенд. Конфигурация уменьшенная (4 × 32, один банк),
предвыборка выключена. Это записать в PDF.

**Критерий остановки.** Если после двух рабочих подходов ответчик CHI не проходит простую последовательность Acquire → Release →
Snoop, исполнитель останавливается и сообщает. Запасной уровень — S27, SCEN 6 сл. 9 и D16 (со стороны DCache и модели L2). Тогда в
отчёт и PDF идёт запись: «завершение Release при удержанном Probe в CoupledL2 подтверждено только чтением кода; остаток риска —
последовательность не завершится, ядро не сбросится, сработает сторожевой таймер кластера».

---

## 10. `check.sh`

**Прогон кусками** (`check.sh --units`, `scripts/run_units.sh`): тот же состав, что у `--full`, 52 куска, таблица — `scripts/units.sh`. Результат
готового куска — `results_parts/<кусок>.txt` со статусом, HEAD и хешем исходников; скрипт сам его коммитит и пушит. Повтор команды пропускает
готовые куски, кусок с другим хешем считает заново, FAIL не считается готовым. `--status`, `--max-minutes N`, `--only a,b`, `--assemble`
(собирает `results_*.txt`, только если готовы все куски на одних исходниках).

### 10.1. `--quick`

| Шаг | Что | Время |
|---|---|---|
| `compile` | `mill xiangshan.compile` | 5 мин |
| `elab_modules` | `ctrl`, `gates`, `dcache_full`, `dcache_keep`, `ident_dcache`; `rtl/` = закоммиченному | 5 мин |
| `neg_elab` | N1–N5 и контроль | 5 мин |
| `ident_modules` | I1 | 2 мин |
| `smoke` | SCEN 1 2 3 5 6 7 8 9 10, сид 1, FULL и KEEP — 18 прогонов | 4 мин |
| `formal_quick` | prove RST16 f, k; `adapters` | 1 мин |
| `rtl_dcache_smoke` | FULL, D1–D16, сид 1 | 11 мин |

Около **33 мин**. Основа: замеры прошлой редакции (5, 6, 2, 3, 1, 10 мин); `neg_elab` — оценка по времени построения графа diplomacy.

### 10.2. `--full`

Порядок — сверху вниз; quick-шаги первыми.

| Шаг | Что | Время | Ресурсы |
|---|---|---|---|
| quick | 10.1 | 0,6 ч | |
| `formal` | `f` ‖ `k`, затем `adapters` | 2 ч | 2 CPU, < 2 ГБ |
| `equiv` | 4 миттера | 6 мин | |
| `rtl_dcache` | раздел 6.3 | 1 ч | сборки по очереди |
| `cl2_release` | Q1–Q5, `FAULT_HOLD_C` | 20 мин | до 3 ГБ (оценка) |
| `regress` | раздел 5.3, 196 + 313 прогонов | 1,6 ч | 1 CPU |
| `soak` | FULL ‖ KEEP, по 565 | 1,6 ч | 2 CPU |
| `elab_noc` | off, full, keep строго по очереди, без `WFIClockGate`; I2, E1–E3 | 45 мин | пик 13,7 ГБ, **одна** задача на машине |
| `tile_iso` | T1–T8, TM1–TM4, TM7–TM9 | 25 мин | |
| `beu` | B0, B5–B10, TM10 | 10 мин | |
| `wfi_wake` | копия, её сборка, E4; W0–W4, WM1, WM2 | 35 мин | до 8,5 ГБ, **одна** задача на машине; копия ~2 ГБ на диске |

Около **9 ч** подряд. Основа: замеры прошлого полного прогона (XSNoCTop 12 мин на конфигурацию) и оценки нового; шаги без замера —
`cl2_release`, `beu`, `wfi_wake`, `neg_elab`. После первого прогона исполнитель пишет измеренное время в комментарии `check.sh`.

Имена шагов и опции (`--skip-elab-noc`, `--skip-rtl`, `--write-results`, `--dirty`) сохранить. `--skip-elab-noc` пропускает и `tile_iso`, `beu`, `wfi_wake`: первым двум
нужен свежий RTL, последний сам собирает XSNoCTop. `--skip-rtl` пропускает `rtl_dcache*`, `cl2_release`, `tile_iso`, `beu`, `wfi_wake`.

### 10.3. Диск и память

- Хранятся базовые сборки: `obj`, `obj_CFG_KEEP`, `rtl_FULL`, `rtl_KEEP`. Сборка каждого мутанта удаляется **сразу после его прогонов**, в
  `regress.sh`, `seedsearch.sh`, `run_rtl_dcache.sh`, `run_tile_iso.sh`, `run_beu.sh`, `run_wfi_wake.sh`, `run_cl2.sh`.
- `XSTop.fir`, `*.fir` целей и выходы elaboration `off` удалять после сравнения манифестов.
- Перед `elab_noc`, `regress` и `soak` — проверка: свободно не меньше 10 ГБ, иначе шаг не начинается и печатает причину.
- Одну конфигурацию Verilator не собирать из двух процессов. `elab_noc` — ни с чем параллельно.

### 10.4. Файлы результатов

Прежние имена и форматы (их читает `core-reset/doc/results.py`); убираются строки `ISO2`, `+EQUIV`, `+FORMALONLY`. Новые: `results_neg_elab.txt`, `results_beu.txt`,
`results_wfi_wake.txt`, `results_cl2.txt`. Строка прогона — `<TEST> CFG=<..> CASE=<..> SEED=<..> [MUTANT=<..>] : RESULT: PASS|FAIL <причина>`, итог —
`<test>: runs=N pass=N fail=N mutant-runs=M caught=M skipped=K`. `skipped > 0` — шаг не PASS, а `HOLES`.

---

## 11. Эталонные числа

Меняются (новые утверждает пользователь после первого полного прогона):

| Величина | Было | Ожидается |
|---|---|---|
| формально, мутанты f / k | 27 / 25, `f2` / `k2` по 2, EQUIV 2 | 29 / 27, `f2` / `k2` нет, EQUIV 0 |
| формально, покрытия f / k | 12 / 11, C14 (iso2) | 14 / 13 |
| `adapters` | 10 | 11 |
| эквивалентность | 8/8 | 4/4 |
| регрессия, дизайн / наивный | 198 / 6 | 190 / 6 |
| регрессия, мутанты (FULL + KEEP) | 282, EQUIV 18, FORMALONLY 12 | 313 (149 + 164), 0, 0 |
| soak | 540 × 2 | 565 × 2 |
| RTL DCache, дизайн и контроль / мутанты | 132 / 48 | 124 / 63 |
| тайл, мутанты | 5 прогонов | 13 прогонов |
| `beu`: дизайн / мутанты | — | 4 / 4 |
| `wfi_wake`, `cl2_release`, `neg_elab` | — | 0 неожиданных |
| XSNoCTop, число файлов full / keep | 1735 | измерить (меняются модули и ключи YAML) |

Редакция 3 меняет к редакции 2 (старое → новое):

| Величина | Редакция 2 | Редакция 3 | Почему |
|---|---|---|---|
| `beu`, мутанты: видов / прогонов | 3 (TM5, TM6a, TM6b) / 12 | 1 (TM10) / 4 | BEU с ядром не сбрасывается |
| `beu`, проверок | 5 (B0–B4) | 7 (B0, B5–B10) | то же |
| полных сборок XSNoCTop | 4 (с `full_norg`) | 3 + копия для W | `full_norg` не нужен; `WFIClockGate` не собирается |
| идентичность XSNoCTop, DCache | `7a5892bfec7d` (1728 файлов), `3ba400278e75` | измерить на f2145ad | новая база |
| число файлов full / keep | измерить | измерить на f2145ad | новая база, `L2Top` как в upstream |

Числа модельной, формальной части и RTL-теста DCache от BEU и базы не зависят и остаются. Не меняется и требование: PASS всех prove, дизайн
без сброса ядра совпадает с эталоном своей базы. Уже получено на моделях этого дизайна (22.12.2026): `f` — prove 100 и 16 PASS, покрытия 14, мутанты
29/29; `adapters` — PASS, 11/11.

Как фиксировать: (1) полный прогон `--full --write-results` на закоммиченном и запушенном состоянии; (2) исполнитель сверяет числа с
колонкой «ожидается» и по каждому расхождению пишет причину; (3) координатор показывает таблицу пользователю; (4) после «да»
числа вносятся сюда вместо «ожидается» с датой и хешем. Число «ожидается» под результат не подгонять.

| Величина | FULL | KEEP | Дата, коммит |
|---|---|---|---|
| формально: prove, покрытия, мутанты | | | |
| `adapters`, эквивалентность | | | |
| регрессия: дизайн, мутанты | | | |
| soak | | | |
| RTL DCache: дизайн, мутанты | | | |
| тайл, `beu`, `wfi_wake`, `cl2_release`, `neg_elab` | | | |
| идентичность | | | |

---

## 12. Порядок работ исполнителя

На каждом этапе: код → синтаксическая проверка → дифф смотрит координатор, коммитит, пушит → тот же исполнитель запускает прогоны.
Исполнитель не коммитит, не пушит, не трогает `src/`, кроме временной копии `elab/*.scala`, которую убирает за собой.

| Этап | Что пишет | Синтаксис | Готово, когда |
|---|---|---|---|
| 1 | 3.1: `cr_ctl_models.sv` | `verilator --lint-only` без define и с каждым мутантом; `yosys read -formal -sv` | lint чист, у каждого define есть отличие от нормы |
| 2 | 8.1, 4.4: цели elaboration, `extract_rtl.py`, `eq_chisel.sv`, `run_equiv.sh` | `mill xiangshan.compile`; `yosys read` миттеров | 4/4 миттера PASS. Дальше модели считаются равными RTL |
| 3 | 4.1–4.3: `fv_boundary.sv`, `fv_adapters.sv`, `run_formal.sh` | `yosys prep -top`, f / k / adapters | prove PASS, покрытия достигнуты, 29 / 27 / 11 мутантов упали |
| 4 | 3.2, 3.3, 5.1, 5.2: модели DCache и L2, стенд, мониторы | `verilator --lint-only`, FULL и KEEP | smoke 18/18; SCEN 9 сл. 6 — полный перебор; SCEN 10 непустой |
| 5 | 5.3, 5.4: скрипты регрессии | `bash -n`, `py_compile` | `seedsearch` → коммит сидов → регрессия 196 и 313 |
| 6 | 6: harness DCache, стенд, порты | elaboration `dcache_*`; `--lint-only` | 124 PASS, 63 пойманы; A15–A17 подтверждены K2, K12 |
| 7 | 8.2, 8.3: E1–E3, `CoreResetNegElab`, YAML | `py_compile`, компиляция | N1–N5 и контроль; новый эталон f2145ad; `elab_noc` off / full / keep, IDENTICAL |
| 8 | 7.1: тест тайла | `--lint-only` на RTL этапа 7 | T1–T8, 13 мутантов пойманы, `SKIPPED` = 0 |
| 9 | 7.2, 7.3: `beu`, `wfi_wake` | `--lint-only` | B0, B5–B10; копия собрана и удалена, E4, W0–W4; мутанты пойманы |
| 10 | 9: `cl2_release` | elaboration, `--lint-only` | Q1–Q5, `FAULT_HOLD_C` падает; или остановка по 9.4 |
| 11 | 10: `check.sh`, `doc/results.py` под новые файлы | `bash -n`, `py_compile` | `--quick`, затем `--full --write-results` |

Этапы 1–5 и 7 друг друга не ждут, кроме явных стрелок: 3, 4, 6 — после 1; 8, 9 — после 7. Этап 10 независим и не держит остальные.

### Правила для исполнителя

- Упавшую проверку сначала разобрать: ошибка стенда — исправить и описать («что нашла проверка»); подозрение на дизайн —
  остановиться и сообщить с трассой.
- Проверку не ослаблять, допущение не усиливать, сиды под мутант не подбирать (кроме редких, через `seedsearch.sh`).
- Числа из раздела 11 и текст ожидаемых сообщений брать отсюда, а не из результата.
- Если firtool убрал или переименовал сигнал, менять поиск в скрипте; отсутствие сигнала само по себе — не PASS.

---

## 13. Файлы

| Файл | Действие |
|---|---|
| `model/cr_ctl_models.sv`, `cr_dcache.sv`, `cr_env_models.sv` | переделать (3) |
| `tb/cr_tb.sv`, `tb/cr_monitors.sv` | переделать (5.1, 5.2) |
| `formal/fv_boundary.sv`, `fv_adapters.sv`, `eq_chisel.sv`, `run_formal.sh`, `run_equiv.sh` | переделать (4) |
| `elab/CoreResetElabHarness.scala`, `CoreResetDCacheHarness.scala` | переделать (8.1, 6.1) |
| `elab/xsnoctop_full.yml` | `EnablePowerDown: true` (уже есть; без него нет порта `l2_flush_en` для T2), `WFIClockGate` **не** добавлять (7.3) |
| `elab/wfi_copy.yml` | новый (7.3) |
| `elab/ident_ref_f2145ad.txt` | новый (8.2); `ident_ref_7b16188.txt` после этого не нужен |
| `elab/CoreResetIdentElab.scala` | не трогать |
| `elab/xsnoctop_keep.yml` | добавлено `EnablePowerDown: true`: без него в KEEP нет порта `l2_flush_en`, и часть T2 не выполнялась |
| `elab/CoreResetNegElab.scala`, `CoreResetCL2Harness.scala` | новые (8.3, 9.2) |
| `tb_rtl/dcache_tb.sv`, `dcache_drv.sv`, `rtl_l2.sv` | переделать (6.2) |
| `tb_rtl/tile_iso_tb.sv`, `tile_iso_allow.txt` | переделать (7.1) |
| `tb_rtl/beu_tb.sv`, `wfi_wake_tb.sv`, `cl2_tb.sv` | новые |
| `scripts/extract_rtl.py`, `dcache_ports.py`, `elab_struct.py`, `make_stubs.py`, `tile_mutants.py`, `run_tile_iso.sh`, `run_rtl_dcache.sh`, `regress.sh`, `regress_summary.py`, `seedsearch.sh`, `soak.sh`, `run.sh`, `coverage.py` | переделать |
| `scripts/rare_seeds.txt` | создать заново `seedsearch.sh` |
| `scripts/run_neg_elab.sh`, `run_beu.sh`, `run_wfi_wake.sh`, `run_cl2.sh` | новые |
| `scripts/env.sh`, `mill_retry.sh`, `rtl_normalize.py`, `mem_probes.py` | не трогать |
| `scripts/make_ident_ref.sh` | база f2145ad: `REF_COMMIT`, имя эталона, каталог worktree |
| `check.sh` | переделать (10); 7b16188 → f2145ad |
| `rtl/CoreResetCtrl_{full,keep,full_iso2,keep_iso2}.sv`, `DCacheQuiesceUnit.sv`, `TLResetIsolation.sv`, `TLQuiesceGate.sv`, `TLQuiesceGate_1.sv` | удалить; на их месте 4 файла из 4.4 |
| `TESTPLAN_deviations.md` | удалить: содержание вошло сюда |
| `results_*`, `coverage_*.json`, `regress_summary.txt` | относятся к прошлой редакции дизайна; заменяет этап 11 |

Удаление файлов — координатор, после подтверждения пользователя. Таблицу «функция — проверка — мутант» в `CLAUDE.md` §5 координатор
берёт из раздела 1.

---

## 14. Риски

| Риск | Что делать |
|---|---|
| `WFIClockGate: true` не собирается (ошибка upstream, есть и без сброса ядра) | в `full` / `keep` не включать; W — на временной копии (7.3). В PDF — красная врезка |
| копия не собирается и с правкой | текст ошибки — координатору; других правок в копию не вносить. Не вышло — W1–W4 дыра в отчёте |
| `fv_boundary` сходится дольше: Release в sDrain, четыре гейта | `PROVE_TIMEOUT`; сообщить, свойства не ослаблять |
| A15 или A17 неверны на RTL (K2 падает) | допущение ослабить, доказать снова; не проходит — вопрос к дизайну |
| assert о `missIdle` сработал на RTL | незаблокированный путь в MissQueue; DESIGN 11, сообщить |
| патчи TM / WM не нашли место после смены firtool | `SKIPPED` = дыра; менять поиск в скрипте |
| BEU недоступен через `d_mmio` в заглушённом L2Top | трасса до `mmio_xbar`; регистры читать по XMR, прерывания — по портам |
| ответчик CHI дорог | критерий остановки 9.4 |
| память при `elab_noc` (пик 13,7 из 15 ГБ) | только в одиночку; Chisel и firtool — отдельными процессами, как сейчас |

"""Sections 2 (files, concepts), 3 (sequence) and 4 (gate, DCache)."""
from reportlab.platypus import PageBreak, Spacer

from pdflib import H, P, bullets, table, box, cap, BASE
import diagrams

P_ = 'src/main/scala/'
FILES = {
    'system/SoC.scala': 'параметры `EnableCoreReset`, `CoreResetKeepL1` и проверка их сочетания',
    'top/YamlParser.scala': 'те же ключи YAML',
    'top/Top.scala': '`require`: с XSTop не поддержано',
    'top/XSNoCTop.scala': 'порты; пробуждение остановленного такта запросом и `busy`',
    'xiangshan/CoreReset.scala': 'новый: `L1ResetIO`, `TLQuiesceGate`, `CoreResetCtrl`',
    'xiangshan/XSTile.scala': 'гейты на рёбрах, контроллер, сброс XSCore, маски выходов ядра, порты',
    'xiangshan/XSTileWrap.scala': 'порты; `hartResetReq` сбрасывает только XSCore',
    'xiangshan/XSCore.scala': 'провод `l1_reset` к MemBlock',
    'xiangshan/mem/MemBlock.scala': 'провод `l1_reset` к DCache',
    'xiangshan/cache/dcache/DCacheWrapper.scala': 'порт `l1_reset`: блокировка, флаги пустоты, KEEP-сброс массивов и freeze',
    'xiangshan/cache/dcache/mainpipe/MainPipe.scala': 'выход `busy` (s1–s3 не пусты)',
    'xiangshan/cache/dcache/mainpipe/MissQueue.scala': 'выход `empty` (нет промахов и CMO)',
    'xiangshan/cache/dcache/mainpipe/WritebackQueue.scala': 'выход `empty` (нет Release и ProbeAck)',
}


def section2(C):
    s = [PageBreak()]
    s.append(H(1, '2. Где изменения и понятия'))
    s.append(H(2, '2.1. Файлы патча'))
    rows = [['Файл (от `src/main/scala/`)', 'Строки', 'Что меняется']]
    for f, a, d in C.stat:
        short = f[len(P_):] if f.startswith(P_) else f
        rows.append(['`%s`' % short, '+%d / −%d' % (a, d), FILES.get(short, '—')])
    s.append(table(rows, [2.5, 0.7, 2.8]))
    s.append(P('`L2Top.scala`, `Probe.scala`, `FakeDCache.scala` и подмодули не меняются. Новые порты и модули строятся только '
               'при `EnableCoreReset` (`Option` / `if`), изменённые соединения переопределяются поверх исходных строк.'))
    s.append(H(2, '2.2. TileLink, коротко'))
    s.append(P('TileLink — протокол между ядром (клиент) и L2 (менеджер). Пять каналов, приоритет A &lt; B &lt; C &lt; D &lt; E '
               '[@2.2]; передача beat-а — такт с `valid && ready`.'))
    s.append(table([
        ['Канал', 'Направление', 'Сообщения', 'Нужный ответ'],
        ['A', 'ядро → L2', 'Acquire, Get, Put', 'D (один на запрос)'],
        ['B', 'L2 → L1D', 'Probe: «уменьши права на строку»', 'ProbeAck(Data) на C'],
        ['C', 'L1D → L2', 'ProbeAck(Data), Release(Data)', 'ReleaseAck на D для Release'],
        ['D', 'L2 → ядро', 'Grant(Data), AccessAck(Data), ReleaseAck', 'GrantAck на E для Grant'],
        ['E', 'L1D → L2', 'GrantAck', '—'],
    ], [0.6, 1.0, 2.6, 1.8]))
    s.append(P('Права на строку: N (нет), B (чтение), T (запись); Probe toN / toB / toT задаёт потолок. `ProbeAck NtoN` — отчёт '
               '«прав не было и нет». Снуп — запрос HN (по CHI), из-за которого L2 шлёт Probe.'))
    s.append(H(2, '2.3. Debug Module'))
    s.append(P('`ndmreset` и `hartreset` — уровни от отладчика. Пока идёт последовательность, XSTile сообщает `hartIsInReset` = 1: '
               'Debug Module взводит `havereset`, снимает `halted`, а halt-on-reset держит debug-прерывание до выхода из сброса. '
               'Кластер — внешний контроллер сброса; его запрос `core_reset_req` устроен так же.'))
    s.append(H(2, '2.4. Словарь'))
    s.append(table([
        ['Термин', 'Значение'],
        ['гейт', '`TLQuiesceGate` — адаптер на ребре TileLink между ядром и L2Top: пропускает, может закрыть ребро и сообщает, что оно пусто'],
        ['изоляция (`isolate`)', 'ничего не проходит через гейты, выходы ядра не читаются'],
        ['опустошение', 'DCache не берёт новой работы и доводит начатую'],
        ['тишина (`quiet`)', 'на ребре нет незавершённых транзакций и половин сообщений'],
        ['точка сброса', 'переход sDrain → sReset (через sIso)'],
        ['freeze (KEEP)', 'запись и чтение массивов L1D зажаты нулём'],
    ], [1.3, 4.7]))
    return s


def section3(C):
    s = [PageBreak()]
    s.append(H(1, '3. Последовательность сброса'))
    s.append(P('Один автомат `CoreResetCtrl` в домене такта и сброса тайла. Один и тот же для FULL и KEEP. Входы: `req` '
               '(ИЛИ трёх синхронизированных запросов), `missIdle` и `idle` (DCache), `coreInReset` (сброс frontend — он выходит '
               'из сброса последним), `earlyQuiet` (гейты некогерентных тихи), `gatesQuiet` (все гейты тихи). Выходы — регистры '
               '`busy`, `isolate`, `coreReset` и декод `drain`.'))
    s.append(diagrams.fsm_ctrl())
    s.append(cap('Рис. 2. Автомат CoreResetCtrl и условия переходов.'))
    s.append(H(2, '3.1. Что открыто и закрыто в каждом состоянии'))
    s.append(table([
        ['', 'sIdle', 'sQuiesce', 'sDrain', 'sIso', 'sReset', 'sRelease'],
        ['`busy` = `hartIsInReset` = `block` DCache = маска выходов = A некогерентных закрыт', '0', '1', '1', '1', '1', '1'],
        ['`drain`: A и B L1D, A `icachectrl` закрыты', '0', '0', '1', '0', '0', '0'],
        ['`isolate` (все каналы гейтов); KEEP: `freeze`', '0', '0', '0', '1', '1', '1'],
        ['`coreReset` = `core_in_reset`', '0', '0', '0', '0', '1', '0'],
        ['Probe, FULL', 'к L1D', 'к L1D', 'держится', 'гейт: NtoN', 'гейт: NtoN', 'гейт: NtoN'],
        ['Probe, KEEP', 'к L1D', 'к L1D', 'держится', 'держится', 'держится', 'держится'],
    ], [2.6, 0.55, 0.7, 0.7, 0.7, 0.7, 0.7]))
    s.append(Spacer(1, 4))
    s.append(diagrams.phases_timeline())
    s.append(cap('Рис. 3. Те же состояния по полосам.'))
    s.append(H(2, '3.2. Состояния'))
    s.extend(bullets([
        '<b>sQuiesce</b> (опустошение). A некогерентных закрыт, DCache не берёт store / atomic / CMO / новые промахи и доводит '
        'начатые. B открыт. <b>Инвариант: B закрывается, только когда у ядра нет ни одного незавершённого запроса A</b> — ни у '
        'DCache (`missIdle`), ни у некогерентных агентов (`earlyQuiet`). Get к строке, которую L1D держит в TRUNK / TIP, '
        'вытеснение в L2 и Acquire с другим алиасом ждут в CoupledL2 Probe к L1D; закрыть B раньше — взаимная блокировка.',
        '<b>sDrain</b>. Новой работы у DCache нет, кроме уже принятых Probe; ждём конца Release и ProbeAck (`gatesQuiet && idle` в '
        'одном такте). L2 завершает Release и при удержанном Probe: канал C от занятых MSHR не зависит.',
        '<b>sIso</b> — ровно один такт: изоляция включена, сброса ещё нет, ядро живо, но снаружи его не видно. В FULL гейт '
        'отвечает NtoN уже здесь: L1D отрезана и через такт безусловно сбрасывается.',
        '<b>sReset</b> — не меньше `rstCycles` + 1 тактов и пока держат запрос.',
        '<b>sRelease</b> — `coreReset` = 0, ResetGen синхронно выводит ядро из сброса: DCache, затем backend, затем frontend. '
        'Ждём `coreInReset` = 0, после чего `isolate` и `busy` падают.',
    ]))
    s.append(H(2, '3.3. Запрос'))
    s.extend(bullets([
        '<b>Уровень, не отменяется.</b> Один такт `req` в sIdle запускает всю последовательность.',
        '<b>Ни один запрос не теряется.</b> Запрос в sQuiesce … sReset удовлетворяет идущая последовательность: сброс снимается '
        'только при `req` = 0. Запрос в sRelease, даже в один такт, возвращает в sReset с новым счётом `rstCycles`.',
        '<b>Сбросы подряд.</b> sRelease → sReset безопасен: изоляция стоит с sIso, через гейты ничего не прошло, массивы KEEP под '
        'freeze, `ackPending` гейта на сбросе тайла. B между сбросами не открывается; для L2 это одно удержание. `busy` остаётся 1.',
        '<b>`core_in_reset`</b> = «сброс XSCore установлен» (только sReset). Он падает примерно за 20 тактов до того, как ядро '
        'заработает; «ядро работает» означает только `busy` = 0.',
    ]))
    s.append(H(2, '3.4. Временная диаграмма установки и снятия сброса'))
    s.append(diagrams.iso_lead_timing())
    s.append(cap('Рис. 4. T — такт решения в sDrain; X — последний такт sReset; U — такт, в котором `coreInReset` уже 0.'))
    s.extend(bullets([
        'Фронт T → T+1 ставит `isolate`; весь такт T+1 зажимы стоят, а ядро ещё меняется только синхронно. Фронт T+1 → T+2 '
        'ставит `coreReset`: выходы ядра меняются в произвольный момент такта T+2 за уже стоящими зажимами.',
        'Маски боковых сигналов стоят раньше: `busy` поднят не меньше чем за три такта до фронта `coreReset`.',
        'Запись L1D, начатая в s3 в такте T−1, доходит до массива на фронте T → T+1 (одна регистровая ступень); freeze в такте '
        'T ещё 0, до сброса остаётся такт T+1.',
    ]))
    s.append(H(2, '3.5. Диаграммы обменов'))
    s.append(diagrams.seq_full())
    s.append(Spacer(1, 4))
    s.append(diagrams.seq_keep())
    return s


def section4(C):
    s = [PageBreak()]
    s.append(H(1, '4. Гейт TLQuiesceGate и DCache'))
    s.append(H(2, '4.1. Один класс адаптера на шесть рёбер'))
    s.append(P('`TLQuiesceGate(gateName, early, answerProbes)` стоит между ядром и L2Top на `l1d` (TL-C), `l1i`, `ptw`, '
               '`i_mmio`, `d_mmio` и `icachectrl` (TL-UL; на нём ядро — менеджер). Это адаптер из [@3.2.3], позволяющий сбросить '
               'одну сторону связи. Порты: `block`, `isolate`, `quiet`.'))
    s.append(table([
        ['', 'гейты', 'Когда закрывает'],
        ['`early = true`', 'l1i, ptw, i_mmio, d_mmio', '`block` = `busy`: A с первого такта, только на границе сообщения'],
        ['`early = false`', 'l1d, icachectrl', '`block` = `drain`: A и B с sDrain'],
        ['`answerProbes`', 'только l1d, только FULL', 'пока `isolate`: принять Probe и ответить `ProbeAck NtoN` (регистры `ackPending`, `probe` на сбросе тайла)'],
        ['`isolate`', 'все', 'к L2 `valid` / `ready` = 0 (кроме ProbeAck самого гейта), к ядру тоже; сигналы ядра не читаются'],
    ], [1.2, 1.6, 3.2]))
    s.extend(bullets([
        '<b>`quiet`</b> — все счётчики нулевые и ни на одном канале нет половины сообщения: A→D; на TL-C ещё Grant→GrantAck, '
        'Probe→ProbeAck и Release→ReleaseAck. Счётчики стоят на стороне ядра (`in.*`), поэтому ProbeAck самого гейта в них не '
        'входит. Переполнение и уход в минус — assert.',
        '`icachectrl` нельзя закрывать по `busy`: начатый MMIO-запрос ядра к регистрам ICache не дошёл бы до ядра, и `d_mmio` '
        'не стал бы тихим.',
        'Гейт A некогерентных не режет multi-beat: `block` действует только на первом beat-е.',
    ]))
    s.append(H(2, '4.2. Порт L1ResetIO и флаги пустоты'))
    s.append(P('Один бандл `L1ResetIO` идёт XSTile → XSCore → MemBlock → DCache: `block` (к DCache), `missIdle`, `idle` (от '
               'DCache), в KEEP ещё `keep.freeze` и `keep.reset` (сброс тайла без сброса ядра).'))
    s.append(table([
        ['Флаг', 'Выражение', 'Зачем, если есть счётчики гейта'],
        ['`missIdle`', '`!Cat(entries req_addr.valid).orR && !miss_req_pipe_reg.reg_valid() && cmo_unit.io.req.ready`',
         'гейт не видит Acquire, который ещё не отправлен'],
        ['WritebackQueue пуста', '`!Cat(entries block_addr.valid).orR`', 'Release, не дошедший до гейта'],
        ['MainPipe пуст', '`!(s1_valid || s2_valid || s3_valid)`', 'refill или store в s3: будущий Release, запись массивов'],
    ], [1.2, 2.8, 2.0]))
    s.append(P('`idle` = `missIdle` и пустые WritebackQueue и MainPipe. Отдельного флага ProbeQueue нет: Probe за гейтом держит '
               'счётчик `probes` ненулевым, пока его ProbeAck не прошёл гейт обратно.'))
    s.append(H(2, '4.3. Блокировка DCache (block = busy)'))
    s.append(P('Пока `block` = 1, DCache не принимает store, atomic, CMO и новые промахи (load / store / AMO / предвыборка получают '
               'отказ и повторяют); попадания load и Probe обслуживаются. Запрос WFI маскируется: он держит неотправленные Acquire, '
               'и `missIdle` не наступил бы. Блокировка действует и в sRelease и снимается вместе с `isolate`.'))
    s.append(H(2, '4.4. Что переживает сброс в KEEP'))
    s.append(table([
        ['Состояние DCache', 'В KEEP', 'Почему'],
        ['`metaArray` (триггеры `RegInit`)', '<b>сброс тайла</b>; freeze записи и `read.valid`', 'это и есть «L1D держит строку»'],
        ['`errorArray`', '<b>сброс тайла</b>; freeze записи и `read.valid`', 'флаги denied / corrupt принадлежат сохранённым строкам'],
        ['`tagArray` (SRAM; `rst_cnt` — `RegInit`, после сброса пишет нули)', '<b>сброс тайла</b>; freeze записи и чтения',
         'иначе сброс ядра стёр бы теги при сохранённой meta'],
        ['`bankedDataArray` (SRAM без сброса, ступень `wen_reg`)', 'сброс ядра; freeze записи и чтения',
         'SRAM данные хранит сама; перенос модуля создал бы пересечения доменов без квалификатора'],
        ['`prefetchArray`, `accessArray`, `replacer`, WPU, резервирование LR/SC', 'сброс ядра', 'подсказки и политика; резервирование должно пропасть'],
        ['MissQueue, WritebackQueue, ProbeQueue, MainPipe, `l1d_to_l2_buffer`', 'сброс ядра', 'пусты в точке сброса'],
        ['sbuffer', 'сброс ядра', 'закоммиченные, но не записанные в DCache store теряются (L2 их не видела)'],
    ], [2.4, 1.8, 1.8]))
    s.append(Spacer(1, 4))
    s.extend(bullets([
        '<b>Freeze</b> (`keep.freeze` = `isolate`) зажимает разрешения на границе модулей массивов: запись всех четырёх, чтение '
        'SRAM тегов и данных, `read.valid` meta и error. Чтение зажимается потому, что при асинхронной установке сброса `ren` и '
        'адрес меняются в произвольный момент такта; для SRAM, содержимое которой обязано пережить сброс, это нарушение '
        'setup / hold на CE (допущение о библиотеке памяти; в RTL-симуляции эффекта нет).',
        'Assert «нет записи L1D, пока XSCore изолирован» стоит на `keep.reset`, то есть проверяется и во время сброса ядра.',
        'В FULL все массивы на сбросе ядра, как в upstream. После сброса `TagSRAMBank` до 256 тактов пишет нули, и первый Probe '
        'или refill ждёт.',
    ]))
    return s

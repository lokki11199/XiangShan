"""Sections 5 (patch fragments, side signals, RDC) and 6 (TileLink justification)."""
from reportlab.platypus import PageBreak, Spacer

from pdflib import H, P, bullets, table, box, cap, patch_frag, BASE

X = 'src/main/scala/xiangshan/'
DC = X + 'cache/dcache/'
CR = X + 'CoreReset.scala'


def fr(title, path, start, end=None, n=None, cb=0):
    return [P(title, 'small'), patch_frag(path, start, end, n, cb), Spacer(1, 6)]


def section5(C):
    s = [PageBreak()]
    s.append(H(1, '5. Код патча, боковые сигналы, RDC'))
    s.append(P('Фрагменты взяты из `git diff %s HEAD -- src/`: зелёным — добавленные строки, красным — удалённые, серым — '
               'контекст; слева номер строки в новом файле.' % BASE))
    s.append(H(2, '5.1. CoreReset.scala: контроллер'))
    s += fr('Автомат:', CR, 'class CoreResetCtrl', 'io.coreReset := coreReset', n=75)
    s += fr('Assert-ы контроллера:', CR, 'assert(busy ===', 'a miss started while', n=14)
    s.append(P('`missIdle` читается только пока `isolate` = 0: сброс ядра устанавливается асинхронно, и его выходы после sIso '
               'не квалифицированы. Assert о `missIdle` точен: `block` действует в первом такте `busy`, и запрос, принятый '
               'тактом раньше, виден в этом такте как `reg_valid` или как занятый CMO.'))
    s.append(H(2, '5.2. CoreReset.scala: гейт и порт DCache'))
    s += fr('L1ResetIO и порты гейта:', CR, 'class L1ResetIO', 'val quiet', n=30)
    s += fr('Тело гейта:', CR, 'class TLQuiesceGateImp', 'io.quiet := quiets', n=140)
    s.append(H(2, '5.3. XSTile: рёбра, контроллер, маски'))
    s += fr('Гейт на ребре — помощник `gated` (без `EnableCoreReset` возвращает свой аргумент):', X + 'XSTile.scala',
            'val coreGates', 'private def gated', n=30, cb=8)
    s += fr('Связи гейтов, контроллера и DCache, сброс XSCore, маски:', X + 'XSTile.scala',
            'val coreResetCtrl = Module', 'core.module.reset := l2top.module.reset_core', n=100, cb=2)
    s.append(H(2, '5.4. DCache: блокировка, KEEP'))
    s += fr('Один блок в конце `DCacheImp` (последнее соединение побеждает):', DC + 'DCacheWrapper.scala',
            'core-only reset (see xiangshan/CoreReset.scala)', 'DCache: L1D array write', n=60)
    s += fr('Флаги пустоты: MissQueue,', DC + 'mainpipe/MissQueue.scala', 'io.empty.foreach', n=4, cb=2)
    s += fr('WritebackQueue,', DC + 'mainpipe/WritebackQueue.scala', 'io.empty.foreach', n=3, cb=2)
    s += fr('MainPipe.', DC + 'mainpipe/MainPipe.scala', 'io.busy.foreach', n=3, cb=2)
    s.append(H(2, '5.5. XSTileWrap, XSNoCTop, Top'))
    s += fr('`hartResetReq` при `EnableCoreReset` не сбрасывает тайл (сброс тайла посреди CHI-трафика сломал бы линк):',
            X + 'XSTileWrap.scala', 'val reset_sync = if', n=4, cb=3)
    s += fr('XSNoCTop: пробуждение остановленного такта:', 'src/main/scala/top/XSNoCTop.scala', 'val coreResetWake',
            'WfiStateNext(wfiState, isWFI, isNormal', n=16, cb=4)
    s += fr('Top:', 'src/main/scala/top/Top.scala', 'require(!EnableCoreReset', n=2, cb=2)

    s.append(H(2, '5.6. Боковые сигналы XSCore'))
    s.append(P('Правило: <b>каждый выход `XSCoreImp.io` на стороне тайла читается как 0, пока `busy` = 1</b> (функция `mask`). '
               'Новый выход XSCore обязан получить `mask` или строку в этой таблице с обоснованием.'))
    s.append(table([
        ['Выход ядра', 'Потребитель', 'Почему 0 годится'],
        ['`cpu_halt`, `cpu_critical_error`', 'порты тайла, L2, `isWFI`', 'значение в сбросе'],
        ['`msiAck`, `teemsiAck`', 'IMSIC (четырёхфазное рукопожатие)', 'значение в сбросе; удержанная 1 подвесила бы мост'],
        ['`traceCoreInterface.toEncoder`', 'трассировщик', '`valid` = 0; часть полей L2Top захватывает без `valid`'],
        ['`beu_errors.{icache,dcache,uncache}`', 'BEU', 'ошибок нет; иначе асинхронный сброс мог бы записать ложную'],
        ['`l2_flush_en`', 'L2, порт тайла, питание', 'новая очистка L2 не начнётся'],
        ['`l2PfCtrl`', 'предвыборка L2', 'выключает предвыборщики и приёмник подсказок'],
        ['мост `PrefetchRecv` L1 → L2', 'приёмник подсказок L2', '`addr_valid` = 0 (мост разрезан на две половины)'],
        ['`debugTopDown.*`', 'счётчики TopDown', 'статистика'],
        ['`l2_tlb_req.req.ready`', '`train.ready` VBOP', 'обучение приостановлено'],
        ['`l2_tlb_req.resp.valid`', 'VBOP', 'запись без ответа повторит запрос'],
        ['<b>Исключения</b>', '', ''],
        ['`resetInFrontend` → L2Top, `io.hartIsInReset`', 'Debug Module', '<b>1</b>'],
        ['`resetInFrontend` → контроллер', '`coreUp`', 'квалификатор `!coreReset`'],
        ['`l1_reset.missIdle`, `.idle`', 'контроллер', 'квалификатор `!isolate`'],
        ['`l2_pmp_resp`, `l2_tlb_req.resp.bits`', 'VBOP', 'не маскируются: читаются только по `resp.valid` или регистру тайла'],
        ['`power_down_en`', 'не подключён', '—'],
    ], [2.2, 1.5, 2.3]))
    s.append(P('Входы ядра (прерывания, `msiInfo`, `clintTime`, `reset_vector`, ответы L2) не маскируются: приёмник в сбросе, а при '
               'снятии сброса они синхронны.'))

    s.append(H(2, '5.7. Правила RDC'))
    s.extend(bullets([
        '<b>Домены.</b> `rst_core` — выход `ResetGen` в XSTile; источник — `coreBaseReset || coreReset` (оба — выходы триггеров). '
        'Установка асинхронная, снятие синхронное. `rst_tile` — сброс тайла. Такт один.',
        '<b>R1.</b> Любой путь из триггера `rst_core` в триггер или память `rst_tile` (или без сброса, но в логике тайла) идёт '
        'через вентиль с квалификатором. <b>R2.</b> Квалификаторы — регистры `rst_tile`: `busy`, `isolate`, `coreReset`; декод '
        '`state` квалификатором не служит.',
        '<b>R3.</b> `isolate` = 1 ровно один такт до фронта `coreReset`, `busy` — не меньше трёх. <b>R4.</b> `isolate` и `busy` '
        'падают через такт после `resetInFrontend` = 0.',
        '<b>R5, KEEP.</b> meta / error / tag — на `rst_tile`, `bankedDataArray` — на `rst_core`; все разрешения зажаты `freeze` на '
        'границе модулей. Адрес и данные квалифицированы разрешением (CE = 0).',
    ]))
    s.append(P('<b>R6. Остающиеся пересечения без квалификатора после триггера (перечень полный, оформить исключениями):</b>'))
    s.extend(bullets([
        '(а) WE SRAM данных (`wen_reg` в `BankedDataArray` / `SramedDataArray`): триггеры домена ядра; D-входы зажаты freeze с '
        'sIso, значение 0 с такта решения, асинхронный сброс его не меняет — сигнал статичен.',
        '(б) адрес и данные SRAM тегов и данных — комбинационно от триггеров ядра, квалифицированы CE / WE = 0.',
        '(в) выходы чтения массивов идут в логику `rst_core`, в это время в сбросе; в домен тайла не возвращаются.',
        '(г) MBIST-цепочка массива тегов (на `rst_tile`) получает входы от регистров на `rst_core`; они вне MBIST равны 0, '
        'сброс их не меняет. Режим MBIST — только при общем сбросе.',
        '(д) в FULL массивы на `rst_core`, R5 не применяется.',
        '(е) ИЛИ `coreBaseReset || coreReset`: `coreReset` меняется, только когда `coreBaseReset` = 0; `ResetGen` снимает сброс '
        'только после трёх фронтов.',
    ]))
    return s


def section6(C):
    s = [PageBreak()]
    s.append(H(1, '6. Обоснование по TileLink 1.9.3'))
    s.append(table([
        ['Механизм', 'Правило', 'Пункт'],
        ['Сброс одной стороны через адаптер (гейт), без запросов без ответа в момент сброса', '«a TileLink-to-TileLink adapter is needed … ensure that there are no unanswered TileLink requests when one half of the crossing is reset»', '[@3.2.3]'],
        ['Сброс ≥ 100 тактов, `valid` = 0', '`rstCycles` ≥ 100; гейт держит `b.valid`, `d.valid` к ядру в 0 от sIso до конца sRelease', '[@3.2.2]'],
        ['Асинхронная установка, синхронное снятие', '`ResetGen`', '[@3.2]'],
        ['A закрывается только на границе сообщения', 'начатый burst доводится', '[@4.1], [@5]'],
        ['Снятие `b.valid` / `b.ready` непринятого beat-а', 'отправитель вправе снять `valid`; `ready` = 0 — beat не принят', '[@4.1], [@5.1]'],
        ['Probe, принятый в последнем такте sQuiesce, получает ProbeAck до сброса', 'агент отвечает на принятый запрос', '[@5], [@9.2]'],
        ['Grant → GrantAck, Release → ReleaseAck до сброса', 'счётчики гейта', '[@9.3.9], [@6.4]'],
        ['Удержание Probe (KEEP; sDrain)', 'beat должен быть принят «eventually»: конечно, но не ограничено', '[@5]'],
        ['`ProbeAck NtoN` от гейта (FULL)', 'ProbeAck — Shrink или Report; NtoN — Report; поля из Probe, `corrupt` = 0', '[@9.3.5]'],
        ['Probe к клиенту без прав', '«cap their permissions at a more permissive level than they currently have is allowed»', '[@9.3.3]'],
    ], [2.2, 3.0, 0.8]))
    s.append(P('Что это не спасает в FULL — раздел 9. В KEEP нарушений протокола нет; цена — удержание Probe на всё время сброса '
               '(раздел 8).'))
    return s

"""Title page with the summary of the results, and section 1 (task and solution)."""
from reportlab.platypus import PageBreak, Spacer

import results as R
from pdflib import H, P, bullets, table, box, red_box, cap, BASE
import diagrams

ND = 'нет результата'


def _formal_line(C, key, name):
    f = C.formal.get(key)
    if not f or not f['main']['prove']:
        return 'формально %s: %s' % (name, ND)
    m = f['main']
    out = []
    for rst in (100, 16):
        p = m['prove'].get(rst)
        out.append('prove %d — %s' % (rst, p[0] if p else ND))
    mt = m['mutants']
    return 'формально %s: %s; cover %s; мутантов с контрпримером %d из %d' % (
        name, ', '.join(out), m['cover'][1] if m['cover'] else ND, sum(x[1] == 'FAIL' for x in mt), len(mt))


def _script_line(name, r):
    if not r:
        return '%s: %s' % (name, ND)
    s = r['summary']
    t = '%s: %d из %d PASS' % (name, s['pass'], s['runs'])
    if s['mruns']:
        t += ', мутантов поймано %d из %d' % (s['caught'], s['mruns'])
    if s['skipped']:
        t += ', пропущено %d' % s['skipped']
    return t


def verif_summary(C):
    out = [_formal_line(C, 'f', 'FULL'), _formal_line(C, 'k', 'KEEP')]
    a = C.adapters
    if a and a['prove']:
        out.append('гейты отдельно (fv_adapters): prove %s, мутантов с контрпримером %d из %d' % (
            list(a['prove'].values())[0][0], sum(x[1] == 'FAIL' for x in a['mutants']), len(a['mutants'])))
    else:
        out.append('гейты отдельно: ' + ND)
    e = C.eq
    out.append('эквивалентность RTL ↔ модели: %d из %d миттеров PASS' % (
        sum(r[2] == 'PASS' and r[4] == 'PASS' for r in e['rows']), len(e['rows'])) if e and e['rows']
        else 'эквивалентность: ' + ND)
    r = C.reg
    if r:
        d = sum(c['design'] for c in r['cfg'].values())
        dp = sum(c['design_pass'] for c in r['cfg'].values())
        m = sum(c['mut'] for c in r['cfg'].values())
        mc = sum(c['mut_caught'] for c in r['cfg'].values())
        out.append('регрессия: дизайн %d из %d PASS, мутантов поймано %d из %d' % (dp, d, mc, m))
    else:
        out.append('регрессия: ' + ND)
    sf, sk = C.soak.get('FULL'), C.soak.get('CFG_KEEP')
    out.append('длинный прогон: FULL %d из %d, KEEP %d из %d' % (sf['pass'], sf['runs'], sk['pass'], sk['runs'])
               if sf and sk else 'длинный прогон: ' + ND)
    out.append(_script_line('Release при удержанном Probe (RTL CoupledL2)', C.cl2))
    w = C.wfi
    out.append('пробуждение такта (на копии исходников): неожиданных результатов %d' % w['unexpected'] if w
               else 'пробуждение такта: ' + ND)
    rd = C.rtl_dcache
    if rd and rd['summary']:
        sm = rd['summary']
        out.append('RTL-тест DCache: %d из %d PASS, мутантов поймано %d из %d' % (sm[1], sm[0], sm[4], sm[3]))
    else:
        out.append('RTL-тест DCache: ' + ND)
    out.append(_script_line('тест изоляции тайла', C.tile))
    out.append(_script_line('тест BEU', C.beu))
    out.append(_script_line('отрицательная elaboration', C.neg))
    ls = (C.elab or '').splitlines()
    ok = [c for c in ('off', 'full', 'keep') if any(l.startswith('elab XSNoCTop %s: PASS' % c) for l in ls)
          and any(l.startswith('structural %s: OK' % c) for l in ls)]
    out.append('полная elaboration XSNoCTop и структура RTL: ' + ('PASS %d из 3 (%s)' % (len(ok), ', '.join(ok)) if ok else ND))
    for key, what in (('dcache', 'DCache'), ('xsnoctop', 'XSNoCTop')):
        l = next((l for l in ls if l.startswith('identity ' + key)), '')
        res = 'совпадает' if ': IDENTICAL' in l else 'НЕ совпадает' if ': DIFFERENT' in l else '<b>НЕ ПРОВЕРЕНО</b> (нет эталона)'
        out.append('RTL %s при `EnableCoreReset = false` против f2145ad: %s' % (what, res))
    return out


def wfi_red(C, short=False):
    """the red call-out about the two upstream defects of WFIClockGate"""
    paras = [
        '<b>1. С `WFIClockGate: true` XSNoCTop не собирается — и без сброса ядра.</b> `msip_mux` / `mtip_mux` '
        '(`top/XSNoCTop.scala`, строки 144–155 в %s) читают выход узла `clintIntNode` внутри XSTileWrap; elaboration падает на '
        'строке 159 (синхронизатор этих сигналов). Сообщение:<br/>'
        '`ChiselException: Connection between sink (AsyncResetSynchronizerShiftReg_w1_d3_i0_134.io.d: IO[UInt<1>]) and '
        'source (XSTileWrap.clintIntNodeOut[0]: Wire[Bool]) failed @: clintIntNodeOut[0] in XSTileWrap cannot be read '
        'from module AsyncResetSynchronizerShiftReg_w1_d3_i0_134.`' % BASE,
        '<b>2. Прерывания не будят остановленный такт.</b> Собранный из прерываний `intSrc` (строка 167) никуда не передан: в '
        '`WfiStateNext` вместо него стоит `false.B` (строка 168). После исправления (1) ни прерывания, ни debug, ни NMI такт не '
        'разбудят — только флит на CHI (или запрос сброса ядра из этого патча).',
        'Обе ошибки есть в OpenXiangShan `kunminghu-v2` (%s) и, по чтению кода (не собиралось), в `kunminghu-v3` (d42c055). '
        '<b>В патче они не исправлены — решение пользователя.</b> Не включайте `WFIClockGate`, пока не исправлены обе.' % BASE,
    ]
    if short:
        paras.append('Подробности, дифф временной копии и результаты проверки — раздел 7.')
    return red_box('Ошибки upstream: WFIClockGate', paras)


def front(C):
    s = []
    s.append(P('Сброс XSCore без сброса L2', 'title'))
    s.append(P('Описание патча к XiangShan Kunminghu V2 (ветка core-reset-v6, база kunminghu-v2 %s, CoupledL2 88c39b9). '
               'Сбрасываются только ядро и L1; L2 и CHI-порт тайла работают. Источники сброса: Debug Module (`ndmreset`, '
               '`hartreset`) и кластер. Включается параметром `EnableCoreReset` (по умолчанию выключен: RTL как upstream).'
               % BASE, 'subtitle'))
    st = C.stat
    na, nd = sum(a for _, a, _ in st), sum(d for _, _, d in st)
    s.append(table([
        ['Что', 'Как'],
        ['Патч', '%d файлов `src/`, +%d / −%d строк (`git diff %s HEAD -- src/`); подмодули не меняются'
         % (len(st), na, nd, BASE) if st else ND],
        ['FULL (`CoreResetKeepL1 = false`, по умолчанию)', 'L1D сбрасывается вместе с ядром; грязные строки теряются; пока '
         'ядро изолировано, гейт сам отвечает на Probe `ProbeAck NtoN`. <b>Есть известные нарушения протокола — раздел 9.</b>'],
        ['KEEP (`CoreResetKeepL1 = true`)', 'L1D сохраняет строки (meta, error, теги на сбросе тайла, массивы под freeze); '
         'Probe ждёт в L2 до конца сброса'],
        ['Как', 'один контроллер `CoreResetCtrl` (sIdle → sQuiesce → sDrain → sIso → sReset → sRelease), шесть гейтов '
         '`TLQuiesceGate` на TileLink-рёбрах, порт `L1ResetIO` к DCache, все выходы ядра маскируются по `busy`. Обхода L1D '
         '(sweep, flush) нет'],
        ['Порты (XSTile, XSTileWrap, XSNoCTop)', '`debug_reset`, `hart_reset` (в XSTileWrap — `hartResetReq`), '
         '`core_reset_req` — входы-уровни; `core_reset_busy`, `core_in_reset` — выходы'],
    ], [1.3, 3.7]))
    s.append(Spacer(1, 6))
    s += wfi_red(C, short=True)
    s.append(P('Сводка проверки', 'h2'))
    s.append(table([['Проверка и результат (числа — из файлов результатов)']] + [[x] for x in verif_summary(C)], [1]))
    s.append(Spacer(1, 4))
    bad = [(n, st_) for n, st_ in sorted(R.STATUS.items()) if st_ != 'ok']
    if bad:
        s += box('Чего ещё нет', [
            'Следующие файлы результатов отсутствуют или получены на прежнем дизайне; их числа не печатаются: '
            + ', '.join('`%s` (%s)' % (n, 'нет файла' if t == 'missing' else 'прежний дизайн') for n, t in bad) + '.'
        ], 'warn')
    s.append(P('<b>Порядок чтения.</b> 1 — задача; 2 — где изменения и понятия; 3 — последовательность; 4 — гейт и DCache; '
               '5 — код, боковые сигналы, RDC; 6 — обоснование по TileLink; 7 — ошибки upstream; 8 — требования к интеграции '
               'и прошивке; 9 — нарушения режима FULL; 10 — проверка; 11 — пакет. Ссылки на спецификацию TileLink 1.9.3 — '
               'зелёные ([@3.2.2]).'))
    return s


def section1(C):
    s = [PageBreak()]
    s.append(H(1, '1. Задача и решение'))
    s.append(P('XiangShan Kunminghu V2 — это ядро XSCore (frontend, backend, MemBlock с L1D) и L2Top (CoupledL2, '
               'MMIO-крестовина, CHI-порт). Нужно сбрасывать только XSCore, не трогая L2, кредиты CHI и LINKACTIVE. Ядро и L2 '
               'общаются по TileLink: сброс посреди транзакции ломает L2 (MSHR ждёт GrantAck или ProbeAck, которых не будет; '
               'оборванная ReleaseData блокирует приём; снуп HN остаётся без ответа). Поэтому граница сначала опустошается, '
               'на время сброса через неё ничего не проходит, а всё, что выходит из домена сброса ядра, маскируется на стороне '
               'тайла до установки сброса.'))
    s.append(H(2, '1.1. Требования'))
    s.extend(bullets([
        'Сбрасывается только XSCore; L2 и CHI-порт работают.',
        'Изоляция домена сброса ядра включается не меньше чем за один полный такт до сброса.',
        'Сброс — уровень: пока держат запрос, но не меньше `rstCycles` = 100 тактов.',
        'A некогерентных агентов (ICache, PTW, MMIO) закрыт с первого такта последовательности, B — с первого такта sDrain.',
        'В точке сброса нет незавершённых транзакций; это определяется точными счётчиками и флагами, без пауз «на всякий случай».',
        'Ни один запрос сброса не теряется; `busy` между сбросами подряд не падает.',
        'BEU (устройство ошибок шины) с ядром не сбрасывается: причина ошибки, записанная до сброса, доступна после него.',
        '`EnableCoreReset = false` — RTL upstream без изменений.',
    ]))
    s.append(H(2, '1.2. Параметры'))
    s.append(table([
        ['Параметр', 'По умолчанию', 'Что строит'],
        ['`EnableCoreReset` (`SoCParameters`, ключ YAML)', '`false`', 'гейты, `CoreResetCtrl`, маски, порты запроса'],
        ['`CoreResetKeepL1` (там же)', '`false`', '`false` — FULL, `true` — KEEP; без `EnableCoreReset` — ошибка elaboration'],
        ['`rstCycles` (аргумент `CoreResetCtrl`)', '100', 'минимальная длина сброса, `require(100 ≤ rstCycles < 255)` [@3.2.2]'],
    ], [2.3, 0.8, 2.9]))
    s.append(P('Поддержаны только XSNoCTop / XSTileWrap с CHI, L2 и настоящей DCache. XSTop, предвыборка L1 → L3 (TL-L3) и '
               'FakeDCache — ошибка elaboration (`require`). Режимы различаются двумя вещами: `answerProbes` гейта L1D и поле '
               '`keep` бандла `L1ResetIO`; контроллер один.'))
    s.append(H(2, '1.3. Устройство'))
    s.append(diagrams.tile_structure())
    s.append(cap('Рис. 1. Что добавлено в тайл: шесть гейтов на границе, контроллер, маска выходов ядра.'))
    return s

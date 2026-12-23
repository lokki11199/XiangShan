"""Section 10: verification. All numbers come from the results files through results.py."""
from reportlab.platypus import PageBreak, Spacer

import results as R
import waves
from content_a import ND, verif_summary, _script_line
from pdflib import H, P, bullets, table, box, cap

PROPS = [
    ('P1', 'в sIso и sReset через границу ничего не открыто и нет половины сообщения'),
    ('P2', 'в sIso, sReset, sRelease в ядро и из ядра не проходит ни одного beat-а (кроме ProbeAck гейта)'),
    ('P3', 'Probe не предлагается ядру, пока оно изолировано'),
    ('P4', 'гейт не обрывает многобитное сообщение на A'),
    ('P5', 'все `quiet` ⇒ ничего не открыто'),
    ('P6', '`coreReset` == sReset, `in_reset` == `coreReset`'),
    ('P7', 'Probe в DCache только после выхода ядра из сброса'),
    ('P8', 'B закрыт только в последовательности и открывается после снятия запроса за ограниченное время'),
    ('P8N', 'FULL: в sDrain Probe не берётся; при `isolate` берётся сразу, готовый ответ предложен'),
    ('P9', 'с начала последовательности по A некогерентных нет новых запросов'),
    ('P10', 'на входе в sDrain нет открытых Get / Put некогерентных и открытых Acquire / CBO L1D'),
    ('P11', '`hartIsInReset` == `busy` == `!sIdle`'),
    ('P12', 'ответы гейта: по одному, NtoN, после Probe, не внутри C-сообщения ядра, только FULL и только при `isolate`'),
    ('P13', 'ядро выходит из сброса только после снятия запроса'),
    ('P14', 'каждый сброс не короче `rstCycles`'),
    ('P15', 'пока `isolate`, сторона тайла гейтов не зависит от ядра'),
    ('P16', '`isolate` == sIso | sReset | sRelease; `coreReset` ⇒ `isolate`'),
    ('P17', 'пока ядро изолировано, B держится или отвечается гейтом'),
    ('P18', 'B закрыт с первого такта sDrain'),
    ('P19', '`isolate` поднимается только после `missIdle`, `idle` и `quiet` в такте решения'),
    ('P20', 'ядро запускается только после выхода frontend из сброса'),
    ('P21', 'перед фронтом `coreReset` `isolate` стоял ровно один такт'),
    ('P22', '`isolate` падает только из sRelease, после `coreInReset` = 0 и без запроса'),
    ('P24', '`freeze` == KEEP && `isolate`'),
    ('P25', '`busy` падает только из sRelease, без запроса и после выхода ядра из сброса'),
    ('P26', 'выход из sQuiesce ровно по `missIdle && earlyQuiet`'),
    ('P27', 'запрос в sRelease ⇒ sReset'),
    ('P28', '`block` DCache == `busy`'),
]

MUT = {
    'CTRL_MUTANT_NO_DRAIN': 'sDrain → sIso без ожидания пустоты',
    'CTRL_MUTANT_STALE_QUIET': 'решение по `quiet` прошлого такта',
    'CTRL_MUTANT_NO_L1_IDLE': 'контроллер не ждёт `idle` DCache',
    'CTRL_MUTANT_NO_MISS_WAIT': 'выход из sQuiesce без `missIdle`',
    'CTRL_MUTANT_NO_EARLY_QUIET': 'выход из sQuiesce без тишины некогерентных',
    'CTRL_MUTANT_NO_EARLY_BLOCK': 'A некогерентных закрывается только с sDrain',
    'CTRL_MUTANT_LATE_HOLDB': 'B закрывается на такт позже',
    'CTRL_MUTANT_NO_FE_WAIT': 'sRelease не ждёт frontend',
    'CTRL_MUTANT_RESET_EARLY': 'сброс кончается при поднятом запросе',
    'CTRL_MUTANT_RELEASE_REQ_LOST': 'запрос в sRelease теряется',
    'CTRL_MUTANT_QUIESCE_WAITS_ALL': 'sQuiesce ждёт `idle` (зависит от Probe)',
    'CTRL_MUTANT_ISO_LATE': '`isolate` на такт позже `coreReset`',
    'CTRL_MUTANT_ISO_EARLY_DROP': '`isolate` падает вместе с `coreReset`',
    'CTRL_MUTANT_NO_ISO_LEAD': '`isolate` и `coreReset` на одном фронте',
    'CTRL_MUTANT_LATE_HART_IN_RESET': '`hartIsInReset` не с первого такта',
    'CTRL_MUTANT_BUSY_GAP': '`busy` падает на такт между сбросами подряд',
    'CTRL_MUTANT_IN_RESET_WIDE': '`core_in_reset` поднят и в sRelease',
    'CTRL_MUTANT_BLOCK_DROPPED_IN_ISO': 'DCache разблокируется при изоляции',
    'CTRL_MUTANT_LATE_FREEZE': 'KEEP: `freeze` на такт позже `isolate`',
    'GATE_MUTANT_ALWAYS_QUIET': '`quiet` гейта всегда 1',
    'GATE_MUTANT_CUT_A': 'A режется посреди multi-beat Put',
    'GATE_MUTANT_NO_ISO_A': 'нет изоляции канала A',
    'GATE_MUTANT_NO_ISO_B': 'нет зажима B по `isolate`',
    'GATE_MUTANT_NO_ISO_C': 'нет изоляции канала C',
    'GATE_MUTANT_NO_ISO_D': 'нет изоляции D ready',
    'GATE_MUTANT_NO_ISO_E': 'нет изоляции канала E',
    'GATE_MUTANT_NO_HOLDB': 'гейт не держит B',
    'GATE_MUTANT_NO_ACKB': 'FULL: гейт не отвечает на Probe',
    'GATE_MUTANT_ACK_PARAM': 'FULL: гейт отвечает не NtoN',
    'GATE_MUTANT_ACK_IN_DRAIN': 'FULL: гейт отвечает уже в sDrain',
    'QUIESCE_MUTANT_NO_BLOCK': 'DCache не блокируется',
    'QUIESCE_MUTANT_NO_WBQ_WAIT': 'DCache не ждёт WritebackQueue',
    'QUIESCE_MUTANT_NO_MP_WAIT': 'DCache не ждёт MainPipe',
    'QUIESCE_MUTANT_NO_MQ_WAIT': 'DCache не ждёт MissQueue',
    'META_MUTANT_CORE_RESET': 'KEEP: meta сбрасывается сбросом ядра',
    'TAG_MUTANT_CORE_RESET': 'KEEP: теги стираются сбросом ядра',
    'FREEZE_MUTANT_NO_SRAM_MASK': 'KEEP: запись SRAM не зажата',
    'FREEZE_MUTANT_NO_READ_MASK': 'KEEP: чтение массивов не зажато',
    'NOKEEP_MUTANT_META_KEPT': 'FULL: meta переживает сброс',
}
CFGN = {'FULL': 'FULL', 'CFG_KEEP': 'KEEP'}


def desc(name):
    base = name.split('+')[0]
    extra = ''
    if 'NO_CTRL_ASSERT' in name:
        extra += ' (assert-ы контроллера выключены)'
    if 'NO_FREEZE_CHECK' in name:
        extra += ' (проверка freeze выключена)'
    return MUT.get(base, '—') + extra


def nores(what):
    return P('<b>%s: %s.</b>' % (what, ND))


def section10(C):
    s = [PageBreak(), H(1, '10. Проверка')]
    s.append(P('Проверяется на четырёх уровнях: формально и моделированием — контроллер и гейты с моделями DCache и L2; '
               'эквивалентность — модели равны сгенерированному RTL; на RTL — настоящая DCache, XSTile с заглушками, CoupledL2; '
               'сборка — полная elaboration XSNoCTop и идентичность RTL при выключенном `EnableCoreReset`. Числа ниже прочитаны '
               'из файлов `core-reset/verification/results_*`; чего там нет, помечено «%s».' % ND))
    bad = [(n, t) for n, t in sorted(R.STATUS.items()) if t != 'ok']
    rows = [['Файл результатов', 'Состояние']]
    for n, t in sorted(R.STATUS.items()):
        rows.append(['`%s`' % n, 'есть' if t == 'ok' else '<b>нет файла</b>' if t == 'missing'
                     else '<b>получен на прежнем дизайне, не используется</b>'])
    s.append(table(rows, [2.5, 3.5]))

    # ---- 10.1 elaboration
    s.append(H(2, '10.1. Сборка, идентичность, отрицательная elaboration'))
    if C.elab:
        s.extend(bullets([l for l in C.elab.splitlines() if l.strip() and not l.startswith('#')]))
    else:
        s.append(nores('Полная elaboration XSNoCTop (FULL, KEEP, без сброса), структурные проверки E1–E3 и идентичность RTL '
                       'с f2145ad при `EnableCoreReset = false` (I1, I2)'))
    if C.elab and 'IDENTICAL' in C.elab:
        s.append(P('Идентичность сравнивает RTL ветки при `EnableCoreReset = false` с RTL чистого f2145ad пофайлово, по хешам. '
                   'Не учитываются комментарии, номера строк Scala в сообщениях и зашитые в сборку SHA и `gitDirty`.'))
    s.append(P('Отрицательная elaboration: неподдержанные сочетания — KEEP без `EnableCoreReset` (N1), XSTop (N2), L1-предвыборка '
               'в TL-L3 (N3), нет L2 (N5) — обязаны отвергаться своим `require`, а те же построения без сброса — приниматься. '
               'N4 (нет настоящей DCache) не строится и без сброса ядра: его раньше останавливает `require` upstream '
               '(`DCacheWrapper.scala:122`), до проверки в XSTile дело не доходит.'))
    if C.neg:
        rows = [['Случай', 'Прогон', 'Результат']]
        for n, ctl, res, detail in C.neg['rows']:
            if 'not constructible' in (detail or ''):
                res = 'не строится и в upstream; `require` XSTile не проверен'
            rows.append([n, 'контроль' if ctl else 'отрицательный', res])
        s.append(table(rows, [1, 2, 3]))
        s.append(P(_script_line('Отрицательная elaboration', C.neg) + '.'))
    else:
        s.append(nores('Отрицательная elaboration'))

    # ---- 10.2 formal
    s.append(H(2, '10.2. Формальная часть'))
    s.append(P('`fv_boundary`: `CoreResetCtrl`, гейты и проводка как модели, ядро — произвольные сигналы в окне изоляции, '
               'среда L2 — допущения TileLink. Доказательства неограниченной глубины (abc pdr) при `rstCycles` = 100 и 16; '
               'достижимость сценариев (cover); каждый мутант обязан дать контрпример. `fv_adapters`: гейты отдельно.'))
    rows = [['Конфигурация', 'prove 100', 'prove 16', 'cover достигнуто', 'мутантов с контрпримером', 'неожиданных']]
    for key, nm in (('f', 'FULL'), ('k', 'KEEP')):
        f = C.formal.get(key)
        if not f:
            rows.append([nm, ND, ND, ND, ND, ND])
            continue
        m = f['main']
        cell = lambda p: '%s (%s с)' % (p[0], C.fnum(p[1])) if p else ND
        rows.append([nm, cell(m['prove'].get(100)), cell(m['prove'].get(16)), str(m['cover'][1]) if m['cover'] else ND,
                     '%d из %d' % (sum(x[1] == 'FAIL' for x in m['mutants']), len(m['mutants'])), str(f['final'])])
    a = C.adapters
    if a and a['prove']:
        p = list(a['prove'].values())[0]
        rows.append(['adapters', '%s (%s с)' % (p[0], C.fnum(p[1])), '—', '—',
                     '%d из %d' % (sum(x[1] == 'FAIL' for x in a['mutants']), len(a['mutants'])), str(C.adapt_full['final'])])
    else:
        rows.append(['adapters', ND, '—', '—', ND, ND])
    s.append(table(rows, [1.0, 1.1, 1.0, 0.8, 1.2, 0.8]))
    s.append(P('<b>Свойства `fv_boundary`</b> (P23 удалено):'))
    s.append(table([['№', 'Смысл']] + [[a_, b] for a_, b in PROPS], [0.5, 5.5]))
    for key, nm in (('f', 'FULL'), ('k', 'KEEP')):
        f = C.formal.get(key)
        if not f:
            continue
        s.append(P('<b>Мутанты, %s</b> (такт контрпримера и нарушенные свойства):' % nm))
        rows = [['Мутант', 'Что испорчено', 'Такт', 'Свойства']]
        for name, res, cyc, props, engine in f['main']['mutants']:
            ps = sorted(set(p.split('_')[0] for p in props), key=lambda x: (int(''.join(c for c in x[1:] if c.isdigit()) or 0), x))
            rows.append([name.replace('_MUTANT_', ' '), desc(name), str(cyc) if res == 'FAIL' else res, ', '.join(ps)])
        s.append(table(rows, [2.0, 2.4, 0.5, 1.1]))
    if a and a['mutants']:
        s.append(P('<b>Мутанты `fv_adapters`:</b> ' + ', '.join(
            '`%s` (такт %d)' % (n.replace('GATE_MUTANT_', ''), c) for n, r_, c, p_, e_ in a['mutants'] if r_ == 'FAIL') + '.'))

    # ---- 10.3 equivalence
    s.append(H(2, '10.3. Эквивалентность моделей и RTL'))
    s.append(P('Модели формальной части и моделирования сравниваются миттерами с SystemVerilog, сгенерированным из Chisel: '
               'контроллер и гейты (FULL, KEEP, TL-UL).'))
    if C.eq and C.eq['rows']:
        rows = [['Миттер', 'bmc', 'время', 'prove', 'время']]
        for n, d, r1, t1, r2, t2 in C.eq['rows']:
            rows.append(['`%s`' % n, '%s (%d)' % (r1, d), '%s с' % C.fnum(t1), r2, '%s с' % C.fnum(t2)])
        s.append(table(rows, [2, 1.2, 1, 1, 1]))
        s.append(P('Не сошлось миттеров: %s.' % C.eq['failed']))
    else:
        s.append(nores('Эквивалентность'))

    # ---- 10.4 simulation
    s.append(H(2, '10.4. Моделирование (Verilator %s)' % (C.verilator or '')))
    s.append(P('Стенд `tb/cr_tb.sv`: модели DCache и L2 (с директорией, снупами и эталоном данных), агенты TL-UL, независимые '
               'мониторы протокола и табло Probe. Сценарии: 1–3 — случайный трафик и сбросы (короткие, подряд, долгие); 4 — '
               '<b>наивный</b> сброс без последовательности (ошибки обязательны); 5 — запрос в момент транзакции каждого класса '
               'C1–C16; 6 — направленные Probe; 7 — долгий debug reset; 8 — сбросы подряд; 9 — запрос снят / поднят в каждом '
               'состоянии; 10 — поток Probe. Все модели со стороны ядра после установки сброса выдают случайные значения.'))
    r = C.reg
    if r:
        rows = [['Конфигурация', 'прогонов дизайна PASS', 'наивный сброс воспроизведён', 'мутантов поймано']]
        for c in R.CFGS:
            v = r['cfg'][c]
            rows.append([CFGN[c], '%d из %d' % (v['design_pass'], v['design']), '%d из %d' % (v['naive_rep'], v['naive']),
                         '%d из %d' % (v['mut_caught'], v['mut'])])
        s.append(table(rows, [1.3, 1.6, 1.6, 1.5]))
        s.append(P('«Пойман» — прогон с мутантом сообщил об ошибке проверки дизайна; отказ сборки и сообщения только об ошибке '
                   'стенда не засчитываются. Пропущенных прогонов: %d%s.' % (
                       r['skipped'], '' if r['complete'] else '; <b>есть неожиданные строки: %d</b>' % len(r['not_ok']))))
        rows = [['Мутант', 'Что испорчено', 'FULL', 'KEEP']]
        for name in sorted(r['mut']):
            cells = []
            for c in R.CFGS:
                v = r['mut'][name].get(c)
                cells.append('%d/%d' % (v['ok'], v['runs']) if v else '—')
            rows.append([name.replace('_MUTANT_', ' ').replace('+', ' +'), desc(name)] + cells)
        s.append(table(rows, [2.5, 2.6, 0.45, 0.45]))
        s.append(cap('Мутанты регрессии: поймано / прогонов. «Редкие» мутанты идут на подобранных сидах `scripts/rare_seeds.txt`.'))
    else:
        s.append(nores('Регрессия'))

    s.append(P('<b>Длинный прогон</b> (случайные сиды, все сценарии):'))
    rows = [['Конфигурация', 'прогонов', 'PASS']]
    for c in R.CFGS:
        v = C.soak.get(c)
        rows.append([CFGN[c], str(v['runs']) if v else ND, str(v['pass']) if v else ND])
    s.append(table(rows, [2, 2, 2]))
    cov = [
        ('SCEN 5: запросов при транзакции класса C1 / C16 в полёте', ('trig_hit.C1', 'trig_hit.C16')),
        ('sDrain: решений / тактов изоляции', ('iso.phases', 'iso.cycles')),
        ('Probe: ProbeAckData / NtoN', ('probe.ProbeAckData', 'probe.NtoN')),
        ('ответов гейта (FULL)', ('full.gate_acks',)),
        ('KEEP: Probe к «горячей» L1D: dirty / clean T / B', ('probe.hot_dirty', 'probe.hot_cleanT', 'probe.hot_B')),
        ('FULL: потерянных грязных строк / строк с чужими данными', ('full.lost_dirty', 'full.foreign_lines')),
        ('sRelease: сдвигов импульса запроса / вторых сбросов', ('req_pulse.offsets', 'req_pulse.second_resets')),
        ('запрос снят в sQuiesce / sDrain / sIso / sRelease', ('req_drop.sQuiesce', 'req_drop.sDrain', 'req_drop.sIso', 'req_drop.sRelease')),
        ('Release при удержанном Probe: той же / другой строки', ('rel_under_probe.same_line', 'rel_under_probe.other_line')),
        ('поток Probe: последовательностей / Probe в sQuiesce / самый долгий sQuiesce', ('storm.seqs', 'storm.probes_in_sQuiesce', 'storm.max_sQuiesce')),
        ('store принят в последнем такте перед блокировкой / тактов блокировки', ('s18.accepted_before_the_block', 's18.window_cycles')),
    ]
    rows = [['Покрытие (сумма по длинному прогону)', 'FULL', 'KEEP']]
    for label, keys in cov:
        cells = []
        for c in R.CFGS:
            d = C.cov.get(c)
            cells.append(' / '.join(str(d[k]) if k in d else '—' for k in keys) if d else ND)
        rows.append([label] + cells)
    s.append(table(rows, [3.4, 1.3, 1.3]))
    s.append(cap('Нули и «—» — там, где режим по построению не даёт такого события.'))

    # ---- 10.5 CoupledL2
    s.append(H(2, '10.5. Release при удержанном Probe: RTL CoupledL2'))
    s.append(P('От этого зависит, что sDrain кончается: B уже закрыт, а Release ещё может стартовать. Проверено на RTL '
               'CoupledL2 (уменьшенная конфигурация: 4 пути × 32 набора, один банк, предвыборка выключена) с ответчиком CHI. '
               'Q1 — та же строка; Q2 — другая строка набора; Q3 — MSHR заняты удержанными Probe; Q4 — вытеснение; Q5 — случайная '
               'смесь. Критерий: ReleaseAck не позже 500 тактов при `b_ready` = 0. `FAULT_HOLD_C` проверяет, что стенд это '
               'замечает; мутанта самого CoupledL2 нет.'))
    if C.cl2:
        agg = {}
        for cfg, case, seed, mut, res, detail in C.cl2['rows']:
            a_ = agg.setdefault(case, [0, 0, 0, 0])
            i = 2 if mut else 0
            a_[i] += 1
            a_[i + 1] += (res == 'PASS') if not mut else (res == 'FAIL')
        rows = [['Случай', 'прогонов PASS', 'с `FAULT_HOLD_C` упали']]
        for k in sorted(agg):
            v = agg[k]
            rows.append([k, '%d из %d' % (v[1], v[0]), '%d из %d' % (v[3], v[2]) if v[2] else '—'])
        s.append(table(rows, [1, 2, 3]))
        s.append(P(_script_line('Итого', C.cl2) + '.'))
    else:
        s.append(nores('Тест CoupledL2'))

    # ---- 10.6 RTL DCache
    s.append(H(2, '10.6. RTL-тест DCache'))
    s.append(P('RTL настоящей DCache (FULL и KEEP), гейт и контроллер из RTL (или модель с мутантом), модель L2 с директорией. '
               'D1–D16 — направленные случаи (незавершённые промахи, AMO, CBO, WFI с неотправленным Acquire, Probe в '
               'последнем такте sQuiesce и в первом sDrain, Release при удержанном Probe), R — случайная смесь.'))
    rd = C.rtl_dcache
    if rd and rd['summary']:
        sm = rd['summary']
        s.append(P('Прогонов дизайна PASS: %d из %d; мутантов поймано %d из %d.' % (sm[1], sm[0], sm[4], sm[3])))
    else:
        s.append(nores('RTL-тест DCache на нынешнем дизайне'))

    # ---- 10.7 tile and BEU
    s.append(H(2, '10.7. Тайл и BEU'))
    s.append(P('Тест тайла — RTL XSTile с заглушками XSCore и L2Top: все боковые выходы ядра читаются как 0 с первого такта '
               '`busy` (и `hartIsInReset` = 1), сброс ядра идёт после одного такта изоляции, каждый из трёх запросов работает сам; '
               'мутанты — правки `XSTile.sv`. Тест BEU — XSTile с настоящим L2Top: регистры BEU переживают сброс ядра, за '
               'последовательность не записывается ложная ошибка, прерывания BEU не маскируются, ошибки ECC от L2 записываются.'))
    for title, res in (('Тест изоляции тайла', C.tile), ('Тест BEU', C.beu)):
        if res:
            s.append(P(_script_line(title, res) + '.'))
        else:
            s.append(nores(title))

    s += found_and_gaps(C)
    s += waveforms(C)
    return s


def found_and_gaps(C):
    s = [H(2, '10.8. Что нашла сама проверка')]
    s += box('Ошибки стенда и критериев, исправленные по ходу', [
        '<b>Гонка `evict_v`</b> (SCEN 6, случай 9: Release при удержанном Probe): запрос стенда на вытеснение '
        'менялся на том же фронте, на котором его читала модель, и мог не дойти до неё. Теперь он ставится между фронтами, а '
        'случай без подтверждения вытеснения — ошибка.',
        '<b>S1 не смотрела на такт решения:</b> проверка DCache делалась только на входе в sIso, а запрос в последней ступени '
        'MainPipe к этому времени уходил, поэтому мутант `NO_L1_IDLE` молчал в 5 из 6 прогонов. Теперь DCache проверяется и в '
        'такте выхода из sDrain, мутант идёт на сидах, доходящих до этого случая.',
        '<b>Директория L2 в RTL-тесте DCache (FULL)</b> считалась устаревшей с `coreReset`, а гейт отвечает NtoN тактом раньше, '
        'с sIso: D9 и D10 ложно падали. Точка перенесена на вход в изоляцию.',
        '<b>Probe toT к грязной строке:</b> модель L2 того же теста принимала законный ProbeAckData TtoT за нарушение.',
        '<b>Проверка assert-а под freeze</b> (`elab_struct.py`) путала его условие с условиями соседних assert-ов и ложно падала.',
        '<b>Эквивалентность гейта TL-UL:</b> переменный сдвиг (`$shiftx`) давал в `abc` неопределённые значения, и миттер не '
        'запускался. Теперь они заменены свободными входами: доказательство идёт для любых их значений.',
        '<b>Критерий «мутант пойман» засчитывал ошибки компиляции и стенда.</b> Теперь `BUILD-FAILED` и прогоны только с '
        '`ERROR: bench:` (`BENCH-ONLY`) не считаются.',
        '<b>Сверка полной XSNoCTop с f2145ad</b> сначала дала расхождение в одном файле из 1730, `NewCSR.sv`. Туда зашиты SHA '
        'коммита и признак изменённого дерева `gitDirty`; у эталона он 1, у нас 0, и firtool ставит эту константу в другое '
        'место списка объявлений. Доказано пересборкой: с SHA и `gitDirty` эталона совпали все файлы. Сравнение больше не '
        'зависит от места этой одной строки, эталон не менялся.',
    ], 'why')
    s.append(H(2, '10.9. Что проверка НЕ покрывает'))
    s.extend(bullets([
        'FULL, `AcquirePerm BtoT`: потеря записи другого харта — модели однохартовые, HN нет.',
        'Метастабильность и иголки на входах запроса; RDC как временной анализ. Проверены только функциональные следствия.',
        'Ядро целиком (LSU, sbuffer, frontend); `SramedDataArray` (`enWPU = false` по умолчанию).',
        'Остаток 8.6: предвыборка L2, начатая до сброса, и удержанный Probe в KEEP.',
        'Поведение HN кластера и настоящий OpenLLC.',
        '`WFIClockGate` на исходниках ветки: из-за ошибки upstream XSNoCTop не собирается, проверка пробуждения — на '
        'исправленной копии (раздел 7).',
        'Сборка без `--reset-gen` (`debugOpts.ResetGen = false`).',
        'Тест CoupledL2: уменьшенная конфигурация, один банк, без предвыборки; мутанта дизайна нет (свойство чужого кода).',
    ]))
    return s


def waveforms(C):
    s = [PageBreak(), H(2, '10.10. Осциллограммы из моделирования')]
    s.append(P('Построены по VCD прогонов моделей (`doc/make_waves.sh`); это модели контроллера, гейтов, DCache и L2, а не RTL '
               'XiangShan. Ось — такты тестбенча. В дорожке B: светлая заливка — Probe предложен и не принят, зелёная — принят.'))
    items = [
        ('FULL: вся последовательность', waves.wave1, 'w1_full_scen1.vcd'),
        ('KEEP: Probe принят в последнем такте sQuiesce', waves.wave2, 'w2_keep_case5.vcd'),
        ('KEEP: Probe в первом такте sDrain держится весь сброс', waves.wave3, 'w3_keep_case4.vcd'),
        ('KEEP: опережение изоляции и установка сброса', waves.wave4, 'w3_keep_case4.vcd'),
    ]
    for i, (title, fn_, fname) in enumerate(items):
        s.append(H(3, 'Диаграмма %d. %s' % (i + 1, title)))
        r = fn_()
        if r:
            s.append(r[0])
            s.append(cap('По `%s`: %s.' % (fname, r[1])))
        else:
            s.append(nores('Осциллограмма `%s`' % fname))
    return s

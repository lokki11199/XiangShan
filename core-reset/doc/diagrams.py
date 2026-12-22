"""Block diagrams and sequence diagrams of the document (reportlab.graphics). All text is Russian, DejaVu Sans."""
from reportlab.graphics.shapes import Drawing, Line, Polygon, Rect, String, Group
from reportlab.lib import colors

from pdflib import CONTENT_W

F = 'DejaVu'
FB = 'DejaVu-Bold'
FM = 'DejaVuMono'
INK = colors.HexColor('#1f2328')
GREY = colors.HexColor('#6b7280')
LGREY = colors.HexColor('#d5d8dc')
BLUE = colors.HexColor('#2a5db0')
GREEN = colors.HexColor('#1f7a35')
RED = colors.HexColor('#b3261e')
ORANGE = colors.HexColor('#c77a0a')
PURPLE = colors.HexColor('#6b3fa0')
F_BLUE = colors.HexColor('#e6eefb')
F_GREEN = colors.HexColor('#e4f4e8')
F_RED = colors.HexColor('#fdeaea')
F_ORANGE = colors.HexColor('#fff1d9')
F_GREY = colors.HexColor('#f0f1f3')
F_PURPLE = colors.HexColor('#efe8f8')


class Cv:
    def __init__(self, w, h):
        self.d = Drawing(w, h)
        self.w, self.h = w, h

    def text(self, x, y, s, fs=7, anchor='start', color=INK, bold=False, font=None):
        self.d.add(String(x, y, s, fontName=font or (FB if bold else F), fontSize=fs, fillColor=color,
                          textAnchor=anchor))

    def lines(self, x, y, ss, fs=7, lead=None, anchor='start', color=INK, bold=False):
        lead = lead or fs * 1.25
        for i, s in enumerate(ss):
            self.text(x, y - i * lead, s, fs, anchor, color, bold)

    def box(self, x, y, w, h, txt='', fill=F_GREY, stroke=GREY, fs=7, bold=False, dash=None, color=INK, sw=0.8,
            top=False):
        r = Rect(x, y, w, h, rx=3, ry=3, fillColor=fill, strokeColor=stroke, strokeWidth=sw)
        if dash:
            r.strokeDashArray = dash
        self.d.add(r)
        if txt:
            ss = txt if isinstance(txt, list) else [txt]
            lead = fs * 1.25
            if top:
                y0 = y + h - fs - 2
            else:
                y0 = y + h / 2 + (len(ss) - 1) * lead / 2 - fs * 0.33
            for i, s in enumerate(ss):
                self.text(x + w / 2, y0 - i * lead, s, fs, 'middle', color, bold and i == 0)

    def line(self, x1, y1, x2, y2, color=GREY, w=0.8, dash=None):
        ln = Line(x1, y1, x2, y2, strokeColor=color, strokeWidth=w)
        if dash:
            ln.strokeDashArray = dash
        self.d.add(ln)

    def arrow(self, x1, y1, x2, y2, color=GREY, w=0.9, dash=None, both=False, head=3.6):
        import math
        self.line(x1, y1, x2, y2, color, w, dash)
        for (xa, ya, xb, yb) in ([(x1, y1, x2, y2)] + ([(x2, y2, x1, y1)] if both else [])):
            ang = math.atan2(yb - ya, xb - xa)
            for s in (+1, -1):
                pass
            p1 = (xb - head * math.cos(ang - 0.4), yb - head * math.sin(ang - 0.4))
            p2 = (xb - head * math.cos(ang + 0.4), yb - head * math.sin(ang + 0.4))
            self.d.add(Polygon([xb, yb, p1[0], p1[1], p2[0], p2[1]], fillColor=color, strokeColor=color,
                               strokeWidth=0.3))


# ------------------------------------------------------------------------------------------------ tile structure
def tile_structure():
    W, H = CONTENT_W, 345
    c = Cv(W, H)
    c.box(0, 70, 150, 270, fill=colors.white, stroke=RED, dash=[4, 3], sw=1)
    c.text(75, 328, 'XSCore: домен сброса ядра', 7.2, 'middle', RED, True)
    items = [(292, 'Frontend: ICache', 'Get на l1i'), (254, 'Frontend: выборка из MMIO', 'Get на i_mmio'),
             (216, 'MemBlock: PTW / L2TLB', 'Get на ptw'), (178, 'Uncache (MMIO данных)', 'запросы на d_mmio'),
             (140, 'Регистры ICache ctrl', 'менеджер в ядре')]
    for y, t1, t2 in items:
        c.box(8, y, 134, 31, [t1, t2], fill=F_GREY, fs=6.6)
    c.box(8, 76, 134, 58, ['DCache (L1D): MainPipe,', 'MissQueue, WritebackQueue,', 'ProbeQueue',
                           '(KEEP: meta, error, теги —', 'на сбросе тайла)'], fill=F_BLUE, stroke=BLUE, fs=6.4, bold=True)
    gx, gw = 188, 100
    gates = [(292, 'гейт l1i', 'early'), (254, 'гейт i_mmio', 'early'), (216, 'гейт ptw', 'early'),
             (178, 'гейт d_mmio', 'early'), (140, 'гейт icachectrl', 'не early; ядро = менеджер')]
    for y, t1, t2 in gates:
        c.box(gx, y, gw, 31, [t1, t2], fill=F_ORANGE, stroke=ORANGE, fs=6.6, bold=True)
    c.box(gx, 76, gw, 58, ['гейт l1d (TL-C)', 'не early;', 'answerProbes в FULL:', 'ProbeAck NtoN'],
          fill=F_ORANGE, stroke=ORANGE, fs=6.6, bold=True)
    c.text(gx + gw / 2, 328, 'домен тайла: TLQuiesceGate × 6', 7.0, 'middle', ORANGE, True)
    c.box(330, 70, 152, 270, fill=colors.white, stroke=GREEN, sw=1)
    c.text(406, 328, 'L2Top: работает всё время', 7.2, 'middle', GREEN, True)
    c.box(338, 232, 136, 84, ['CoupledL2', 'директория: состояние', 'и бит клиента', 'MSHR, SinkC, SourceB'],
          fill=F_GREEN, stroke=GREEN, fs=6.6, bold=True)
    c.box(338, 140, 136, 82, ['MMIO-крестовина и мост', 'MMIOBridge → CHI', 'адреса icachectrl → ядро',
                              'BEU: с ядром не сбрасывается'], fill=F_GREEN, stroke=GREEN, fs=6.4)
    c.box(338, 78, 136, 50, ['CHI-порт к HN', 'кредиты, LINKACTIVE', 'сброса не видят'], fill=F_GREEN, stroke=GREEN,
          fs=6.4)
    for y in (307, 269, 231, 193, 155, 105):
        c.arrow(142, y, gx, y, BLUE, both=True)
    c.text(165, 109, 'ABCDE', 5.6, 'middle', BLUE)
    c.arrow(gx + gw, 307, 330, 296, BLUE, both=True)
    c.arrow(gx + gw, 269, 330, 190, BLUE, both=True)
    c.arrow(gx + gw, 231, 330, 262, BLUE, both=True)
    c.arrow(gx + gw, 193, 330, 170, BLUE, both=True)
    c.arrow(gx + gw, 105, 330, 280, BLUE, both=True)
    c.arrow(330, 155, gx + gw, 155, BLUE)
    c.box(96, 2, 278, 62, ['CoreResetCtrl (домен тайла)', 'sIdle → sQuiesce → sDrain → sIso → sReset → sRelease',
                           'выходы: busy, drain, isolate, coreReset',
                           'входы: req (3 синхронизатора), missIdle, idle,', 'coreInReset, earlyQuiet, gatesQuiet'],
          fill=F_RED, stroke=RED, fs=6.2, bold=True)
    c.arrow(234, 64, 234, 76, RED, both=True)
    c.text(240, 67, 'block, isolate ↓   quiet ↑', 5.6, 'start', RED)
    c.arrow(96, 33, 62, 33, RED)
    c.arrow(62, 33, 62, 70, RED)
    c.text(4, 58, 'coreReset → ResetGen', 5.6, 'start', RED)
    c.text(4, 14, 'L1ResetIO: block, freeze ↓', 5.6, 'start', RED)
    c.text(4, 6, 'missIdle, idle ↑', 5.6, 'start', RED)
    c.box(386, 4, 96, 56, ['XSTile: mask()', 'всех прочих', 'выходов ядра', 'по busy'], fill=F_PURPLE,
          stroke=PURPLE, fs=6.4, bold=True)
    c.arrow(374, 32, 386, 32, PURPLE)
    return c.d


# ------------------------------------------------------------------------------------------------ CoreResetCtrl FSM
def _circle(c, cx, cy, n):
    from reportlab.graphics.shapes import Circle
    c.d.add(Circle(cx, cy, 5.2, fillColor=colors.white, strokeColor=INK, strokeWidth=0.7))
    c.text(cx, cy - 2, str(n), 6.4, 'middle', INK, True)


def fsm_ctrl():
    W, H = CONTENT_W, 235
    c = Cv(W, H)
    bw, gap = 66, 15
    xs = [2 + i * (bw + gap) for i in range(6)]
    names = ['sIdle', 'sQuiesce', 'sDrain', 'sIso', 'sReset', 'sRelease']
    sub = [['ядро работает', 'busy = 0'],
           ['busy = 1; A', 'некогерентных', 'закрыт; DCache', 'заблокирована;', 'B открыт'],
           ['drain = 1;', 'A и B l1d', 'закрыты;', 'ждёт пустоту'],
           ['isolate = 1;', 'сброса ещё', 'нет; ровно', 'один такт'],
           ['coreReset = 1;', 'не меньше', 'rstCycles и', 'пока req'],
           ['coreReset = 0;', 'isolate', 'держится; ждёт', 'frontend']]
    fills = [F_GREEN, F_BLUE, F_ORANGE, F_PURPLE, F_RED, F_PURPLE]
    c.text(W / 2, H - 9, 'CoreResetCtrl: 6 состояний', 7.6, 'middle', INK, True)
    ytop = H - 116
    for x, n, sb, f in zip(xs, names, sub, fills):
        c.box(x, ytop, bw, 84, [n] + sb, fill=f, stroke=GREY, fs=6.0, bold=True, top=True)
    for i in range(5):
        c.arrow(xs[i] + bw, ytop + 42, xs[i + 1], ytop + 42, INK, 1.0)
        _circle(c, xs[i] + bw + gap / 2, ytop + 53, i + 1)
    yb = ytop - 14
    c.line(xs[5] + bw / 2, ytop, xs[5] + bw / 2, yb, INK, 1.0)
    c.line(xs[5] + bw / 2, yb, xs[0] + bw / 2, yb, INK, 1.0)
    c.arrow(xs[0] + bw / 2, yb, xs[0] + bw / 2, ytop, INK, 1.0)
    _circle(c, (xs[0] + xs[5] + bw) / 2 + 40, yb, 6)
    yc = ytop + 94
    c.line(xs[5] + bw / 2, ytop + 84, xs[5] + bw / 2, yc, GREY, 0.9, [3, 2])
    c.line(xs[5] + bw / 2, yc, xs[4] + bw / 2, yc, GREY, 0.9, [3, 2])
    c.arrow(xs[4] + bw / 2, yc, xs[4] + bw / 2, ytop + 84, GREY, 0.9, [3, 2])
    c.text((xs[4] + xs[5] + bw) / 2, yc + 3, '7: req в sRelease', 6.0, 'middle', GREY)
    leg = ['1  req: busy := 1',
           '2  missIdle && earlyQuiet: у ядра нет ни одного открытого запроса A',
           '3  gatesQuiet && idle в одном такте: isolate := 1',
           '4  безусловно на следующем такте: coreReset := 1, cnt := 0',
           '5  cnt == rstCycles (100) && !req: coreReset := 0',
           '6  !req && !coreInReset && !coreReset: isolate, busy := 0',
           '7  req (даже один такт): coreReset := 1, cnt := 0; busy и isolate не снимаются']
    y = yb - 14
    for t in leg:
        c.text(4, y, t, 6.4)
        y -= 9
    return c.d


# ------------------------------------------------------------------------------------------------ phases timeline
def phases_timeline():
    W, H = CONTENT_W, 262
    c = Cv(W, H)
    x0 = 112
    cols = [('sIdle', 36), ('sQuiesce', 70), ('sDrain', 40), ('sIso', 26), ('sReset', 100), ('sRelease', 44)]
    tot = sum(w for _, w in cols)
    sc = (W - x0 - 4) / tot
    xs = []
    x = x0
    for n, w in cols:
        xs.append((x, w * sc, n))
        x += w * sc
    ylab = H - 15
    for (x, w, n), fl in zip(xs, [F_GREEN, F_BLUE, F_ORANGE, F_PURPLE, F_RED, F_PURPLE]):
        c.box(x, ylab, w, 14, n, fill=fl, fs=6.4, bold=True)
    rows = [
        ('A l1i, ptw, i_mmio, d_mmio', [(0, 1, 'открыт', F_GREEN), (1, 6, 'закрыт (block = busy)', F_RED)]),
        ('A l1d, A icachectrl', [(0, 2, 'открыт', F_GREEN), (2, 6, 'закрыт (drain, потом isolate)', F_RED)]),
        ('B (Probe), FULL', [(0, 2, 'открыт', F_GREEN), (2, 3, 'держится', F_ORANGE),
                             (3, 6, 'гейт: ProbeAck NtoN', F_PURPLE)]),
        ('B (Probe), KEEP', [(0, 2, 'открыт', F_GREEN), (2, 6, 'держится в L2', F_ORANGE)]),
        ('DCache', [(0, 1, 'работает', F_GREEN), (1, 4, 'block = busy', F_BLUE), (4, 5, 'в сбросе', F_RED),
                    (5, 6, 'выход', F_ORANGE)]),
        ('ядро', [(0, 1, 'работает', F_GREEN), (1, 4, 'работает, наружу нового нет', F_BLUE),
                  (4, 5, 'в сбросе', F_RED), (5, 6, 'выход', F_ORANGE)]),
        ('busy = hartIsInReset, маски', [(0, 1, '0', F_GREY), (1, 6, '1', F_PURPLE)]),
        ('isolate = freeze (KEEP)', [(0, 3, '0', F_GREY), (3, 6, '1', F_PURPLE)]),
        ('условие выхода', [(1, 2, 'missIdle && earlyQuiet', F_GREY), (2, 3, 'gatesQuiet && idle', F_GREY),
                            (3, 4, '1 такт', F_GREY), (4, 5, '>= 100 && !req', F_GREY), (5, 6, 'frontend', F_GREY)]),
    ]
    y = ylab - 22
    for label, segs in rows:
        c.text(x0 - 4, y + 5, label, 6.2, 'end')
        for a, b, t, fl in segs:
            xa, wa = xs[a][0], sum(xs[k][1] for k in range(a, b))
            c.box(xa + 0.5, y, wa - 1, 18, t, fill=fl, stroke=LGREY, fs=5.5)
        y -= 24
    c.text(W / 2, 4, 'ширина столбцов условная; sReset длится не меньше rstCycles + 1 тактов и до снятия запроса', 6,
           'middle', GREY)
    return c.d


# ------------------------------------------------------------------------------------------------ sequence diagrams
def sequence(title, parts, steps, H=None, colw=None):
    n = len(parts)
    height = 28
    for s in steps:
        height += {'phase': 16, 'msg': 14, 'note': 22, 'note2': 32}[s[0]]
    W = CONTENT_W
    c = Cv(W, height + 20)
    left = 55
    xs = [left + (W - 2 * left) * i / (n - 1) for i in range(n)]
    c.text(W / 2, height + 8, title, 7.4, 'middle', INK, True)
    top = height - 4
    for x, p in zip(xs, parts):
        c.box(x - 46, top - 16, 92, 18, p, fill=F_BLUE, stroke=BLUE, fs=6.2, bold=True)
        c.line(x, top - 16, x, 6, GREY, 0.6, [2, 2])
    y = top - 26
    for s in steps:
        if s[0] == 'phase':
            c.box(4, y - 10, W - 8, 12, s[1], fill=colors.HexColor('#e6e8eb'), stroke=LGREY, fs=6.4, bold=True)
            y -= 16
        elif s[0] == 'msg':
            _, i, j, t, col, dash = s
            col = col or INK
            if i == j:
                wd = 8 + 3.15 * len(t)
                x0 = min(max(xs[i] - wd / 2, 4), W - wd - 4)
                c.box(x0, y - 8, wd, 11, t, fill=colors.white, stroke=col, fs=5.7)
            else:
                c.arrow(xs[i], y - 2, xs[j], y - 2, col, 0.9, dash)
                mx = (xs[i] + xs[j]) / 2
                c.text(mx, y + 1.2, t, 5.9, 'middle', col)
            y -= 14
        elif s[0] == 'note':
            _, i, t, fl = s
            ss = t if isinstance(t, list) else [t]
            wd = 170
            x = min(max(xs[i] - wd / 2, 4), W - wd - 4)
            c.box(x, y - 14, wd, 18, ss, fill=fl, stroke=LGREY, fs=5.8)
            y -= 22
        elif s[0] == 'note2':
            _, i, t, fl = s
            wd = 190
            x = min(max(xs[i] - wd / 2, 4), W - wd - 4)
            c.box(x, y - 24, wd, 28, t, fill=fl, stroke=LGREY, fs=5.8)
            y -= 32
    return c.d


PARTS = ['Debug Module / кластер', 'CoreResetCtrl', 'DCache (L1D)', 'гейты', 'L2 / HN']


def _seq(keep):
    S = [
        ('phase', '1. запрос и sQuiesce: DCache заблокирована и доводит начатое'),
        ('msg', 0, 1, 'запрос = 1; busy = 1', BLUE, None),
        ('msg', 1, 3, 'A l1i, ptw, i_mmio, d_mmio закрыт', RED, None),
        ('msg', 1, 2, 'block: нет store, AMO, CMO, новых промахов', RED, None),
        ('msg', 4, 2, 'Probe (B открыт); Grant, ReleaseAck начатого', GREEN, None),
        ('msg', 2, 4, 'ProbeAck(Data), GrantAck, Release(Data)', GREEN, None),
        ('msg', 2, 1, 'missIdle; гейты: earlyQuiet', PURPLE, [2, 2]),
        ('phase', '2. sDrain: A и B l1d закрыты'),
        ('msg', 1, 3, 'drain = 1', RED, None),
        ('msg', 4, 3, 'Probe предложен: не взят, ждёт', GREEN, [3, 2]),
        ('msg', 2, 1, 'idle; гейты: gatesQuiet', PURPLE, [2, 2]),
        ('phase', '3. sIso: ровно один такт, изоляция есть, сброса нет'),
        ('msg', 1, 3, 'isolate = 1: все каналы всех гейтов закрыты', RED, None),
    ]
    if keep:
        S += [
            ('msg', 1, 2, 'freeze = 1: нет обращений к массивам', RED, None),
            ('phase', '4. sReset (не меньше 100 тактов и пока держат запрос)'),
            ('msg', 1, 1, 'coreReset = 1; meta, error, теги целы', RED, None),
            ('msg', 4, 3, 'Probe к строке L1D ждёт в L2 (снуп HN ждёт)', GREEN, [3, 2]),
            ('phase', '5. sRelease и выход'),
            ('msg', 1, 1, 'coreReset = 0; ждёт frontend', RED, None),
            ('msg', 1, 3, 'isolate = drain = 0; busy = 0', RED, None),
            ('msg', 3, 2, 'удержанный Probe доходит до DCache', GREEN, None),
            ('msg', 2, 4, 'ProbeAck(Data) из сохранённой L1D', GREEN, None),
        ]
    else:
        S += [
            ('msg', 3, 4, 'ProbeAck NtoN от гейта (уже в sIso)', GREEN, None),
            ('phase', '4. sReset (не меньше 100 тактов и пока держат запрос)'),
            ('msg', 1, 1, 'coreReset = 1; L1D сбрасывается', RED, None),
            ('msg', 4, 3, 'Probe', GREEN, None),
            ('msg', 3, 4, 'ProbeAck NtoN, по одному', GREEN, None),
            ('phase', '5. sRelease и выход'),
            ('msg', 1, 1, 'coreReset = 0; ждёт frontend', RED, None),
            ('msg', 1, 3, 'isolate = 0; busy = 0', RED, None),
            ('msg', 2, 4, 'первые обращения ядра — промахи', GREEN, None),
        ]
    return sequence('Последовательность %s' % ('KEEP (CoreResetKeepL1 = true)' if keep
                                               else 'FULL (по умолчанию)'), PARTS, S)


def seq_full():
    return _seq(False)


def seq_keep():
    return _seq(True)


# ------------------------------------------------------------------------------------------------ timing of the isolation lead
def iso_lead_timing():
    """cycle diagram of DESIGN 2.3: T-1, T, T+1, T+2 ... X, X+1 ... U, U+1"""
    W, H = CONTENT_W, 215
    c = Cv(W, H)
    x0, x1 = 130, W - 6
    cols = ['T-1', 'T', 'T+1', 'T+2', '...', 'X', 'X+1', '...', 'U', 'U+1']
    n = len(cols)
    cw = (x1 - x0) / n

    def X(i):
        return x0 + cw * i
    for i, t in enumerate(cols):
        c.text(X(i) + cw / 2, H - 12, t, 6.6, 'middle', INK, True)
        c.line(X(i), 8, X(i), H - 18, LGREY, 0.4)
    c.line(X(n), 8, X(n), H - 18, LGREY, 0.4)
    rows = ['state', 'gatesQuiet && idle', 'isolate (рег.)', 'coreReset (рег.)', 'сброс внутри XSCore',
            'coreInReset', 'req']
    ys = {}
    y = H - 40
    for r in rows:
        ys[r] = y
        c.text(x0 - 5, y + 3, r, 6.3, 'end')
        y -= 25
    state = [(0, 2, 'sDrain', F_ORANGE), (2, 3, 'sIso', F_PURPLE), (3, 6, 'sReset', F_RED),
             (6, 9, 'sRelease', F_PURPLE), (9, 10, 'sIdle', F_GREEN)]
    for a, b, t, fl in state:
        c.box(X(a) + 0.5, ys['state'] - 3, (b - a) * cw - 1, 14, t, fill=fl, stroke=LGREY, fs=6)

    def lvl(r, a, b, color, lab=''):
        c.box(X(a) + 0.5, ys[r] - 1, (b - a) * cw - 1, 9, lab, fill=color, stroke=GREY, sw=0.4, fs=5.6)
    lvl('gatesQuiet && idle', 1, 2, F_GREEN, '1')
    lvl('isolate (рег.)', 2, 9, F_PURPLE, '1')
    lvl('coreReset (рег.)', 3, 6, F_RED, '1')
    lvl('сброс внутри XSCore', 3, 8, F_ORANGE, 'асинхронно ↑ … синхронно ↓ (ResetGen)')
    lvl('coreInReset', 3, 8, F_ORANGE, '1')
    lvl('req', 0, 5, F_BLUE, '1 … 0')
    c.text(X(1) + cw / 2, ys['gatesQuiet && idle'] - 11, 'такт решения', 5.6, 'middle', GREY)
    c.text(X(2) + cw / 2, ys['isolate (рег.)'] - 11, 'опережение', 5.6, 'middle', GREY)
    c.text(X(8) + cw / 2, ys['coreInReset'] - 11, 'coreInReset = 0', 5.6, 'middle', GREY)
    c.text(W / 2, 1, 'фронт T → T+1 ставит isolate; фронт T+1 → T+2 ставит coreReset; фронт U → U+1 снимает isolate и busy',
           6, 'middle', GREY)
    return c.d

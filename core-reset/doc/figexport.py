"""Writes a figure of figrec.py (the list of shapes) as an editable .drawio file and as a standalone .svg file.
Both are the shapes of the PDF drawing, scaled by S; reportlab's y axis (up) is flipped."""
import math
import re
from xml.sax.saxutils import escape, quoteattr

from reportlab.pdfbase.pdfmetrics import stringWidth

S = 2.0                                                  # drawio / SVG units per PDF point
FONT = 'Arial'
SVG_FONT = "Arial, Helvetica, 'Liberation Sans', 'DejaVu Sans', sans-serif"
EPS = 0.6                                                # "a line end is on the border of a block", points


def num(x):
    s = '%.2f' % x
    s = s.rstrip('0').rstrip('.')
    return '0' if s == '-0' else s


def num5(x):
    return ('%.5f' % x).rstrip('0').rstrip('.')


def width(t):
    return stringWidth(t['s'], 'DejaVu-Bold' if t['bold'] else 'DejaVu', t['fs'])


def text_center(t):
    """centre of a free text in figure coordinates"""
    dx = {'start': width(t) / 2, 'middle': 0, 'end': -width(t) / 2}[t['anchor']]
    return t['x'] + dx, t['y'] + 0.35 * t['fs']


def midpoint(pts):
    """the point at half of the length of a polyline: where drawio puts the label of an edge"""
    seg = [math.dist(a, b) for a, b in zip(pts, pts[1:])]
    half = sum(seg) / 2
    for (a, b), n in zip(zip(pts, pts[1:]), seg):
        if half <= n and n:
            k = half / n
            return a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k
        half -= n
    return pts[-1]


def html_text(s):
    s = escape(s)
    return re.sub(r' {2,}', lambda m: '&nbsp;' * len(m.group(0)), s)


def value_of(lines):
    return '<br>'.join('<b>%s</b>' % html_text(t['s']) if t['bold'] else html_text(t['s']) for t in lines)


def style(items):
    return ''.join('%s;' % k if v is None else '%s=%s;' % (k, v) for k, v in items)


def font(t):
    return [('fontFamily', FONT), ('fontSize', num(t['fs'] * S)), ('fontColor', t['color'])]


def dashes(op):
    if not op.get('dash'):
        return []
    return [('dashed', 1), ('fixDash', 1), ('dashPattern', ' '.join(num(d * S) for d in op['dash']))]


def merged(ops):
    """The timing diagrams draw one rectangle per cycle. Adjacent plain rectangles of one lane (no text; no border of
    another colour, or marked 'merge': then the cycle strokes of the PDF are left out) are one segment, so that the
    files stay editable."""
    out, last = [], {}
    for o in ops:
        if o['t'] == 'rect' and o['group'] is not None and not o['lines'] \
                and (o['fill'] == o['stroke'] or o.get('merge')):
            key = (o['group'], o['y'], o['h'], o['fill'], o['sw'])
            prev = last.get(key)
            if prev is not None and -0.01 <= o['x'] - (prev['x'] + prev['w']) <= 0.01:
                prev['w'] = o['x'] + o['w'] - prev['x']
                continue
            o = dict(o)
            last[key] = o
        out.append(o)
    return out


# ------------------------------------------------------------------------------------------------ drawio
class Drawio:
    def __init__(self, name, w, h, ops):
        self.name, self.w, self.h, self.ops = name, w, h, ops
        self.n = 1
        self.blocks = [o for o in ops if o['t'] == 'rect']
        # lifelines of a sequence diagram: the header block and its line are one shape
        self.life = {id(o['lifeline']): o for o in ops if o.get('lifeline')}
        self.ids = {}
        for o in ops:
            if o['t'] == 'rect':
                self.ids[id(o)] = self.new_id()

    def new_id(self):
        self.n += 1
        return 'c%d' % self.n

    def X(self, x, org):
        return x * S - org[0]

    def Y(self, y, org):
        return (self.h - y) * S - org[1]

    def cell(self, cid, value, sty, parent, geo, extra=''):
        return ('        <mxCell id="%s" value=%s style=%s %sparent="%s">\n          %s\n        </mxCell>'
                % (cid, quoteattr(value), quoteattr(sty), extra, parent, geo))

    def geo(self, x, y, w, h, more=''):
        return '<mxGeometry x="%s" y="%s" width="%s" height="%s" %sas="geometry" />' % (num(x), num(y), num(w), num(h), more)

    def rect(self, o, parent, org):
        sty = [('html', 1), ('rounded', 1 if o['rx'] else 0)]
        if o['rx']:
            sty += [('absoluteArcSize', 1), ('arcSize', num(2 * o['rx'] * S))]
        sty += [('fillColor', o['fill']), ('strokeColor', o['stroke']), ('strokeWidth', num(o['sw'] * S))] + dashes(o)
        h = o['h']
        line = self.life.get(id(o))
        if line:
            h = o['y'] + o['h'] - line['pts'][-1][1]
            sty = [('shape', 'umlLifeline'), ('perimeter', 'lifelinePerimeter'), ('size', num(o['h'] * S)),
                   ('container', 0), ('collapsible', 0), ('dropTarget', 0), ('recursiveResize', 0),
                   ('lifelineDashed', 1), ('lifelineColor', line['color']),
                   # this shape multiplies the dash pattern by the width of the outline
                   ('dashPattern', ' '.join(num(d / o['sw']) for d in line['dash']))] + sty
        if o['lines']:
            sty += font(o['lines'][0]) + [('align', 'center'), ('verticalAlign', 'top' if o.get('top') else 'middle'),
                                          ('spacing', 0)]
        return self.cell(self.ids[id(o)], value_of(o['lines']), style(sty), parent,
                         self.geo(self.X(o['x'], org), self.Y(o['y'] + o['h'], org), o['w'] * S, h * S),
                         'vertex="1" ')

    def text(self, o, parent, org):
        w = width(o) * S + 4
        h = o['fs'] * 1.4 * S
        cx, cy = text_center(o)
        align = {'start': 'left', 'middle': 'center', 'end': 'right'}[o['anchor']]
        x = self.X(o['x'], org) - {'start': 0, 'middle': w / 2, 'end': w}[o['anchor']]
        sty = [('text', None), ('html', 1)] + font(o) + [('fontStyle', 1 if o['bold'] else 0), ('align', align),
               ('verticalAlign', 'middle'), ('spacing', 0), ('fillColor', 'none'), ('strokeColor', 'none')]
        return self.cell(self.new_id(), html_text(o['s']), style(sty), parent,
                         self.geo(x, self.Y(cy, org) - h / 2, w, h), 'vertex="1" ')

    def anchor(self, p, prefix):
        """the block a line end touches (the smallest one), as source / target of the edge"""
        x, y = p
        for head in self.blocks:                          # an end on a lifeline sticks to it, at its height
            line = self.life.get(id(head))
            if line and abs(x - line['pts'][0][0]) < EPS:
                top, bottom = head['y'] + head['h'], line['pts'][-1][1]
                if bottom - EPS <= y <= top + EPS:
                    return self.ids[id(head)], [(prefix + 'X', '0.5'), (prefix + 'Y', num5((top - y) / (top - bottom))),
                                                (prefix + 'Dx', 0), (prefix + 'Dy', 0), (prefix + 'Perimeter', 0)]
        best = None
        for b in self.blocks:
            x0, x1, y0, y1 = b['x'], b['x'] + b['w'], b['y'], b['y'] + b['h']
            inx, iny = x0 - EPS <= x <= x1 + EPS, y0 - EPS <= y <= y1 + EPS
            if (inx and (abs(y - y0) < EPS or abs(y - y1) < EPS)) or (iny and (abs(x - x0) < EPS or abs(x - x1) < EPS)):
                if best is None or b['w'] * b['h'] < best['w'] * best['h']:
                    best = b
        if best is None:
            return None, []
        fx = min(1, max(0, (x - best['x']) / best['w']))
        fy = min(1, max(0, (best['y'] + best['h'] - y) / best['h']))
        return self.ids[id(best)], [(prefix + 'X', num(round(fx, 4))), (prefix + 'Y', num(round(fy, 4))),
                                    (prefix + 'Dx', 0), (prefix + 'Dy', 0), (prefix + 'Perimeter', 0)]

    def edge(self, o, parent, org):
        out = []
        cid = self.new_id()
        pts = o['pts']
        sty = [('edgeStyle', 'none'), ('html', 1), ('rounded', 0), ('strokeColor', o['color']),
               ('strokeWidth', num(o['sw'] * S))] + dashes(o)
        for end, on in (('end', o['end']), ('start', o['start'])):
            sty += [(end + 'Arrow', 'block' if on else 'none')]
            if on:
                sty += [(end + 'Fill', 1), (end + 'Size', num(o['head'] * S * 0.55))]
        extra = 'edge="1" '
        if o['link']:
            for p, key, pre in ((pts[0], 'source', 'exit'), (pts[-1], 'target', 'entry')):
                bid, s = self.anchor(p, pre)
                if bid:
                    extra += '%s="%s" ' % (key, bid)
                    sty += s
        mx, my = midpoint(pts)
        labels = [l for l in o['labels'] if l['t'] == 'text']
        value, offset = '', ''
        if labels:
            first = labels[0]
            value = html_text(first['s'])
            sty += font(first) + [('fontStyle', 1 if first['bold'] else 0), ('labelBackgroundColor', 'none'),
                                  ('align', 'center'), ('verticalAlign', 'middle')]
            cx, cy = text_center(first)
            offset = '\n            <mxPoint x="%s" y="%s" as="offset" />' % (num((cx - mx) * S), num((my - cy) * S))
        point = lambda p, name: '<mxPoint x="%s" y="%s"%s />' % (num(self.X(p[0], org)), num(self.Y(p[1], org)), name)
        way = ''
        if len(pts) > 2:
            way = '\n            <Array as="points">%s</Array>' % ''.join(point(p, '') for p in pts[1:-1])
        geo = ('<mxGeometry relative="1" as="geometry">\n            %s\n            %s%s%s\n          </mxGeometry>'
               % (point(pts[0], ' as="sourcePoint"'), point(pts[-1], ' as="targetPoint"'), way, offset))
        out.append(self.cell(cid, value, style(sty), parent, geo, extra))
        # further labels of the edge (circled numbers) are its children: they move with it
        for l in o['labels']:
            if l['t'] == 'circle':
                r = l['r']
                sty = [('ellipse', None), ('html', 1), ('fillColor', l['fill']), ('strokeColor', l['stroke']),
                       ('strokeWidth', num(l['sw'] * S)), ('connectable', 0), ('spacing', 0)]
                if l['lines']:
                    sty += font(l['lines'][0])
                geo = ('<mxGeometry width="%s" height="%s" relative="1" as="geometry">\n            '
                       '<mxPoint x="%s" y="%s" as="offset" />\n          </mxGeometry>'
                       % (num(2 * r * S), num(2 * r * S), num((l['cx'] - r - mx) * S), num((my - l['cy'] - r) * S)))
                out.append(self.cell(self.new_id(), value_of(l['lines']), style(sty), cid, geo, 'vertex="1" '))
        for l in labels[1:]:
            out.append(self.text(l, parent, org))
        return out

    def bbox(self, o):
        """in drawio coordinates"""
        if o['t'] == 'rect':
            xs, ys = [o['x'], o['x'] + o['w']], [o['y'], o['y'] + o['h']]
        elif o['t'] == 'text':
            cx, cy = text_center(o)
            xs, ys = [cx - width(o) / 2, cx + width(o) / 2], [cy - 0.7 * o['fs'], cy + 0.7 * o['fs']]
        else:
            xs, ys = [p[0] for p in o['pts']], [p[1] for p in o['pts']]
        return min(xs) * S, (self.h - max(ys)) * S, max(xs) * S, (self.h - min(ys)) * S

    def emit(self, o, parent, org):
        if o.get('lifeline'):
            return []                                      # part of the shape of its header
        if o['t'] == 'rect':
            return [self.rect(o, parent, org)]
        if o['t'] == 'text':
            return [self.text(o, parent, org)]
        return self.edge(o, parent, org)

    def build(self):
        groups = {}
        for o in self.ops:
            if o['group'] is not None:
                groups.setdefault(o['group'], []).append(o)
        cells, done = [], set()
        for o in self.ops:
            g = o['group']
            if g is None or len(groups[g]) < 2:
                cells += self.emit(o, '1', (0, 0))
            elif g not in done:
                done.add(g)
                boxes = [self.bbox(m) for m in groups[g]]
                x0, y0 = min(b[0] for b in boxes), min(b[1] for b in boxes)
                x1, y1 = max(b[2] for b in boxes), max(b[3] for b in boxes)
                gid = self.new_id()
                cells.append(self.cell(gid, '', 'group;', '1', self.geo(x0, y0, x1 - x0, y1 - y0),
                                       'vertex="1" connectable="0" '))
                for m in groups[g]:
                    cells += self.emit(m, gid, (x0, y0))
        return ('<mxfile host="app.diagrams.net">\n  <diagram id="%s" name="%s">\n'
                '    <mxGraphModel grid="1" gridSize="1" guides="1" tooltips="1" connect="1" arrows="1" fold="1" page="1" '
                'pageScale="1" pageWidth="%s" pageHeight="%s" math="0" shadow="0">\n      <root>\n'
                '        <mxCell id="0" />\n        <mxCell id="1" parent="0" />\n%s\n      </root>\n'
                '    </mxGraphModel>\n  </diagram>\n</mxfile>\n'
                % (self.name, self.name, num(math.ceil(self.w * S)), num(math.ceil(self.h * S)), '\n'.join(cells)))


def drawio(name, fig):
    return Drawio(name, fig.width, fig.height, merged(fig._ops)).build()


# ------------------------------------------------------------------------------------------------ svg
def svg(name, fig):
    W, H = fig.width, fig.height

    def pt(x, y):
        return num(x * S), num((H - y) * S)

    def stroke(op):
        s = 'stroke="%s" stroke-width="%s"' % (op.get('stroke') or op.get('color'), num(op['sw'] * S))
        if op.get('dash'):
            s += ' stroke-dasharray="%s"' % ' '.join(num(d * S) for d in op['dash'])
        return s

    def text(t):
        x, y = pt(t['x'], t['y'])
        attrs = 'x="%s" y="%s" font-size="%s" fill="%s"' % (x, y, num(t['fs'] * S), t['color'])
        if t['anchor'] != 'start':
            attrs += ' text-anchor="%s"' % t['anchor']
        if t['bold']:
            attrs += ' font-weight="bold"'
        return '<text %s xml:space="preserve">%s</text>' % (attrs, escape(t['s']))

    body, labels = [], []
    for o in merged(fig._ops):
        if o['t'] == 'rect':
            x, y = pt(o['x'], o['y'] + o['h'])
            rx = ' rx="%s"' % num(o['rx'] * S) if o['rx'] else ''
            body.append('<rect x="%s" y="%s" width="%s" height="%s"%s fill="%s" %s/>'
                        % (x, y, num(o['w'] * S), num(o['h'] * S), rx, o['fill'], stroke(o)))
            body += [text(t) for t in o['lines']]
        elif o['t'] == 'text':
            body.append(text(o))
        else:
            pts = o['pts']
            body.append('<polyline points="%s" fill="none" %s/>' % (' '.join('%s,%s' % pt(*p) for p in pts), stroke(o)))
            for on, (a, b) in ((o['end'], (pts[-2], pts[-1])), (o['start'], (pts[1], pts[0]))):
                if on:
                    ang = math.atan2(b[1] - a[1], b[0] - a[0])
                    tri = [b] + [(b[0] - o['head'] * math.cos(ang + d), b[1] - o['head'] * math.sin(ang + d))
                                 for d in (-0.4, 0.4)]
                    body.append('<polygon points="%s" fill="%s" stroke="%s" stroke-width="%s"/>'
                                % (' '.join('%s,%s' % pt(*p) for p in tri), o['color'], o['color'], num(0.3 * S)))
            # labels go last, so that no later line runs across them
            for l in o['labels']:
                if l['t'] == 'text':
                    labels.append(text(l))
                else:
                    x, y = pt(l['cx'], l['cy'])
                    labels.append('<circle cx="%s" cy="%s" r="%s" fill="%s" %s/>' % (x, y, num(l['r'] * S), l['fill'], stroke(l)))
                    labels += [text(t) for t in l['lines']]
    w, h = num(math.ceil(W * S)), num(math.ceil(H * S))
    return ('<?xml version="1.0" encoding="UTF-8"?>\n<svg xmlns="http://www.w3.org/2000/svg" width="%s" height="%s" '
            'viewBox="0 0 %s %s" font-family="%s">\n<title>%s</title>\n<rect width="%s" height="%s" fill="#ffffff"/>\n%s\n</svg>\n'
            % (w, h, w, h, SVG_FONT, name, w, h, '\n'.join(body + labels)))

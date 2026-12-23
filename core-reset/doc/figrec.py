"""One list of shapes per figure: the reportlab drawing of the PDF and the list `ops`, from which figexport.py
writes the .drawio and .svg files, are filled by the same calls, so the geometry has a single source.

Coordinates are those of reportlab (points, y up). Operations:
  rect    x, y, w, h, fill, stroke, sw, rx, dash, lines=[text]       a block with its own centred text
  text    x, y, s, fs, anchor, color, bold                           free text (baseline position)
  line    pts, color, sw, dash, start, end, head, labels=[op]        line or arrow, possibly with its labels
  circle  cx, cy, r, fill, stroke, sw, lines=[text]
Every operation may carry a `group` name (one lane of a timing diagram)."""
import math

from reportlab.graphics.shapes import Circle, Drawing, Line, Polygon, Rect, String
from reportlab.lib import colors

F, FB = 'DejaVu', 'DejaVu-Bold'


def hexc(c):
    return None if c is None else '#' + c.hexval()[2:]


class Fig:
    def __init__(self, w, h):
        self.d = Drawing(w, h)
        self.ops = []
        self.group = None
        self.d._ops = self.ops

    def _add(self, op):
        op['group'] = self.group
        self.ops.append(op)
        return op

    def string(self, x, y, s, fs, anchor='start', color=colors.black, font=F, into=None, label_of=None):
        """into: the rect / circle the text belongs to; label_of: the line it labels"""
        self.d.add(String(x, y, s, fontName=font, fontSize=fs, fillColor=color, textAnchor=anchor))
        op = dict(t='text', x=x, y=y, s=s, fs=fs, anchor=anchor, color=hexc(color), bold=font == FB, group=self.group)
        if into is not None:
            into['lines'].append(op)
        elif label_of is not None:
            label_of['labels'].append(op)
        else:
            self.ops.append(op)
        return op

    def rect(self, x, y, w, h, fill, stroke, sw=1, rx=0, dash=None):
        r = Rect(x, y, w, h, rx=rx, ry=rx, fillColor=fill, strokeColor=stroke, strokeWidth=sw)
        if dash:
            r.strokeDashArray = dash
        self.d.add(r)
        return self._add(dict(t='rect', x=x, y=y, w=w, h=h, fill=hexc(fill), stroke=hexc(stroke), sw=sw, rx=rx,
                              dash=dash, lines=[]))

    def circle(self, cx, cy, r, fill, stroke, sw, edge=None):
        self.d.add(Circle(cx, cy, r, fillColor=fill, strokeColor=stroke, strokeWidth=sw))
        op = dict(t='circle', cx=cx, cy=cy, r=r, fill=hexc(fill), stroke=hexc(stroke), sw=sw, lines=[], group=self.group)
        if edge is not None:
            edge['labels'].append(op)
        else:
            self.ops.append(op)
        return op

    def _segment(self, x1, y1, x2, y2, color, w, dash):
        ln = Line(x1, y1, x2, y2, strokeColor=color, strokeWidth=w)
        if dash:
            ln.strokeDashArray = dash
        self.d.add(ln)

    def _head(self, xa, ya, xb, yb, color, head):
        ang = math.atan2(yb - ya, xb - xa)
        p1 = (xb - head * math.cos(ang - 0.4), yb - head * math.sin(ang - 0.4))
        p2 = (xb - head * math.cos(ang + 0.4), yb - head * math.sin(ang + 0.4))
        self.d.add(Polygon([xb, yb, p1[0], p1[1], p2[0], p2[1]], fillColor=color, strokeColor=color, strokeWidth=0.3))

    def path(self, pts, color, w, dash=None, start=False, end=False, head=3.6, link=False):
        """polyline; start / end: arrow heads; link: the ends stick to the blocks they touch"""
        for (x1, y1), (x2, y2) in zip(pts, pts[1:]):
            self._segment(x1, y1, x2, y2, color, w, dash)
        if end:
            self._head(*pts[-2], *pts[-1], color, head)
        if start:
            self._head(*pts[1], *pts[0], color, head)
        return self._add(dict(t='line', pts=[tuple(p) for p in pts], color=hexc(color), sw=w, dash=dash, start=start,
                              end=end, head=head, link=link or start or end, labels=[]))

#!/usr/bin/env python3
"""Checks the output of make_adoc.py against the PDF.

  python3 core-reset/doc/check_adoc.py [--dir DIR] [--asciidoctor CMD]

The content is compared between the flowables that make_pdf.py puts into the PDF (make_pdf.story) and the HTML that
asciidoctor makes from the .adoc, with docinfo.html and without it: the sequence of headings, paragraphs, list
items, table cells, call-outs, figures and page breaks, the words of each, their monospace / bold / reference
parts, and every line of the code fragments character by character with its line number. The .drawio and .svg files
must be well-formed, with unique ids and existing source / target / parent, and hold the texts of the PDF drawing.
asciidoctor comes from --asciidoctor, $ASCIIDOCTOR or the PATH (GEM_HOME as usual); without it the content is
reported as not checked (exit code 3). Exit code 0: no difference; 1: differences.
"""
import collections
import html
import os
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from html.parser import HTMLParser

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True

import make_pdf                                                     # noqa: E402
import pdflib                                                       # noqa: E402
from reportlab.graphics.shapes import Drawing, Group, String        # noqa: E402
from reportlab.platypus import PageBreak, Paragraph, Spacer, Table  # noqa: E402

FIG_NAMES = ['tile_structure', 'fsm_ctrl', 'phases_timeline', 'iso_lead_timing', 'seq_full', 'seq_keep',
             'wave1_full_sequence', 'wave2_keep_probe_last_quiesce', 'wave3_keep_probe_held',
             'wave4_keep_isolation_lead']          # in the order of the document
BOLD_STYLES = ('title', 'h1', 'h2', 'h3', 'cellb', 'boxtitle', 'redhead')


def norm(s):
    return ' '.join(s.split())


def squash(parts):
    return norm(''.join(parts)).replace(' ', '')


# ------------------------------------------------------------------------------------------------ the PDF side
def para_item(p):
    text, code, bold, ref = [], [], [], []
    green = pdflib.colors.HexColor(pdflib.TL193)
    for f in p.frags:
        t = ' ' if getattr(f, 'lineBreak', 0) else getattr(f, 'text', '')
        text.append(t)
        if f.fontName.startswith('DejaVuMono'):
            code.append(t)
        if 'Bold' in f.fontName and p.style.name not in BOLD_STYLES:
            bold.append(t)
        if f.textColor == green:
            ref.append(t)
    return dict(text=norm(''.join(text)), code=squash(code), bold=squash(bold), ref=squash(ref))


def code_item(cb):
    lines = []
    for gut, mark, text, kind in cb.lines:
        if lines and gut == '' and mark == '' and kind != 'hunk' and text.lstrip().startswith('↪ '):
            lines[-1][1] += text.lstrip()[2:]
            continue
        lines.append([None if gut == '' else gut, text if kind in ('hunk', 'plain') else (mark or ' ') + text])
    return dict(kind='code', patch=any(k != 'plain' for *_, k in cb.lines), lines=[(n, t.rstrip()) for n, t in lines])


def from_story(story, out, figs):
    for fl in story:
        if isinstance(fl, PageBreak):
            out.append(dict(kind='break'))
        elif isinstance(fl, Spacer):
            pass
        elif isinstance(fl, Paragraph):
            it = para_item(fl)
            st = fl.style.name
            if st == 'title':
                it['kind'] = 'h1'
            elif st in ('h1', 'h2', 'h3'):
                it['kind'] = 'h%d' % (int(st[1]) + 1)
            elif getattr(fl, 'bulletText', None):
                it['kind'] = 'ul' if fl.bulletText == '•' else 'ol ' + fl.bulletText.rstrip('.')
            else:
                it['kind'] = 'p'
            out.append(it)
        elif isinstance(fl, Table):
            for row in fl._cellvalues:
                for c in row:
                    for x in (c if isinstance(c, (list, tuple)) else [c]):
                        if isinstance(x, Paragraph):
                            it = para_item(x)
                            it['kind'] = {'boxtitle': 'title', 'redhead': 'title',
                                          'boxbody': 'p'}.get(x.style.name, 'cell')
                            out.append(it)
                        else:
                            from_story([x], out, figs)
        elif isinstance(fl, pdflib.CodeBlock):
            out.append(code_item(fl))
        elif isinstance(fl, Drawing):
            name = FIG_NAMES[len(figs)] if len(figs) < len(FIG_NAMES) else 'figure%d' % len(figs)
            figs.append((name, fl))
            out.append(dict(kind='fig', text=name))
        else:
            raise ValueError('unknown flowable %r' % fl)


# ------------------------------------------------------------------------------------------------ the HTML side
class Node:
    def __init__(self, tag, attrs, parent):
        self.tag, self.attrs, self.parent, self.children = tag, dict(attrs), parent, []

    def cls(self):
        return (self.attrs.get('class') or '').split()


class Tree(HTMLParser):
    VOID = ('br', 'img', 'meta', 'link', 'hr', 'input', 'col')

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.root = self.cur = Node('root', [], None)

    def handle_starttag(self, tag, attrs):
        n = Node(tag, attrs, self.cur)
        self.cur.children.append(n)
        if tag not in self.VOID:
            self.cur = n

    def handle_endtag(self, tag):
        n = self.cur
        while n is not self.root and n.tag != tag:
            n = n.parent
        if n is not self.root:
            self.cur = n.parent

    def handle_data(self, data):
        self.cur.children.append(data)


def inline_parts(n, acc, flags=()):
    for c in n.children:
        if isinstance(c, str):
            acc['text'].append(c)
            for f in flags:
                acc[f].append(c)
        elif c.tag == 'br':
            acc['text'].append(' ')
        else:
            f = flags
            if c.tag == 'code':
                f = tuple(x for x in f if x != 'bold') + ('code',)          # monospace is never bold in the PDF
            if c.tag == 'strong':
                f += ('bold',)
            if 'tlref' in c.cls():
                f += ('ref',)
            inline_parts(c, acc, f)


def html_item(n, kind):
    acc = dict(text=[], code=[], bold=[], ref=[])
    inline_parts(n, acc)
    bold = '' if kind.startswith('h') or kind in ('title', 'cellhead') else squash(acc['bold'])
    return dict(kind=kind, text=norm(''.join(acc['text'])), code=squash(acc['code']), bold=bold, ref=squash(acc['ref']))


def raw_text(n):
    return ''.join(c if isinstance(c, str) else raw_text(c) for c in n.children)


def find(n, tag):
    for c in n.children:
        if isinstance(c, Node):
            if c.tag == tag:
                return c
            r = find(c, tag)
            if r:
                return r
    return None


def walk(n, out):
    for c in n.children:
        if isinstance(c, str):
            if c.strip() and n.tag in ('div', 'body', 'ul', 'ol', 'table', 'tr', 'tbody'):
                out.append(dict(kind='stray text', text=norm(c)))
            continue
        cl = c.cls()
        if c.attrs.get('id') in ('toc', 'footer') or c.tag in ('head', 'style', 'script', 'colgroup'):
            continue
        if c.tag in ('h1', 'h2', 'h3', 'h4'):
            out.append(html_item(c, c.tag))
        elif 'page-break-after' in (c.attrs.get('style') or ''):
            out.append(dict(kind='break'))
        elif c.tag == 'td' and 'icon' in cl:
            continue
        elif c.tag in ('td', 'th') and 'tableblock' in cl:
            it = html_item(c, 'cellhead' if c.tag == 'th' else 'cell')
            it['kind'] = 'cell'
            out.append(it)
        elif c.tag == 'div' and 'title' in cl:
            out.append(html_item(c, 'title'))
        elif c.tag == 'p':
            li = c.parent if c.parent.tag == 'li' else None
            kind = 'p'
            if li:
                lst = li.parent
                if lst.tag == 'ul':
                    kind = 'ul'
                else:
                    items = [x for x in lst.children if isinstance(x, Node) and x.tag == 'li']
                    kind = 'ol %d' % (items.index(li) + int(lst.attrs.get('start', 1)))
            out.append(html_item(c, kind))
        elif c.tag == 'pre':
            code = find(c, 'code') or c
            out.append(dict(kind='code', raw=raw_text(code).split('\n'), lang=code.attrs.get('data-lang')))
        elif c.tag == 'img':
            out.append(dict(kind='fig', text=os.path.splitext(os.path.basename(c.attrs['src']))[0]))
        else:
            walk(c, out)


def patch_lines(raw):
    """the lines of a patch fragment with the line numbers that the '@@ +N @@' rows give"""
    out, no = [], None
    for l in raw:
        m = re.match(r'@@(?: \+(\d+) @@)?(.*)', l)
        if m:
            no = int(m.group(1)) if m.group(1) else no
            out.append((None, ('@@ ' + m.group(2).strip()).rstrip()))
        elif l.startswith('-') or no is None:
            out.append((None, l.rstrip()))
        else:
            out.append((no, l.rstrip()))
            no += 1
    return out


def from_html(path):
    t = Tree()
    with open(path, encoding='utf-8') as f:
        t.feed(f.read())
    out = []
    walk(find(t.root, 'body'), out)
    return out


# ------------------------------------------------------------------------------------------------ comparison
def compare(pdf, doc, label, trimmed):
    """both lists item by item, after aligning them"""
    import difflib

    def key(x):
        if x['kind'] == 'code':
            return 'code'
        return x['kind'] + '|' + x.get('text', '')
    for x in pdf + doc:
        if x['kind'].startswith('ul'):
            x['kind'] = 'ul'
    problems = []
    section = '(front page)'
    sm = difflib.SequenceMatcher(a=[key(x) for x in pdf], b=[key(x) for x in doc], autojunk=False)
    for op, i1, i2, j1, j2 in sm.get_opcodes():
        if op != 'equal':
            sect = next((x['text'] for x in reversed(pdf[:i1 + 1]) if x['kind'] in ('h2', 'h3', 'h4')), section)
            problems.append('%s: in "%s": PDF %s / AsciiDoc %s' % (label, sect, [key(x)[:200] for x in pdf[i1:i2]],
                                                                   [key(x)[:200] for x in doc[j1:j2]]))
            continue
        for a, b in zip(pdf[i1:i2], doc[j1:j2]):
            if a['kind'] == 'code':
                if a['patch']:
                    got = patch_lines(b['raw'])
                    want = [(n, t) for n, t in a['lines']]
                    want = [(n, re.sub(r'^@@ $', '@@', t)) for n, t in want]
                    got = [(n, t) for n, t in got]
                    # an '@@ +N @@' row that only states the number of the first line has no row in the PDF
                    if got and got[0][1] == '@@' and want and not want[0][1].startswith('@@'):
                        got = got[1:]
                    # asciidoctor cuts blank lines at the end of a verbatim block
                    while want and not want[-1][1] and len(want) > len(got):
                        want.pop()
                        trimmed.append(label)
                else:
                    want, got = a['lines'], [(None, l.rstrip()) for l in b['raw']]
                    while got and not got[-1][1]:
                        got.pop()
                if want != got:
                    bad = [(w, g) for w, g in zip(want, got) if w != g]
                    problems.append('%s: code in "%s": %d / %d lines, first difference %r' % (label, section, len(want),
                                    len(got), bad[:1]))
                continue
            if a['kind'] in ('h2', 'h3', 'h4'):
                section = a['text']
            for f in ('code', 'bold', 'ref'):
                if a.get(f, '') != b.get(f, ''):
                    problems.append('%s: %s part of "%s": PDF %r / AsciiDoc %r' % (label, f, a['text'][:60], a[f], b.get(f)))
    return problems


# ------------------------------------------------------------------------------------------------ figures
def drawing_strings(d):
    out = []

    def go(x):
        for c in x.contents:
            if isinstance(c, String):
                out.append(c.text)
            elif isinstance(c, Group):
                go(c)
    go(d)
    return collections.Counter(norm(s) for s in out if s.strip())


def check_figure(folder, name, d):
    problems = []
    want = drawing_strings(d)
    try:
        cells = ET.parse(os.path.join(folder, name + '.drawio')).getroot().iter('mxCell')
        cells = list(cells)
        svg = ET.parse(os.path.join(folder, name + '.svg')).getroot()
    except (OSError, ET.ParseError) as e:
        return ['%s: %s' % (name, e)], ''
    ids = [c.get('id') for c in cells]
    if len(ids) != len(set(ids)):
        problems.append('%s.drawio: ids are not unique' % name)
    for c in cells:
        for a in ('source', 'target', 'parent'):
            if c.get(a) is not None and c.get(a) not in ids:
                problems.append('%s.drawio: %s of %s does not exist' % (name, a, c.get('id')))
    got = collections.Counter()
    for c in cells:
        for part in (c.get('value') or '').split('<br>'):
            s = norm(html.unescape(re.sub(r'<[^>]+>', '', part)))
            if s:
                got[s] += 1
    sv = collections.Counter(norm(t.text or '') for t in svg.iter('{http://www.w3.org/2000/svg}text') if (t.text or '').strip())
    sids = [e.get('id') for e in svg.iter() if e.get('id')]
    if len(sids) != len(set(sids)):
        problems.append('%s.svg: ids are not unique' % name)
    for what, c in (('drawio', got), ('svg', sv)):
        if c != want:
            problems.append('%s.%s: texts differ: missing %s, extra %s' % (name, what, dict(want - c), dict(c - want)))
    edges = [c for c in cells if c.get('edge')]
    info = '%-32s cells %4d, edges %3d (with source %d, target %d), texts %d' % (
        name, len(cells) - 2, len(edges), sum(1 for c in edges if c.get('source')),
        sum(1 for c in edges if c.get('target')), sum(want.values()))
    return problems, info


def main(argv):
    def opt(name, default):
        return argv[argv.index(name) + 1] if name in argv else default
    folder = os.path.abspath(opt('--dir', os.path.join(HERE, 'adoc')))
    tool = opt('--asciidoctor', os.environ.get('ASCIIDOCTOR') or shutil.which('asciidoctor'))
    pdf, figs = [], []
    from_story(make_pdf.story(make_pdf.context()), pdf, figs)
    problems = []
    kinds = collections.Counter(x['kind'].split()[0] for x in pdf)
    words = sum(len(x.get('text', '').split()) for x in pdf if x['kind'] != 'fig')
    print('PDF story: %d headings, %d paragraphs, %d list items, %d table cells, %d call-outs, %d figures, %d page '
          'breaks, %d words and numbers; %d code blocks with %d lines' % (
              sum(kinds[k] for k in ('h1', 'h2', 'h3', 'h4')), kinds['p'], kinds['ul'] + kinds['ol'], kinds['cell'],
              kinds['title'], kinds['fig'], kinds['break'], words, kinds['code'],
              sum(len(x['lines']) for x in pdf if x['kind'] == 'code')))
    if [n for n, _ in figs] != FIG_NAMES:
        problems.append('figures of the PDF: %d instead of %d (no VCD files?)' % (len(figs), len(FIG_NAMES)))
    print('figures:')
    for name, d in figs:
        p, info = check_figure(os.path.join(folder, 'images'), name, d)
        problems += p
        print('  ' + info)
    checked = False
    if tool:
        with tempfile.TemporaryDirectory() as tmp:
            for label, extra in (('with docinfo', []), ('without docinfo', ['-a', 'docinfo!'])):
                out = os.path.join(tmp, 'x.html')
                r = subprocess.run([tool, '-v', '--failure-level=INFO', '-o', out] + extra
                                   + [os.path.join(folder, 'xscore_reset_v6.adoc')], capture_output=True, text=True)
                messages = (r.stdout + r.stderr).strip()
                print('asciidoctor %s: exit code %d, %d messages' % (label, r.returncode, len(messages.splitlines())))
                if r.returncode or messages:
                    problems.append('asciidoctor %s: %s' % (label, messages))
                if os.path.exists(out):
                    trimmed = []
                    found = compare(pdf, from_html(out), label, trimmed)
                    print('content %s: %d differences (%d empty lines at the end of a patch fragment are not in the HTML)'
                          % (label, len(found), len(trimmed)))
                    problems += found
                    checked = True
    else:
        print('NOT CHECKED: no asciidoctor, the content of the .adoc was not compared')
    for p in problems:
        print('DIFFERENCE', p)
    print('check_adoc: %d problems' % len(problems))
    return 1 if problems else 0 if checked else 3


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))

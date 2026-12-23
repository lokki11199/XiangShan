"""Replacement of pdflib for make_adoc.py: the same names, used by the same content_*.py, but they build a list of
nodes that serialise() writes as AsciiDoc. make_adoc.py puts this module into sys.modules['pdflib'] before it
imports the content."""
import html
import re

from reportlab.graphics.shapes import Drawing
from reportlab.platypus import PageBreak, Spacer

import pdflib as real

ROOT = real.ROOT
BASE = real.BASE
CONTENT_W = real.CONTENT_W
load_diff = real.load_diff
diff_stat = real.diff_stat
Doc = real.Doc                  # make_pdf imports it; not used here


# ------------------------------------------------------------------------------------------------ nodes
class Node:
    def __init__(self, kind, **kw):
        self.kind = kind
        self.__dict__.update(kw)


def H(level, text):
    return Node('heading', level=level, text=text)


def P(text, style='body'):
    return Node('para', text=text, style=style)


def cap(text):
    return Node('para', text=text, style='caption')


def bullets(items, style='bullet'):
    call = object()
    return [Node('item', text=t, mark='**' if style == 'bullet2' else '*', call=call) for t in items]


def numbered(items):
    call = object()
    return [Node('item', text=t, mark='.', call=call) for t in items]


def table(rows, widths, header=True, **kw):
    return Node('table', rows=rows, widths=widths, header=header)


def box(title, paras, kind='why'):
    return [Node('box', title=title, paras=paras, adm={'why': 'NOTE', 'warn': 'WARNING', 'bad': 'CAUTION'}[kind], role=None)]


def red_box(title, paras):
    return [Node('box', title=title, paras=paras, adm='CAUTION', role='redbox')]


def _unwrap(lines):
    """rows of a pdflib.CodeBlock with the continuation lines of the page width joined again"""
    out = []
    for gut, mark, text, kind in lines:
        if out and gut == '' and mark == '' and kind != 'hunk' and text.lstrip().startswith('↪ '):
            out[-1][2] += text.lstrip()[2:]
        else:
            out.append([gut, mark, text, kind])
    return out


def patch_frag(path, start, end=None, n=None, context_before=0, hide_ctx=False):
    fl = real.patch_frag(path, start, end, n, context_before, hide_ctx)
    if not isinstance(fl, real.CodeBlock):       # the "fragment is not available" notice
        return P('<i>[фрагмент недоступен: %s: «%s»]</i>' % (path, start.replace('<', '&lt;')), 'small')
    rows = _unwrap(fl.lines)

    def number(i):
        return next((r[0] for r in rows[i:] if r[0] != ''), None)
    out = []
    for i, (gut, mark, text, kind) in enumerate(rows):
        if kind == 'hunk' or i == 0:
            no = number(i)
            head = '@@ +%s @@' % no if no is not None else '@@'
            if kind == 'hunk':
                ctx = text[3:]
                out.append(head + (' ' + ctx if ctx else ''))
                continue
            out.append(head)
        out.append((mark or ' ') + text)
    return Node('code', lang='diff', lines=out)


def text_block(text, kind='plain'):
    lines = [r[2] for r in _unwrap(real.text_block(text, kind).lines)]
    diff = all(l[:1] in ('+', '-', ' ', '@', '') for l in lines)
    return Node('code', lang='diff' if diff else None, lines=lines)


def _listing(fl):
    if not isinstance(fl, real.CodeBlock):
        return P('<i>[фрагмент недоступен]</i>', 'small')
    return Node('code', lang='scala', lines=[('%5s  %s' % (r[0], r[2])) for r in _unwrap(fl.lines)])


def src_frag(relpath, ranges):
    return _listing(real.src_frag(relpath, ranges))


def src_anchor(relpath, specs):
    return _listing(real.src_anchor(relpath, specs))


# ------------------------------------------------------------------------------------------------ inline markup
# Every element is written in the lightest form that keeps it literal: check_adoc.py confirms the result.
# code that needs a passthrough: substitutions of AsciiDoc would act on it
CODE_UNSAFE = re.compile(r"[{}+'\\^~`]|->|=>|<-|<=|--|\.\.\.|\((?:C|R|TM)\)|\[\[|<<|>>|\(\(|::|://|@\w|[*_#]{2}|"
                         r"(?<![^\W_])[*_#]|[*_#](?![^\W_])")
# places in plain text that a typographic replacement or a macro would change; a backslash in front stops it
REPLACED = re.compile(r"\((?:C|R|TM)\)|(?<=\w)--(?=\w|$)|(?<=\s)--(?=\s|$)|\.\.\.|->|=>|<-|<=|"
                      r"(?<=[^\W_])'(?=[^\W\d_])|\{(?=[\w-]+[}:!])")
# places that need a passthrough around them
MACRO = re.compile(r"\[\[|<<|\(\(|://|::(?=\s|$)|;;(?=\s|$)|(?<=\w)@(?=\w+\.\w)|\\|"
                   r"(?:link|image|footnote|kbd|btn|menu|pass|stem|anchor|xref|mailto):(?=\S*\[)")
# formatting characters: literal unless an opening one finds a closing one later in the same block
PAIRED = {'+': '{plus}', '*': '{asterisk}', '_': '++_++', '#': '++#++', '^': '{caret}', '~': '{tilde}', '`': '++`++'}
WORD = re.compile(r'\w')


def _mono(text, before, after):
    """monospace; before / after are the characters around it in the source"""
    tick = '`'
    if before and (WORD.match(before) or before in ';:"\'`}<>&') or after and (WORD.match(after) or after in '"\'`') \
            or text != text.strip():
        tick = '``'
    if not CODE_UNSAFE.search(text):
        body = text
    elif text == text.strip() and not re.search(r'\S\+(?!\w)', text) and not text.endswith('\\'):
        body = '+%s+' % text
    elif '++' not in text and not text.startswith('+') and not text.endswith(('+', '\\')):
        body = '++%s++' % text
    else:
        body = 'pass:c[%s]' % text.replace(']', '\\]')
    return tick + body + tick


def _tokens(text):
    out = []
    for i, part in enumerate(text.split('`')):
        if i % 2 == 1:
            out.append(('code', part))
            continue
        part = re.sub(r'\[TL 1\.(?:8\.1|9\.3) ([0-9.]+)[^\]]*\]', lambda m: '[@%s]' % m.group(1), part)
        for tok in re.split(r'(</?b>|</?i>|<br\s*/>|\[@[^\]]*\])', part):
            if tok in ('<b>', '</b>', '<i>', '</i>'):
                out.append(('close' if tok[1] == '/' else 'open', tok[-2]))
            elif tok.startswith('<br'):
                out.append(('br', ''))
            elif tok.startswith('[@'):
                out.append(('ref', tok))
            elif tok:
                out.append(('text', html.unescape(tok)))
    return out


def inline(text):
    """The markup of pdflib.mk (`code`, <b>, <i>, <br/>, [@section]) -> AsciiDoc"""
    toks = _tokens(text)

    def first(i):                                        # the character that follows token i
        for k, v in toks[i + 1:]:
            if k in ('text',):
                return v[0]
            if k == 'br':
                return ' '
            if k in ('open', 'close'):
                return '_' if v == 'i' else '*'
            if k == 'ref':
                return '['
            return '`'
        return ''

    # bold and italic: single marks where the word boundaries allow them
    marks = {}
    stack = []
    for i, (k, v) in enumerate(toks):
        if k == 'open':
            stack.append(i)
        elif k == 'close' and stack:
            a = stack.pop()
            ch = '*' if v == 'b' else '_'
            before = ''.join(t for kk, t in toks[:a] if kk in ('text', 'code'))[-1:]
            if a and toks[a - 1][0] == 'br':
                before = ' '
            elif a and toks[a - 1][0] == 'code':
                before = '`'
            after = first(i)
            inner = ''.join('x' if kk == 'code' else t for kk, t in toks[a + 1:i])
            single = not (before and re.match(r'[\w;:}]', before)) and not (after and WORD.match(after)) \
                and inner == inner.strip() and not re.search(r'\S%s(?!\w)' % re.escape(ch), inner)
            marks[a] = marks[i] = ch if single else ch * 2

    pieces = []                                          # [is plain text, source]
    for i, (k, v) in enumerate(toks):
        before = pieces[-1][1][-1:] if pieces else ''
        if k == 'text':
            v = REPLACED.sub(lambda m: '\\' + m.group(0), v)
            v = MACRO.sub(lambda m: '++%s++' % m.group(0), v)
            pieces.append([True, v])
        elif k == 'code':
            pieces.append([False, _mono(v, before, first(i))])
        elif k == 'br':
            pieces.append([False, ' +\n'])
        elif k == 'ref':
            after = first(i)
            h = '##' if before and re.match(r'[\w;:}]', before) or after and WORD.match(after) else '#'
            body = '++%s++' % v if CODE_UNSAFE.search(v[2:-1]) else v
            pieces.append([False, '[.tlref]%s%s%s' % (h, body, h)])
        else:
            pieces.append([False, marks.get(i, '')])

    # a formatting character of the text that would pair with a later one is replaced
    whole = ''.join(s for _, s in pieces)
    pos, out = 0, []
    for plain, s in pieces:
        if plain:
            done = []
            for n, c in enumerate(s):
                at = pos + n
                if c in PAIRED and _pairs(whole, at, c):
                    c = PAIRED[c]
                done.append(c)
            out.append(''.join(done))
        else:
            out.append(s)
        pos += len(s)
    return ''.join(out)


def _pairs(s, i, c):
    """would the formatting character at s[i] open a pair?"""
    two = c * 2
    if c in '+*_#' and s.startswith(two, i) and s.find(two, i + 2) >= 0:
        return True
    if c in '^~':
        return re.compile(r'%s\S+?%s' % (re.escape(c), re.escape(c))).match(s, i) is not None
    if i and re.match(r'[\w;:}]' if c != '+' else r'[\w;:]', s[i - 1]):
        return False
    if i and s[i - 1] == '{':                            # an attribute such as {plus} written by us
        return False
    return re.compile(r'%s(\S|\S.*?\S)%s(?!\w)' % (re.escape(c), re.escape(c)), re.S).match(s, i) is not None


# a first line that would start a list, a title, a comment, an attribute entry or a delimited block
BLOCK_START = re.compile(r"^(\s|(={1,6}|#{1,6}|-|\*{1,5}|•|\.{1,5}|\d+\.|[a-zA-Z]\.|[ivxIVX]+\)|>)\s|\.[^\s.]|"
                         r"\[.*\]\s*$|\[\[|\[[ x*]\]\s|//|:!?\w[^:]*:(\s|$)|(NOTE|TIP|IMPORTANT|WARNING|CAUTION):\s|"
                         r"('{3}|---|___|\*\*\*|<<<)\s*$|[|!]===|(-{2,}|={4,}|\.{4,}|\*{4,}|_{4,}|\+{4,}|/{4,})\s*$)")
# a later line of a paragraph that would still be taken for something else
LINE_START = re.compile(r"^(//|\[.*\]\s*$|(-{2,}|={4,}|\.{4,}|\*{4,}|_{4,}|\+{4,}|/{4,})\s*$)")


def block_text(text):
    lines = inline(text).split('\n')
    return '\n'.join('{empty}' + l if (LINE_START if i else BLOCK_START).match(l) else l for i, l in enumerate(lines))


# ------------------------------------------------------------------------------------------------ serialisation
STYLE_ROLE = {'small': 'small', 'caption': 'figcap', 'subtitle': 'subtitle'}


def _para(n):
    if n.style in ('h2', 'h3'):                                  # a heading outside the outline
        return '[discrete]\n%s %s' % ('=' * (int(n.style[1]) + 1), inline(n.text))
    role = STYLE_ROLE.get(n.style)
    return ('[.%s]\n' % role if role else '') + block_text(n.text)


def _table(n):
    tot = float(sum(n.widths))
    cols = ','.join(str(max(1, round(100 * w / tot))) for w in n.widths)
    if len(n.widths) == 1:
        cols = '1'                                           # a single number is the number of columns
    attrs = '%%header,cols="%s"' % cols if n.header else 'cols="%s"' % cols
    rows = []
    for r in n.rows:
        rows.append('\n'.join('|' + inline(c).replace('|', '\\|') for c in r))
    return '[%s]\n|===\n%s\n|===' % (attrs, '\n\n'.join(rows))


def _code(n):
    fence = 4
    while any(re.match(r'-{%d}\s*$' % fence, l) for l in n.lines):
        fence += 1
    lines = [re.sub(r'^(include|ifdef|ifndef|ifeval|endif)::', r'\\\1::', l) for l in n.lines]
    head = '[source,%s]' % n.lang if n.lang else '[listing]'
    return '\n'.join([head, '-' * fence] + lines + ['-' * fence])


def _box(n):
    head = '[%s]' % (n.adm if not n.role else '%s,role="%s"' % (n.adm, n.role))
    title = inline(n.title)
    if title.startswith(('.', ' ')):
        title = '{empty}' + title
    body = '\n\n'.join(block_text(p) if isinstance(p, str) else blocks([p]) for p in n.paras)
    return '%s\n.%s\n====\n%s\n====' % (head, title, body)


def blocks(story, figure=None):
    """story -> AsciiDoc; figure(drawing) -> file name of its picture"""
    out = []
    items = []                                                   # lines of the list being collected
    call = None

    def flush():
        if items:
            out.append('\n'.join(items))
            del items[:]
    for n in story:
        if isinstance(n, Node) and n.kind == 'item':
            if items and n.call is not call:
                flush()
                out.append('//')                                 # two lists, not one
            call = n.call
            items.append('%s %s' % (n.mark, block_text(n.text)))
            continue
        flush()
        if isinstance(n, PageBreak):
            out.append('<<<')
        elif isinstance(n, Spacer):
            pass
        elif isinstance(n, Drawing):
            name = figure(n)
            out.append('image::%s.svg[%s]' % (name, name))
        elif n.kind == 'heading':
            out.append('%s %s' % ('=' * (n.level + 1), inline(n.text)))
        elif n.kind == 'para':
            out.append(_para(n))
        elif n.kind == 'table':
            out.append(_table(n))
        elif n.kind == 'code':
            out.append(_code(n))
        elif n.kind == 'box':
            out.append(_box(n))
        else:
            raise ValueError(n.kind)
    flush()
    return '\n\n'.join(out)


HEADER = """// Generated by core-reset/doc/make_adoc.py from content_*.py; the generator does not overwrite hand edits
// without --force.
= %s
:lang: ru
:encoding: utf-8
:toc:
:toc-title:
:toclevels: 3
:sectnums!:
:figure-caption!:
:table-caption!:
:example-caption!:
:icons: font
:source-highlighter: highlight.js
:imagesdir: images
:docinfo: shared
:nofooter:
"""


def serialise(story, figure):
    title = next(n for n in story if isinstance(n, Node) and n.kind == 'para' and n.style == 'title')
    rest = [n for n in story if n is not title]
    return HEADER % inline(title.text) + '\n' + blocks(rest, figure) + '\n'


DOCINFO = """<style>
/* styles of the AsciiDoc version; the document is complete without them */
.tlref, span.tlref mark { color: #1b7a2f; background: none; }
p code, td code, li code, .title code { color: #8b1a1a; }
.paragraph.small p { font-size: 0.85em; }
.paragraph.subtitle p { color: #656d76; font-size: 1.15em; }
.paragraph.figcap p { color: #656d76; font-size: 0.85em; }
.admonitionblock > table { width: 100%; }
.admonitionblock td.content { padding-top: 0.4em; padding-bottom: 0.4em; }
.admonitionblock.note td.content { background: #eef4fb; border-left: 4px solid #8fb0d8; }
.admonitionblock.warning td.content { background: #fff4e0; border-left: 4px solid #e0a040; }
.admonitionblock.caution td.content { background: #fdeaea; border-left: 4px solid #d06060; }
.admonitionblock.redbox td.content { background: #ffe3e3; border: 4px solid #c01818; padding: 0 1.1em 0.6em; }
.admonitionblock.redbox td.content > .title { background: #c01818; color: #fff; font-style: normal; font-weight: bold;
  font-size: 1.25em; margin: 0 -0.9em 0.6em; padding: 0.35em 0.9em; }
.imageblock img { max-width: 100%; height: auto; }
/* the icons of :icons: font come from the network: plain characters instead */
.admonitionblock td.icon [class^="fa icon-"]::before { font-family: sans-serif; font-style: normal; content: "i"; }
.admonitionblock td.icon [class="fa icon-warning"]::before { content: "\\26A0"; }
.admonitionblock td.icon [class="fa icon-caution"]::before { content: "!"; }
</style>
"""

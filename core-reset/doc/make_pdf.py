#!/usr/bin/env python3
"""Generator of the PDF of the core-only reset work.

  python3 core-reset/doc/make_pdf.py [OUT.pdf]     (reportlab, DejaVu fonts)

Default output: core-reset/verification/build/xscore_reset_draft.pdf (ignored by git). The committed
core-reset/xscore_reset_v6.pdf is written only when its path is given.
The document is data driven: the numbers come from core-reset/verification/results_*, coverage_*.json and
regress_summary.txt through results.py (a missing result or one of the previous design prints "нет результата"),
the patch fragments from `git diff f2145ad HEAD -- src/`, the waveforms from doc/make_waves.sh.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import results as R                      # noqa: E402
from pdflib import Doc, diff_stat, ROOT  # noqa: E402
import content_a, content_b, content_c, content_d, content_e   # noqa: E402

DRAFT = os.path.join(ROOT, 'core-reset', 'verification', 'build', 'xscore_reset_draft.pdf')


class Ctx:
    pass


def context():
    C = Ctx()
    C.ver = R.VER
    C.stat = diff_stat()
    C.formal = {'f': R.formal('f'), 'k': R.formal('k')}
    C.adapt_full = R.formal('adapters')
    C.adapters = C.adapt_full['main'] if C.adapt_full else None
    C.eq = R.equiv()
    C.reg = R.regress()
    C.soak = {c: R.soak(c) for c in R.CFGS}
    C.cov = {c: R.coverage(c) for c in R.CFGS}
    C.elab = R.elab()
    C.ident = R.ident()
    C.rtl_dcache = R.rtl_dcache()
    C.tile = R.tile_iso()
    C.beu = R.beu()
    C.neg = R.neg_elab()
    C.cl2 = R.cl2()
    C.wfi = R.wfi()
    v = R.verilator_version()
    C.verilator = v.split()[1] if v and v.startswith('Verilator') else v

    def fnum(x):
        return ('%.2f' % x).replace('.', ',')
    C.fnum = fnum
    return C


def story(C):
    """the flowables of the whole document, in order (also used by make_adoc.py and check_adoc.py)"""
    s = content_a.front(C)
    for f in (content_a.section1, content_b.section2, content_b.section3, content_b.section4, content_c.section5,
              content_c.section6, content_e.section7, content_e.section8, content_e.section9, content_d.section10,
              content_e.section11):
        s += f(C)
    return s


def main(argv):
    out = os.path.abspath(argv[1]) if len(argv) > 1 else DRAFT
    os.makedirs(os.path.dirname(out), exist_ok=True)
    C = context()
    title = 'Сброс XSCore без сброса L2'
    doc = Doc(out, title, title=title)
    doc.build(story(C))
    print('written', out, 'pages', doc.page)
    for lv, t, p in doc.sections:
        if lv == 1:
            print('  p.%-3d %s' % (p, t))
    for n, st in sorted(R.STATUS.items()):
        if st != 'ok':
            print('  no result: %s (%s)' % (n, st))


if __name__ == '__main__':
    main(sys.argv)

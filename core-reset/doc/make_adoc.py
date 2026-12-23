#!/usr/bin/env python3
"""AsciiDoc version of the document of make_pdf.py, with the diagrams as editable .drawio files and .svg pictures.

  python3 core-reset/doc/make_adoc.py [--out DIR] [--force]     (reportlab; default DIR: core-reset/doc/adoc)

Writes DIR/xscore_reset_v6.adoc, DIR/docinfo.html and DIR/images/<name>.{drawio,svg}. The text comes from the same
content_*.py as the PDF (adoclib.py stands in for pdflib), the figures from the same drawing calls (figrec.py).
A file that exists and differs from what would be written (edited by hand, or the inputs changed) is left alone and
reported; --force overwrites it. Without the VCD files of make_waves.sh neither the document nor the waveform
pictures are touched. Check the result with check_adoc.py.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import adoclib            # noqa: E402  (imports the real pdflib first)
sys.modules['pdflib'] = adoclib

import make_pdf           # noqa: E402  (context() and story())
import figexport          # noqa: E402
import diagrams, waves    # noqa: E402,E401

NAME = 'xscore_reset_v6'
FIGURES = {
    (diagrams, 'tile_structure'): 'tile_structure',
    (diagrams, 'fsm_ctrl'): 'fsm_ctrl',
    (diagrams, 'phases_timeline'): 'phases_timeline',
    (diagrams, 'iso_lead_timing'): 'iso_lead_timing',
    (diagrams, 'seq_full'): 'seq_full',
    (diagrams, 'seq_keep'): 'seq_keep',
    (waves, 'wave1'): 'wave1_full_sequence',
    (waves, 'wave2'): 'wave2_keep_probe_last_quiesce',
    (waves, 'wave3'): 'wave3_keep_probe_held',
    (waves, 'wave4'): 'wave4_keep_isolation_lead',
}


def _named(fn, name):
    def f():
        r = fn()
        d = r[0] if isinstance(r, tuple) else r
        if d is not None:
            d._name = name
        return r
    return f


def story():
    for (mod, attr), name in FIGURES.items():
        setattr(mod, attr, _named(getattr(mod, attr), name))
    return make_pdf.story(make_pdf.context())


def emit(path, text, force, report):
    old = None
    if os.path.exists(path):
        with open(path, encoding='utf-8') as f:
            old = f.read()
    if old == text:
        report['unchanged'].append(path)
        return
    if old is not None and not force:
        report['differs, NOT overwritten (use --force)'].append(path)
        return
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w', encoding='utf-8') as f:
        f.write(text)
    report['written'].append(path)


def main(argv):
    force = '--force' in argv
    out = os.path.join(HERE, 'adoc')
    if '--out' in argv:
        out = os.path.abspath(argv[argv.index('--out') + 1])
    figs = {}

    def figure(d):
        figs[d._name] = d
        return d._name
    text = adoclib.serialise(story(), figure)
    report = {'written': [], 'unchanged': [], 'differs, NOT overwritten (use --force)': []}
    for name, d in figs.items():
        emit(os.path.join(out, 'images', name + '.drawio'), figexport.drawio(name, d), force, report)
        emit(os.path.join(out, 'images', name + '.svg'), figexport.svg(name, d), force, report)
    missing = sorted(k for k, v in waves.available().items() if not v)
    lost = [n for n in FIGURES.values() if n not in figs]
    adoc = os.path.join(out, NAME + '.adoc')
    if (missing or lost) and os.path.exists(adoc):
        print('NOT WRITTEN: %s: no VCD %s, figures not built: %s (run make_waves.sh); existing pictures are kept'
              % (adoc, ', '.join(missing) or '-', ', '.join(lost)))
    else:
        if missing or lost:
            print('WARNING: no VCD %s, figures not built: %s (run make_waves.sh)' % (', '.join(missing), ', '.join(lost)))
        emit(adoc, text, force, report)
    emit(os.path.join(out, 'docinfo.html'), adoclib.DOCINFO, force, report)
    for k, v in report.items():
        print('%s: %d' % (k, len(v)))
        if k != 'unchanged':
            for p in v:
                print('  ' + os.path.relpath(p, os.getcwd()))
    return 1 if report['differs, NOT overwritten (use --force)'] or missing or lost else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))

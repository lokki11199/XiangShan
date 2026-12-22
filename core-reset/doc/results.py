"""Readers of the results files of core-reset/verification for make_pdf.py. Every reader returns None when its
file is missing or was produced for the previous design (or the run did not finish), so that the document says
"нет результата" instead of printing an old number."""
import json
import os
import re
import subprocess

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
VER = os.path.join(ROOT, 'core-reset', 'verification')


# a results file of the previous design is told by its content (not by its date: the model results stay valid when
# only src/ changes, TESTPLAN 11)
OLD_DESIGN = {
    'results_rtl_dcache.txt': lambda t: 'KEEP+ISO2' in t or 'NO_REQ_IN_ISO' in t or 'rtl_dcache: runs=' not in t,
    'results_tile_iso.txt': lambda t: 'tile_iso: runs=' not in t,
    'results_elab.txt': lambda t: '7b16188' in t,
}
STATUS = {}     # name -> 'ok' | 'missing' | 'old'


def _read(name):
    txt = _read_any(name)
    STATUS[name] = 'missing' if txt is None else 'ok'
    if txt is not None and name in OLD_DESIGN and OLD_DESIGN[name](txt):
        STATUS[name] = 'old'
        return None
    return txt


def _read_any(name):
    p = os.path.join(VER, name)
    if not os.path.exists(p):
        return None
    try:
        return open(p, errors='replace').read()
    except OSError:
        return None


# ---------------------------------------------------------------- formal
def formal(name):
    """results_formal_<f|k>.txt (formal/run_formal.sh): sections "=== configuration X": prove 100 / 16, covers, mutants.
    Returns {'main': sec, 'tools': str, 'final': int} (sec: prove {rst: (res, sec)}, cover, covers,
    mutants [(name, res, cycle, props, engine)]). Also 'adapters' (results_formal_adapters)."""
    txt = _read('results_formal_%s.txt' % name)
    if txt is None:
        return None

    def newsec():
        return {'prove': {}, 'cover': None, 'covers': [], 'mutants': [], 'title': ''}
    r = {'main': newsec(), 'final': None, 'tools': None}
    cur = r['main']
    for line in txt.splitlines():
        m = re.match(r'=== configuration (\w+): (.*)', line)
        if m:
            cur = r['main']
            cur['title'] = m.group(2)
            continue
        m = re.match(r'(?:design|adapters) prove(?: rstCycles=(\d+))? \(.*?\): (\w+)\s+\(([\d.]+) sec\)', line)
        if m:
            cur['prove'][int(m.group(1) or 0)] = (m.group(2), float(m.group(3)))
            continue
        m = re.match(r'design\s+cover[^:]*: (\w+) \((\d+) reached: (.*)\)', line)
        if m:
            cur['cover'] = (m.group(1), int(m.group(2)))
            cur['covers'] = [(a, int(b)) for a, b in re.findall(r'(C\d+) step (\d+)', m.group(3))]
            continue
        m = re.match(r'(\w+)\s+(?:adapters )?bmc : (\w+) at cycle (\d+)\s*(.*)', line)
        if m:
            cur['mutants'].append((m.group(1), m.group(2), int(m.group(3)), m.group(4).split(), 'bmc'))
            continue
        m = re.match(r'(\w+)\s+bmc \d+ clean or >\d+s, \(pdr\): (\w+) at cycle (\d+)\s*(.*)', line)
        if m:
            cur['mutants'].append((m.group(1), m.group(2), int(m.group(3)), m.group(4).split(), 'pdr'))
            continue
        m = re.match(r'(?:formal|adapters): (\d+) unexpected', line)
        if m:
            r['final'] = int(m.group(1))
            continue
        if line.startswith('tools:'):
            r['tools'] = line[6:].strip()
    return r if r['final'] is not None else None


def adapters():
    r = formal('adapters')
    return r['main'] if r else None


def equiv():
    txt = _read('results_equiv.txt')
    if txt is None:
        return None
    rows = []
    for line in txt.splitlines():
        m = re.match(r'(\w+)\s+bmc(\d+): (\w+) ([\d.]+)s\s+prove: (\w+) ([\d.]+)s', line)
        if m:
            rows.append((m.group(1), int(m.group(2)), m.group(3), float(m.group(4)), m.group(5), float(m.group(6))))
    m = re.search(r'failed miters: (\d+)', txt)
    return {'rows': rows, 'failed': int(m.group(1)) if m else None}


# ---------------------------------------------------------------- regression
CFGS = ['FULL', 'CFG_KEEP']


def regress():
    """results_regress.txt: the same classification as scripts/regress_summary.py. None if the file or the summary
    regress_summary.txt is missing."""
    txt = _read('results_regress.txt')
    summ = _read('regress_summary.txt')
    if txt is None or summ is None:
        return None
    lines = [l for l in txt.splitlines() if l.startswith('CFG=')]
    skipped = [l for l in lines if ': SKIPPED' in l]
    lines = [l for l in lines if l not in skipped]
    mut = [l for l in lines if 'MUTANT' in l]
    naive = [l for l in lines if ' SCEN=4 ' in l]
    good = [l for l in lines if l not in mut and l not in naive]

    def broken(l):
        return 'BUILD-FAILED' in l or 'BENCH-ONLY' in l

    def caught(l):
        return not broken(l) and ('ERROR' in l or '%Error' in l or 'TIMEOUT' in l or 'RESULT: FAIL' in l)

    def reproduced(l):
        return not broken(l) and ('ERROR' in l or '%Error' in l or 'TIMEOUT' in l or 'problem reproduced' in l)

    def passed(l):
        return 'RESULT: PASS' in l and 'ERROR' not in l and '%Error' not in l and 'TIMEOUT' not in l

    cfg = lambda l: l.split()[0][4:]
    scen = lambda l: int(re.search(r'SCEN=(\d+)', l).group(1))
    res = {'cfg': {}, 'mut': {}, 'skipped': len(skipped), 'total': len(lines)}
    for c in CFGS:
        f = lambda L: [l for l in L if cfg(l) == c]
        res['cfg'][c] = {
            'design': len(f(good)), 'design_pass': sum(passed(l) for l in f(good)),
            'naive': len(f(naive)), 'naive_rep': sum(reproduced(l) for l in f(naive)),
            'mut': len(f(mut)), 'mut_caught': sum(caught(l) for l in f(mut)),
        }
        sc = {}
        for l in f(good):
            k = (scen(l), '+SLOW' in l)
            a = sc.setdefault(k, [0, 0])
            a[0] += 1
            a[1] += passed(l)
        res['cfg'][c]['by_scen'] = sc
    for l in mut:
        name = re.search(r'MUTANT=(\S+)', l).group(1)
        a = res['mut'].setdefault(name, {}).setdefault(cfg(l), {'runs': 0, 'ok': 0, 'scen': set()})
        a['runs'] += 1
        a['scen'].add(scen(l))
        a['ok'] += caught(l)
    res['not_ok'] = ([l[:160] for l in good if not passed(l)] + [l[:160] for l in mut if not caught(l)] +
                     [l[:160] for l in naive if not reproduced(l)])
    res['complete'] = bool(lines) and not res['not_ok'] and not skipped
    return res


# ---------------------------------------------------------------- soak and coverage
def soak(cfg):
    """results_soak_<FULL|CFG_KEEP>.log -> (runs, passed)"""
    txt = _read('results_soak_%s.log' % cfg)
    if txt is None:
        return None
    runs = len(re.findall(r'^###', txt, re.M))
    ok = len(re.findall(r'^RESULT: PASS', txt, re.M))
    return {'runs': runs, 'pass': ok}


def coverage(cfg):
    """coverage_<cfg>.json; if it is missing but the soak log exists, scripts/coverage.py is run on the log"""
    txt = _read('coverage_%s.json' % cfg)
    if txt is not None:
        try:
            return json.loads(txt)
        except ValueError:
            return None
    log = os.path.join(VER, 'results_soak_%s.log' % cfg)
    if os.path.exists(log):
        try:
            out = subprocess.run(['python3', os.path.join(VER, 'scripts', 'coverage.py'), log], capture_output=True,
                                 text=True, timeout=120).stdout
            return json.loads(out)
        except Exception:
            return None
    return None


def elab():
    """results_elab.txt: full elaboration of XSNoCTop (check.sh elab_noc)"""
    return _read('results_elab.txt')


def rare_seeds():
    txt = _read('scripts/rare_seeds.txt')
    if txt is None:
        return None
    rows = []
    for l in txt.splitlines():
        p = l.split()
        if len(p) >= 3:
            rows.append((p[0], p[1], p[2:]))
    return rows


def verilator_version():
    try:
        out = subprocess.run('. %s/scripts/env.sh >/dev/null 2>&1; verilator --version' % VER, shell=True,
                             capture_output=True, text=True, timeout=20, executable='/bin/bash').stdout.strip()
        return out
    except Exception:
        return None


def rtl_dcache():
    """results_rtl_dcache.txt (scripts/run_rtl_dcache.sh): "RTL CFG=.. CASE=.. SEED=.. CTRL=.. : RESULT: PASS|FAIL ..."
    and the summary line "rtl_dcache: runs=N pass=N fail=N mutant-runs=M caught=M". None if there is no file."""
    txt = _read('results_rtl_dcache.txt')
    if txt is None:
        return None
    rows = []
    for l in txt.splitlines():
        m = re.match(r'RTL CFG=(\S+) CASE=(\S+) SEED=(\d+) CTRL=(\S+) : RESULT: (\w+)(.*)', l)
        if m:
            rows.append({'cfg': m.group(1), 'case': m.group(2), 'seed': int(m.group(3)), 'ctrl': m.group(4),
                         'res': m.group(5), 'rest': m.group(6).strip()})
    summ = None
    m = re.search(r'rtl_dcache: runs=(\d+) pass=(\d+) fail=(\d+) mutant-runs=(\d+) caught=(\d+)', txt)
    if m:
        summ = tuple(int(x) for x in m.groups())
    return {'rows': rows, 'summary': summ, 'raw': txt}


def _summary(txt, name):
    """the last line "<name>: runs=.. pass=.. fail=.. mutant-runs=.. caught=.. [skipped=..]" or None"""
    m = re.findall(r'^%s: runs=(\d+) pass=(\d+) fail=(\d+) mutant-runs=(\d+) caught=(\d+)(?: skipped=(\d+))?' % name,
                   txt, re.M)
    if not m:
        return None
    return dict(zip(('runs', 'pass', 'fail', 'mruns', 'caught', 'skipped'), (int(x or 0) for x in m[-1])))


def _script(fname, name, line_re):
    """a results file of a script: its result lines and its summary line; None if missing, old or unfinished"""
    txt = _read(fname)
    if txt is None:
        return None
    summ = _summary(txt, name)
    if summ is None:
        STATUS[fname] = 'old'
        return None
    return {'rows': re.findall(line_re, txt, re.M), 'summary': summ, 'raw': txt}


def tile_iso():
    return _script('results_tile_iso.txt', 'tile_iso', r'^TILE CFG=(\w+)(?: MUTANT=(\w+))? : (.*)')


def beu():
    return _script('results_beu.txt', 'beu', r'^beu CFG=(\w+) CASE=(\S+) SEED=(\d+)(?: MUTANT=(\w+))? : RESULT: (.*)')


def neg_elab():
    return _script('results_neg_elab.txt', 'neg_elab', r'^NEG CASE=(\w+)( CONTROL)? : RESULT: (\w+) ?(.*)')


def cl2():
    r = _script('results_cl2.txt', 'cl2_release', r'^CL2 CFG=(\w+) CASE=(\w+) SEED=(\d+)(?: MUTANT=(\w+))? : RESULT: (\w+) ?(.*)')
    return r


def wfi():
    """results_wfi_wake.txt (scripts/run_wfi_wake.sh all)"""
    txt = _read('results_wfi_wake.txt')
    if txt is None:
        return None
    m = re.search(r'^wfi_wake: (\d+) unexpected', txt, re.M)
    if not m:
        STATUS['results_wfi_wake.txt'] = 'old'
        return None
    info = re.search(r'W0 wake by interrupts \(informative\): (.*)', txt)
    return {'unexpected': int(m.group(1)),
            'e4': 'E4 : RESULT: PASS' in txt,
            'rows': re.findall(r'^WFI CFG=copy CASE=(\w+) SEED=\d+(?: MUTANT=(\w+))? : RESULT: (\w+) ?(.*)', txt, re.M),
            'irq': re.findall(r'(\w+)(?:\(\w+\))?=(\w+)', info.group(1)) if info else []}


def ident():
    """identity of RTL with EnableCoreReset=false against f2145ad: lines of results_elab.txt"""
    txt = _read('results_elab.txt')
    if txt is None:
        return None
    return [l for l in txt.splitlines() if l.startswith(('identity', 'reference'))]


def wfi_diff():
    """the two-line change of the temporary copy of XSNoCTop (build/wfi/copy.diff, not in git)"""
    for p in (os.path.join(ROOT, 'build', 'wfi', 'copy.diff'),):
        if os.path.exists(p):
            return open(p, errors='replace').read()
    return None

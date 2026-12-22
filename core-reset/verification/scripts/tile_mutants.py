#!/usr/bin/env python3
"""Mutants of the tile isolation test and of the BEU test (TESTPLAN 7.1, 7.2): text patches of the generated XSTile.sv.

usage: tile_mutants.py <MUTANT> <XSTile.sv> <out.sv>
  TM1  PF_MASK_LATE          the prefetch bridge to L2 is masked by isolate instead of busy (T3)
  TM2  NO_SIDEBAND_ISO       cpu_halt of XSCore is not masked (T1)
  TM3  KEEP_RESET_WITH_CORE  KEEP: l1_reset_keep_reset of XSCore gets the reset of the core (T6)
  TM4  MASK_BY_ISOLATE       every side band mask uses isolate instead of busy (T1, T2)
  TM7  BLOCK_WIRE_BY_DRAIN   l1_reset_block is driven by drain (T8)
  TM8  EARLY_WIRE_BY_DRAIN   block of gate_ptw is driven by drain (T8)
  TM9  SYNC_SHARED           the synchroniser input of hart_reset is tied to 0 (T7)
  TM10 BEU_ERR_NOT_MASKED    beu_errors.dcache is not masked (B6)
firtool writes a mask as `~busy & x` or `busy ? 0 : x`; both forms are understood. A patch must apply exactly where it
says. Otherwise the script prints `SKIPPED (<reason>)` and exits 3; the run script reports it as a hole (the patch has
to be adapted to the RTL, the check is not changed for the patch). Exit 0 and `PATCHED <what>` when written.
"""
import re
import sys


def skipped(why):
    print("SKIPPED (%s)" % why)
    sys.exit(3)


def module_span(txt):
    m = re.search(r"^\s*module\s+XSTile\b.*?^\s*endmodule\b", txt, re.S | re.M)
    if not m:
        skipped("no module XSTile in the file")
    return m.start(), m.end()


def paren_end(text, i):
    depth = 0
    for j in range(i, len(text)):
        depth += {"(": 1, ")": -1}.get(text[j], 0)
        if depth == 0:
            return j
    skipped("unbalanced parentheses")


def instance(body, module_rx, inst_rx):
    """(start, end) of the port list of the only instance of module_rx named inst_rx."""
    hits = list(re.finditer(r"^[ \t]*(?:%s)\s+(?:%s)\s*\(" % (module_rx, inst_rx), body, re.M))
    if len(hits) != 1:
        skipped("%d instances %s %s (1 needed)" % (len(hits), module_rx, inst_rx))
    a = hits[0].end() - 1
    return a + 1, paren_end(body, a)


def conns(body, span, port_rx):
    """[(port, start, end)] of the expressions of the ports matching port_rx in an instance."""
    res, pos = [], span[0]
    rx = re.compile(r"\.(\w+)\s*\(")
    while True:
        m = rx.search(body, pos, span[1])
        if not m:
            return res
        e = paren_end(body, m.end() - 1)
        if re.fullmatch(port_rx, m.group(1)):
            res.append((m.group(1), m.end(), e))
        pos = e + 1


def ctl(body, port):
    """The net of an output of the controller."""
    m = re.search(r"\b_?\w*[Cc]oreResetCtrl\w*_io_%s\b" % port, body)
    if not m:
        skipped("no net of the controller output %s" % port)
    return m.group(0)


def L2(body):
    return instance(body, "L2Top", r"\w+")


def CORE(body):
    return instance(body, "XSCore", r"\w+")


def patch(body, repls):
    """repls: [(start, end, new)] not overlapping."""
    for a, b, new in sorted(repls, reverse=True):
        body = body[:a] + new + body[b:]
    return body


def unmask(expr, busy):
    """The expression of a masked signal without the mask: `~busy & x` -> x, `busy ? 0 : x` -> x."""
    e = " ".join(expr.split())
    b = re.escape(busy)
    for rx in (r"^~\s*%s\s*&\s*(.+)$" % b, r"^%s\s*\?\s*\d+'h0+\s*:\s*(.+)$" % b, r"^(.+?)\s*&\s*~\s*%s$" % b):
        m = re.match(rx, e)
        if m and busy not in m.group(1):
            return m.group(1)
    skipped("the mask of `%s` is neither ~busy & x nor busy ? 0 : x" % e)


def tm1(body):
    busy, iso = ctl(body, "busy"), ctl(body, "isolate")
    hits = [c for c in conns(body, L2(body), r"\w*pf_recv_in_\w+") if re.search(r"\b%s\b" % re.escape(busy), body[c[1]:c[2]])]
    if not any(c[0].endswith("addr_valid") for c in hits):
        skipped("TM1: no masked addr_valid of the prefetch bridge")
    repls = [(a, b, body[a:b].replace(busy, iso)) for _, a, b in hits]
    return patch(body, repls), "%s masked by isolate" % ", ".join(c[0] for c in hits)


def unmask_one(body, mut, port_rx):
    busy = ctl(body, "busy")
    hits = conns(body, L2(body), port_rx)
    if len(hits) != 1:
        skipped("%s: %d L2Top ports match %s (1 needed)" % (mut, len(hits), port_rx))
    name, a, b = hits[0]
    new = unmask(body[a:b], busy)
    return patch(body, [(a, b, new)]), "%s without mask: %s" % (name, new)


def tm2(body):
    return unmask_one(body, "TM2", r"io_cpu_halt_fromCore")


def tm3(body):
    core = CORE(body)
    rk = conns(body, core, r"io_l1_reset_keep_reset")
    rc = conns(body, core, r"reset")
    if len(rk) != 1 or len(rc) != 1:
        skipped("TM3: XSCore instance has %d l1_reset_keep_reset and %d reset connections (1 and 1 needed)" % (len(rk), len(rc)))
    new = body[rc[0][1]:rc[0][2]].strip()
    if body[rk[0][1]:rk[0][2]].strip() == new:
        skipped("TM3: keep_reset already connected to the core reset")
    return patch(body, [(rk[0][1], rk[0][2], new)]), "l1_reset_keep_reset <- " + new


def tm4(body):
    busy, iso = ctl(body, "busy"), ctl(body, "isolate")
    keep = [instance(body, r"CoreResetCtrl\w*", r"\w+"), CORE(body)]
    for m in re.finditer(r"^[ \t]*TLQuiesceGate(?:_\d+)?\s+(\w+)\s*\(", body, re.M):
        keep.append((m.end(), paren_end(body, m.end() - 1)))
    for rx in (r"^\s*assign\s+io_core_reset_busy\b[^;]*;", r"^\s*wire\s+%s\s*;" % re.escape(busy)):
        keep += [m.span() for m in re.finditer(rx, body, re.M)]
    repls = [(m.start(), m.end(), iso) for m in re.finditer(r"(?<![\w.])%s(?!\w)" % re.escape(busy), body)
             if not any(a <= m.start() < b for a, b in keep)]
    l2 = L2(body)
    if not any(l2[0] <= a < l2[1] for a, _, _ in repls):
        skipped("TM4: no mask by busy in the L2Top instance")
    return patch(body, repls), "%d uses of busy replaced by isolate" % len(repls)


def rewire(body, mut, span, port, old, new):
    hits = conns(body, span, port)
    if len(hits) != 1:
        skipped("%s: %d ports %s (1 needed)" % (mut, len(hits), port))
    name, a, b = hits[0]
    have = body[a:b].strip()
    if have != old:
        skipped("%s: %s is %s, not %s" % (mut, name, have, old))
    return patch(body, [(a, b, new)]), "%s <- %s" % (name, new)


def tm7(body):
    return rewire(body, "TM7", CORE(body), r"io_l1_reset_block", ctl(body, "busy"), ctl(body, "drain"))


def tm8(body):
    return rewire(body, "TM8", instance(body, r"TLQuiesceGate(?:_\d+)?", "gate_ptw"), r"io_block",
                  ctl(body, "busy"), ctl(body, "drain"))


def tm9(body):
    hits = []
    for m in re.finditer(r"^[ \t]*AsyncResetSynchronizerShiftReg\w*\s+\w+\s*\(", body, re.M):
        span = (m.end(), paren_end(body, m.end() - 1))
        hits += [c for c in conns(body, span, r"io_d") if body[c[1]:c[2]].strip() == "io_hart_reset"]
    if len(hits) != 1:
        skipped("TM9: %d synchronisers of io_hart_reset (1 needed)" % len(hits))
    return patch(body, [(hits[0][1], hits[0][2], "1'h0")]), "synchroniser of io_hart_reset <- 0"


def tm10(body):
    return unmask_one(body, "TM10", r"io_beu_errors_dcache_\w*valid")


def main():
    if len(sys.argv) != 4:
        print(__doc__); sys.exit(2)
    mut, src, dst = sys.argv[1:]
    txt = open(src).read()
    a, b = module_span(txt)
    f = {"TM1": tm1, "TM2": tm2, "TM3": tm3, "TM4": tm4, "TM7": tm7, "TM8": tm8, "TM9": tm9, "TM10": tm10}.get(mut)
    if f is None:
        print("unknown mutant " + mut); sys.exit(2)
    body, what = f(txt[a:b])
    open(dst, "w").write(txt[:a] + body + txt[b:])
    print("PATCHED " + what)


if __name__ == "__main__":
    main()

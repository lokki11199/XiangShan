#!/usr/bin/env python3
"""Structural checks of the elaborated RTL (TESTPLAN 8.2, E1..E3).

usage: elab_struct.py <rtl_dir> <off|full|keep|dcache_keep>
  off, full, keep: RTL of a full XSNoCTop elaboration
  E1 (full, keep): the top has the ports debug_reset, core_reset_req, core_reset_busy, core_in_reset; XSTile instantiates one
     CoreResetCtrl and the six gates gate_l1d, gate_l1i, gate_ptw, gate_i_mmio, gate_icachectrl, gate_d_mmio; no module
     TLResetIsolation or DCacheQuiesceUnit
  E2 keep: metaArray, errorArray, tagArray of the DCache are on l1_reset_keep_reset, bankedDataArray on the DCache reset;
     full: no l1_reset_keep port anywhere, all four arrays on the DCache reset
  E3 (off, EnableCoreReset = false): no CoreReset|QuiesceGate|l1_reset|core_reset_req|core_in_reset at all
  dcache_keep: RTL of the elaboration target dcache_keep (XSNoCTop is built with --remove-assert): the assertion on writes of
     the arrays under freeze exists and is disabled by l1_reset_keep_reset, not by the reset of the DCache
Prints `structural <cfg>: OK` or `structural <cfg>: <violations>`; exit code 0 / 1.
"""
import os
import re
import sys

OFF_NAMES = r"CoreReset|QuiesceGate|l1_reset|core_reset_req|core_in_reset"
GATES = ("gate_l1d", "gate_l1i", "gate_ptw", "gate_i_mmio", "gate_icachectrl", "gate_d_mmio")
ARRAYS = ("metaArray", "errorArray", "tagArray", "bankedDataArray")
ASSERT_MSG = "L1D array write while XSCore is isolated"


def sources(rtl):
    out = {}
    for d, _, fs in os.walk(rtl):
        for f in sorted(fs):
            if f.endswith((".sv", ".v")):
                p = os.path.join(d, f)
                out[p] = open(p, errors="replace").read()
    return out


def modules(src):
    mods = {}
    for txt in src.values():
        for m in re.finditer(r"^\s*module\s+(\w+)\b(.*?)^\s*endmodule\b", txt, re.S | re.M):
            mods.setdefault(m.group(1), m.group(0))
    return mods


def inst_reset(body, inst_rx):
    """{instance: expression of its .reset} for instances whose name matches inst_rx."""
    res = {}
    for m in re.finditer(r"^\s*\w+\s+(" + inst_rx + r")\s*\((.*?)\);", body, re.S | re.M):
        r = re.search(r"\.reset\s*\(([^()]*)\)", m.group(2))
        res[m.group(1)] = r.group(1).strip() if r else None
    return res


def dcache_modules(mods):
    """Modules that hold the meta array of the DCache."""
    return {n: b for n, b in mods.items() if re.search(r"^\s*L1CohMetaArray\w*\s+\w+\s*\(", b, re.M)}


def check_arrays(mods, keep, bad):
    dc = dcache_modules(mods)
    if len(dc) != 1:
        bad.append("E2: %d modules instantiate L1CohMetaArray (1 expected)" % len(dc))
        return
    body = next(iter(dc.values()))
    r = inst_reset(body, "|".join(a + r"\w*" for a in ARRAYS))
    for a in ARRAYS:
        ins = [k for k in r if k.startswith(a)]
        if not ins:
            bad.append("E2: no instance %s in the DCache" % a)
        for k in ins:
            want = "io_l1_reset_keep_reset" if keep and a != "bankedDataArray" else "reset"
            if r[k] != want:
                bad.append("E2: %s.reset = %s (%s expected)" % (k, r[k], want))


def check_assert(mods, bad):
    found = 0
    for name, body in mods.items():
        for at in re.finditer(re.escape(ASSERT_MSG), body):
            start = body.rfind("always", 0, at.start())
            if start < 0:
                continue   # a property in another form: not counted
            found += 1
            # only the conditions of the blocks still open at the message: the other assertions of the same `always`
            # are disabled by `reset` and must not be mixed in
            text = re.sub(r'"[^"\n]*"', lambda m: " " * len(m.group(0)), body[start:at.start()])
            stack = []
            for t in re.finditer(r"\bif \(((?:(?!\) begin|\bif \().)*?)\) begin|\bbegin\b|\bend\b", text, re.S):
                if t.group(0) != "end":
                    stack.append(t.group(1) or "")
                elif stack:
                    stack.pop()
            cond = " ".join(stack)
            # follow the named wires of the condition
            seen = set()
            todo = re.findall(r"\b[A-Za-z_]\w*\b", cond)
            while todo:
                w = todo.pop()
                if w in seen:
                    continue
                seen.add(w)
                for d in re.finditer(r"^\s*wire\s+(?:\[[^\]]*\]\s*)*" + re.escape(w) + r"\s*=\s*([^;]*);", body, re.M):
                    cond += " " + d.group(1)
                    todo += re.findall(r"\b[A-Za-z_]\w*\b", d.group(1))
            if "keep_reset" not in cond:
                bad.append("E2: the freeze assertion in %s does not look at l1_reset_keep_reset" % name)
            if re.search(r"(?<![\w.])reset(?!\w)", cond):
                bad.append("E2: the freeze assertion in %s is disabled by the reset of the DCache" % name)
    if not found:
        bad.append("E2: no assertion `%s` in the RTL" % ASSERT_MSG)


def main():
    if len(sys.argv) != 3 or sys.argv[2] not in ("off", "full", "keep", "dcache_keep"):
        print(__doc__); sys.exit(2)
    rtl, cfg = sys.argv[1:]
    src = sources(rtl)
    if not src:
        print("structural %s: no RTL in %s" % (cfg, rtl)); sys.exit(1)
    bad = []
    if cfg == "off":
        hits, files = set(), []
        for p, t in src.items():
            h = re.findall(OFF_NAMES, t)
            if h:
                hits.update(h)
                files.append(os.path.relpath(p, rtl))
        if hits:
            bad.append("E3: %s in %s" % (", ".join(sorted(hits)), ", ".join(sorted(files)[:10])))
    elif cfg == "dcache_keep":
        mods = modules(src)
        check_arrays(mods, True, bad)
        check_assert(mods, bad)
    else:
        mods = modules(src)
        top = mods.get("XSTop") or mods.get("XSNoCTop")
        if top is None:
            bad.append("E1: no top module XSTop / XSNoCTop")
        else:
            head = top[:top.find(");")]
            for p in ("debug_reset", "core_reset_req", "core_reset_busy", "core_in_reset"):
                if not re.search(r"\b\w*%s\b" % p, head):
                    bad.append("E1: top lacks a port *%s" % p)
        t = mods.get("XSTile")
        if t is None:
            bad.append("E1: no module XSTile")
        else:
            n = len(re.findall(r"^\s*CoreResetCtrl\w*\s+\w+\s*\(", t, re.M))
            if n != 1:
                bad.append("E1: XSTile has %d CoreResetCtrl instances" % n)
            gates = sorted(re.findall(r"^\s*TLQuiesceGate(?:_\d+)?\s+(\w+)\s*\(", t, re.M))
            if gates != sorted(GATES):
                bad.append("E1: XSTile has the gates %s, expected %s" % (gates, sorted(GATES)))
        for gone in ("TLResetIsolation", "DCacheQuiesceUnit"):
            if any(re.match(gone + r"\w*$", m) for m in mods):
                bad.append("E1: module %s still exists" % gone)
        check_arrays(mods, cfg == "keep", bad)
        if cfg == "full":
            where = sorted(os.path.relpath(p, rtl) for p, x in src.items() if "l1_reset_keep" in x)
            if where:
                bad.append("E2: l1_reset_keep port in FULL: %s" % ", ".join(where[:5]))
    print("structural %s: %s" % (cfg, "OK" if not bad else "; ".join(bad)))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()

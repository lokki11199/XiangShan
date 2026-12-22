#!/usr/bin/env python3
"""Generated part of the tests that run the RTL of XSTile with stubs (TESTPLAN 7.1 and 7.2).

usage: make_stubs.py <rtl_dir> <cfg> <out_dir> [--allow <file>] [--xstile <XSTile.sv used instead of the one in rtl_dir>]
                     [--cut XSCore,<L2 module>]
       make_stubs.py --l2-module <rtl_dir>       prints the module of the instance l2cache of L2Top
  rtl_dir  RTL of a full XSNoCTop elaboration (split Verilog, one file per module: build/noc_<cfg>/rtl)
  cfg      full | keep (only in the names of the generated files and in the messages)

Without --cut (or --cut XSCore,L2Top): tile isolation test. XSCore and L2Top are stubs:
     stub_XSCore_<cfg>.sv, stub_L2Top_<cfg>.sv  same module names and ports as in the RTL, with monitors
     tile_iso_dut_<cfg>.sv                      module tile_iso_dut: XSTile, its inputs driven, monitors of its outputs
     tile_iso_names_<cfg>.svh                   paths of the instances and the signals the bench reads
     tile_iso_files_<cfg>.f                     RTL files of XSTile without XSCore / L2Top (one per line)
     tile_iso_signals_<cfg>.txt                 every monitored signal and what is checked on it
With --cut XSCore,<L2 module>: BEU test, the real L2Top; XSCore is a driver of d_mmio and of the error outputs, the L2 is
a stub with all outputs 0, ready 1, and the ECC error driven by the bench:
     stub_XSCore_<cfg>.sv, stub_<L2 module>_<cfg>.sv, beu_dut_<cfg>.sv, beu_names_<cfg>.svh, beu_files_<cfg>.f

The list of the side band signals is built from the outputs of XSCore and their consumers in XSTile. Every output of
XSCore with a consumer must be a TileLink signal into a gate, a signal of the table of DESIGN 6.2 (RULES below) or be
named in the allow file; anything else is an error. A rule of REQUIRED without any consumer is an error too.
The monitors read the bench through $root.tile_iso_tb.<signal>.
"""
import os
import re
import sys

PORT = re.compile(r"^\s*(input|output|inout)\s+(?:wire\s+|logic\s+|reg\s+)?(?:\[(\d+):(\d+)\]\s*)?(\w+)\s*,?\s*(?://.*)?$")
MODDEF = re.compile(r"^\s*module\s+(\w+)\b")

# DESIGN 6.2: outputs of XSCore as seen on the tile side while busy: (regex on the XSCore port, value, check it counts in)
RULES = [
    (r"^io_msiAck$", "zero", "T1"),
    (r"^io_teemsiAck", "zero", "T1"),
    (r"^io_cpu_halt$", "zero", "T1"),
    (r"^io_cpu_critical_error$", "zero", "T1"),
    (r"^io_traceCoreInterface_toEncoder_", "zero", "T2"),
    (r"^io_beu_errors_", "zero", "T1"),
    (r"^io_l2_flush_en$", "zero", "T2"),
    (r"^io_l2PfCtrl_", "zero", "T3"),
    (r"^auto_\w*l2_pf_sender", "zero", "T3"),
    (r"^io_debugTopDown_", "zero", "T1"),
    (r"^io_l2_tlb_req_req_ready$", "zero", "T2"),
    (r"^io_l2_tlb_req_resp_valid$", "zero", "T2"),
    (r"^io_resetInFrontend$", "one", "T2"),
]
# outputs that must reach the tile side in every configuration with EnableCoreReset: none of them means a renamed or lost
# signal, not a pass
REQUIRED = [r"^io_msiAck$", r"^io_cpu_halt$", r"^io_cpu_critical_error$", r"toEncoder_priv$", r"toEncoder_mstatus$",
            r"toEncoder_groups_0_valid$", r"toEncoder_groups_0_bits_itype$", r"toEncoder_groups_0_bits_iretire$",
            r"^io_beu_errors_icache_\w*valid$", r"^io_beu_errors_dcache_\w*valid$", r"^io_beu_errors_uncache_\w*valid$",
            r"^io_l2_flush_en$", r"^io_l2PfCtrl_l2_pf_master_en$", r"l2_pf_sender_out_addr_valid$",
            r"l2_pf_sender_out_addr$", r"^io_l2_tlb_req_resp_valid$", r"^io_resetInFrontend$"]
# absent for a known reason: reported as `T2 SKIP` (not a pass)
KNOWN_ABSENT = {
    r"^io_teemsiAck": "no TEE IMSIC in this configuration",
    r"^io_debugTopDown_": "TopDown not built",
    r"^io_l2_tlb_req_req_ready$": "ready unused by CoupledL2, removed by firtool",
}
GATES = ["l1d", "l1i", "ptw", "i_mmio", "icachectrl", "d_mmio"]
GATE_NET = re.compile(r"^_gate_(\w+?)_auto_(in|out)_([a-e])_(valid|ready)$")


def die(msg):
    sys.stderr.write("make_stubs.py: " + msg + "\n")
    sys.exit(1)


def module_files(rtl):
    """{module name: file} of every module defined in the RTL directory (recursively)."""
    mods = {}
    for d, _, fs in os.walk(rtl):
        for f in sorted(fs):
            if not f.endswith((".sv", ".v")):
                continue
            p = os.path.join(d, f)
            with open(p, errors="replace") as fh:
                for ln in fh:
                    m = MODDEF.match(ln)
                    if m and m.group(1) not in mods:
                        mods[m.group(1)] = p
    return mods


_text = {}


def module_text(path, name):
    """The module without comments."""
    if (path, name) not in _text:
        with open(path, errors="replace") as fh:
            txt = fh.read()
        m = re.search(r"^\s*module\s+" + re.escape(name) + r"\b.*?^\s*endmodule\b", txt, re.S | re.M)
        if not m:
            die("module %s not found in %s" % (name, path))
        t = re.sub(r"/\*.*?\*/", " ", m.group(0), flags=re.S)
        _text[(path, name)] = re.sub(r"//[^\n]*", "", t)
    return _text[(path, name)]


def ports(text):
    """[(dir, width, name)] of the ANSI header of a module (firtool: one port per line, disallowPortDeclSharing)."""
    head = text[:text.index(");")] if ");" in text else text
    out = []
    for ln in head.splitlines()[1:]:
        m = PORT.match(ln)
        if m:
            w = abs(int(m.group(2)) - int(m.group(3))) + 1 if m.group(2) else 1
            out.append((m.group(1), w, m.group(4)))
    if not out:
        die("no ports parsed from the header:\n" + head[:400])
    return out


def paren_end(text, i):
    """Index of the parenthesis that closes text[i] == '('."""
    depth = 0
    for j in range(i, len(text)):
        if text[j] == "(":
            depth += 1
        elif text[j] == ")":
            depth -= 1
            if depth == 0:
                return j
    die("unbalanced parentheses")


def instances(text, known):
    """[(module, instance, {port: expression}, start, end)] of the instances of known modules in text."""
    res = []
    for m in re.finditer(r"^[ \t]*(\w+)\s+(\w+)\s*\(", text, re.M):
        if m.group(1) not in known or m.group(1) == "module":
            continue
        a = m.end() - 1
        b = paren_end(text, a)
        body, conns, pos = text[a + 1:b], {}, 0
        while True:
            c = re.compile(r"\.(\w+)\s*\(").search(body, pos)
            if not c:
                break
            e = paren_end(body, c.end() - 1)
            conns[c.group(1)] = " ".join(body[c.end():e].split())
            pos = e + 1
        res.append((m.group(1), m.group(2), conns, m.start(), b + 1))
    return res


def closure(top, mods, cut):
    seen, todo, missing = [], [top], set()
    while todo:
        m = todo.pop()
        if m in seen or m in cut:
            continue
        seen.append(m)
        txt = module_text(mods[m], m)
        for ins in instances(txt, mods):
            todo.append(ins[0])
        for mm in re.finditer(r"^\s*([A-Z]\w*)\s+(?:#\s*\(.*?\)\s*)?\w+\s*\(", txt, re.M):
            if mm.group(1) not in mods:   # instances of modules that are not in the directory
                missing.add(mm.group(1))
    return seen, missing


class Tile:
    """XSTile: its instances, wires and who reads each net."""

    def __init__(self, rtl, xstile_override):
        self.mods = module_files(rtl)
        for m in ("XSTile", "XSCore", "L2Top"):
            if m not in self.mods:
                die("module %s not found under %s (names differ in this RTL?)" % (m, rtl))
        self.path = xstile_override or self.mods["XSTile"]
        self.txt = module_text(self.path, "XSTile")
        self.insts = instances(self.txt, self.mods)
        self.ports = ports(self.txt)
        self.wires = {m.group(1): m.group(2) for m in
                      re.finditer(r"^\s*wire\s+(?:\[[^\]]*\]\s*)*(\w+)\s*=\s*([^;]*);", self.txt, re.M)}
        self.assigns = {m.group(1): m.group(2) for m in
                        re.finditer(r"^\s*assign\s+(\w+)\s*=\s*([^;]*);", self.txt, re.M)}
        self.core = self.one("XSCore")
        self.l2 = self.one("L2Top")
        ctl = [i for i in self.insts if i[0].startswith("CoreResetCtrl")]
        if len(ctl) != 1:
            die("XSTile: %d instances of CoreResetCtrl (1 expected)" % len(ctl))
        self.ctl = ctl[0]
        self.gates = {i[1]: i for i in self.insts if re.match(r"TLQuiesceGate(_\d+)?$", i[0])}

    def one(self, module):
        r = [i for i in self.insts if i[0] == module]
        if len(r) != 1:
            die("XSTile: %d instances of %s (1 expected)" % (len(r), module))
        return r[0]

    def mports(self, module):
        return ports(module_text(self.mods[module], module))

    def consumers(self, net, seen=None):
        """{(instance or 'XSTile', port)} that read the net, through wires and assigns."""
        seen = seen if seen is not None else set()
        if net in seen:
            return set()
        seen.add(net)
        word = re.compile(r"(?<![\w.])" + re.escape(net) + r"(?!\w)")
        res = set()
        for mod, inst, conns, _, _ in self.insts:
            dirs = {n: d for d, _, n in self.mports(mod)}
            for p, e in conns.items():
                if dirs.get(p) == "input" and word.search(e):
                    res.add((inst, p))
        outs = {n for d, _, n in self.ports if d == "output"}
        for table in (self.wires, self.assigns):
            for name, e in table.items():
                if word.search(e):
                    res |= {("XSTile", name)} if name in outs else self.consumers(name, seen)
        for m in re.finditer(r"^\s*always\b.*?^\s*end\b", self.txt, re.S | re.M):
            if word.search(m.group(0)):
                die("XSTile: %s is read in an always block: not handled" % net)
        return res


def qualifier(name, names):
    """The valid signal that qualifies a data field, or None."""
    m = re.match(r"^(.*)_pf_source$", name)
    if m and m.group(1) + "_addr_valid" in names:
        return m.group(1) + "_addr_valid"
    # trace: L2Top captures toEncoder.priv and .trap with RegEnable on groups(0).valid
    m = re.match(r"^(.*_toEncoder)_(priv|trap_\w+)$", name)
    if m and m.group(1) + "_groups_0_valid" in names:
        return m.group(1) + "_groups_0_valid"
    m = re.match(r"^(.*)_bits(_.*)?$", name)
    if m and m.group(1) + "_valid" in names:
        return m.group(1) + "_valid"
    if not name.endswith("_valid") and name + "_valid" in names:
        return name + "_valid"
    return None


def load_allow(path):
    pats = []
    if path and os.path.exists(path):
        for ln in open(path):
            ln = ln.split("#", 1)[0].strip()
            if ln:
                pats.append(re.compile(ln))
    return pats


def vec(w):
    return "" if w == 1 else "[%d:0] " % (w - 1)


def head(rtl, cfg, what, module, plist):
    s = ["// generated by scripts/make_stubs.py from %s (%s): %s" % (rtl, cfg, what), "module %s(" % module]
    s.append(",\n".join("  %-6s %s%s" % (d, vec(w), n) for d, w, n in plist))
    s.append(");")
    return s


def monitors(where, checks, stable, b_ready_full, names, allow):
    """SystemVerilog of the monitors of one module.
    checks: {port: (value, group)} side band from XSCore, held at the value every cycle while busy
    tl:     ports with value 'tl' in checks: TileLink handshake of a gate, 0 while isolated
    stable: [(width, port)] ports that must not change while isolated (data qualified by a low valid excepted)
    b_ready_full: B ready of the gate of L1D to L2 in FULL, high while isolated (the gate takes Probes itself)"""
    code, rep, fin = [], [], []
    code.append("  // ---- monitors (generated)")
    code.append("  wire ti_chk_stable = $root.tile_iso_tb.chk_stable, ti_chk_busy = $root.tile_iso_tb.chk_busy, ti_chk_iso = $root.tile_iso_tb.chk_iso;")
    code.append("  int n_t1 = 0, n_t2 = 0, n_t3 = 0;")

    def err(group, msg, val):
        return ('begin n_%s++; if (n_%s <= 20) $display("[%%0t] ERROR %s: %s %s = %%h", $time, %s); end'
                % (group.lower(), group.lower(), group, where, msg, val))

    for n, (value, group) in sorted(checks.items()):
        if value == "tl":
            cond = "ti_chk_iso && %s !== %s" % (n, "1'b1" if n == b_ready_full else "1'b0")
            what = "while isolated (%s expected)" % ("1, the gate takes Probes," if n == b_ready_full else "0")
        else:
            cond = "ti_chk_busy && %s !== %s" % (n, "'0" if value == "zero" else "'1")
            what = "while busy (%s expected)" % ("0" if value == "zero" else "1")
        code.append("  always @(posedge clock) if (%s) %s" % (cond, err(group, "%s %s" % (n, what), n)))
        rep.append("%-8s %-72s %s %s" % (where, n, group, what))
    for w, n in stable:
        if any(p.search(n) for p in allow) or n == b_ready_full:
            rep.append("%-8s %-72s T1 stability: allowed" % (where, n))
            continue
        q = qualifier(n, names)
        code.append("  logic %sq_%s; int c_%s = 0;" % (vec(w), n, n))
        cond = "ti_chk_stable && %s !== q_%s" % (n, n) + (" && (%s || q_%s)" % (q, q) if q else "")
        code.append("  always @(posedge clock) begin")
        code.append("    q_%s <= %s;" % (n, n))
        code.append("    if (%s) c_%s++;" % (cond, n))
        code.append("    if (%s) %s" % (cond, err("T1", "%s changed while isolated," % n, n)))
        code.append("  end")
        fin.append('    if (c_%s != 0) $display("T1 summary: %s %s changed in %%0d cycles while isolated", c_%s);' % (n, where, n, n))
    code.append("  final begin")
    code.extend(fin)
    code.append("  end")
    return code, rep


def reset_and_clock(n, w):
    if re.search(r"reset", n, re.I):
        return "{%d{reset}}" % w if w > 1 else "reset"
    if re.search(r"clock", n, re.I):
        return "clock"
    return None


def wrapper(rtl, cfg, tile, module, extra_ports, conn_of, body):
    """XSTile with its inputs tied: clock, reset, conn_of(name) or constants (active-low `_n` inputs 1, the rest 0)."""
    s = ["// generated by scripts/make_stubs.py from %s (%s): XSTile with its inputs driven by the bench" % (rtl, cfg),
         "module %s(%s);" % (module, extra_ports)]
    conns = []
    for d, w, n in tile.ports:
        if n in ("clock", "reset"):
            conns.append(".%s(%s)" % (n, n))
        elif d == "input":
            conns.append(".%s(%s)" % (n, conn_of(n) or ("'1" if re.search(r"_n$", n) else "'0")))
        else:
            s.append("  wire %s%s;" % (vec(w), n))
            conns.append(".%s(%s)" % (n, n))
    s.append("  XSTile u_tile (\n    " + ",\n    ".join(conns) + ");")
    s.extend(body)
    s.append("endmodule")
    return "\n".join(s) + "\n"


def find_port(plist, rx, d):
    r = [n for dd, _, n in plist if dd == d and re.search(rx, n)]
    if len(r) != 1:
        die("%d %s ports match %s (one expected): %s" % (len(r), d, rx, r))
    return r[0]


def write_files(path, tile, cut, override):
    files, missing = closure("XSTile", tile.mods, cut)
    if missing:
        die("modules instantiated under XSTile but not defined in the RTL: %s" % sorted(missing))
    with open(path, "w") as f:
        for m in files:
            f.write((override if (m == "XSTile" and override) else tile.mods[m]) + "\n")
    return len(files)


# ---------------------------------------------------------------------------------------------- tile isolation test
def tile_iso(rtl, cfg, out, tile, allow, override):
    cports, lports = tile.mports("XSCore"), tile.mports("L2Top")
    core_conns, l2_conns = tile.core[2], tile.l2[2]
    for n in ("clock", "reset"):
        if n not in {p for _, _, p in cports} or n not in {p for _, _, p in lports}:
            die("XSCore / L2Top: no %s port" % n)
    missing_gates = [g for g in GATES if "gate_" + g not in tile.gates]
    if missing_gates or len(tile.gates) != len(GATES):
        die("XSTile: gates %s, expected gate_{%s}" % (sorted(tile.gates), ",".join(GATES)))

    # ---- classify the outputs of XSCore by their consumers in XSTile
    core_checks, l2_checks, tile_checks = {}, {}, {}
    where = {"tile": tile_checks, tile.l2[1]: l2_checks}
    ruled, errors, classes = {}, [], []
    for d, w, n in cports:
        if d != "output":
            continue
        net = core_conns.get(n, "")
        if not net:
            classes.append("XSCore %s: no consumer (unused)" % n)
            continue
        cons = tile.consumers(net)
        rule = next((r for r in RULES if re.search(r[0], n)), None)
        allowed = any(p.search(n) for p in allow)
        if rule:
            for inst, p in cons:
                if inst == "XSTile":
                    tile_checks[p] = (rule[1], rule[2])
                elif inst == tile.l2[1]:
                    l2_checks[p] = (rule[1], rule[2])
                elif inst != tile.ctl[1]:
                    errors.append("%s of XSCore reaches %s.%s: no monitor there" % (n, inst, p))
            if any(inst in ("XSTile", tile.l2[1]) for inst, _ in cons):
                ruled[n] = rule
        elif allowed:
            classes.append("XSCore %s: allowed (%s)" % (n, ", ".join("%s.%s" % c for c in sorted(cons)) or "no consumer"))
        elif cons and not all(inst.startswith("gate_") for inst, _ in cons):
            errors.append("output %s of XSCore is neither in the table of DESIGN 6.2 nor in the allow list (read by %s)"
                          % (n, ", ".join("%s.%s" % c for c in sorted(cons))))
    # the port l2_flush_en of the tile exists with EnablePowerDown only (elab/xsnoctop_full.yml)
    has_flush = any(re.search(r"l2_flush_en$", n) for d, _, n in tile.ports if d == "output")
    absent = [r for r in REQUIRED if not any(re.search(r, n) for n in ruled) and (has_flush or r != r"^io_l2_flush_en$")]
    errors += ["no consumer on the tile side for any XSCore output matching %s (renamed or removed?)" % r for r in absent]
    skip = ["%s: no such signal in this configuration (%s)" % (r, why) for r, why in KNOWN_ABSENT.items()
            if not any(re.search(r, n) for n in ruled)]
    if not has_flush:
        skip.append("^io_l2_flush_en$: no such tile port without EnablePowerDown, the l2_flush_en check of T2 is not run")
    if errors:
        die("side band of XSCore:\n  " + "\n  ".join(errors))
    if has_flush and not any(re.search(r"l2_flush_en$", p) for p in tile_checks):
        die("the tile port l2_flush_en is not driven by XSCore")
    tile_checks[find_port(tile.ports, r"hartIsInReset$", "output")] = ("one", "T2")

    # ---- the TileLink handshakes of the gates, on both sides
    a_far = {}       # gate -> (signal on the far side of the gate from the source of A)
    tile_a_src = []  # outputs of L2Top that offer A to a gate (icachectrl: the core is the manager)
    b_full = None
    for d, w, n in lports:
        m = GATE_NET.match(l2_conns.get(n, ""))
        if d == "input" and m:
            l2_checks[n] = ("tl", "T1")
            g = m.group(1)
            if m.group(3, 4) == ("a", "valid"):
                a_far[g] = "`TI_L2.%s" % n
            if g == "l1d" and m.group(3, 4) == ("b", "ready") and cfg == "full":
                b_full = n
    for d, w, n in cports:
        m = GATE_NET.match(core_conns.get(n, ""))
        if d == "input" and m:
            core_checks[n] = ("tl", "T1")
            if m.group(3, 4) == ("a", "valid"):
                a_far[m.group(1)] = "`TI_CORE.%s" % n
    for g in GATES:
        if g not in a_far:
            die("gate_%s: no signal for the A valid behind the gate" % g)
        e = tile.gates["gate_" + g][2].get("auto_in_a_valid", "")
        for d, w, n in lports:
            if d == "output" and l2_conns.get(n) == e:
                tile_a_src.append(n)
    if len(tile_a_src) != 1:
        die("expected one L2Top output that offers A to a gate (icachectrl), found %s" % tile_a_src)

    # ---- XSCore stub
    cnames = {n for _, _, n in cports}
    outs = [(w, n) for d, w, n in cports if d == "output"]
    total = sum(w for w, _ in outs) or 1
    nw = (total + 31) // 32

    def cin(rx):
        return next((n for d, _, n in cports if d == "input" and re.search(rx, n)), None)

    block, freeze, keep_reset = cin(r"l1_reset_block$"), cin(r"l1_reset_keep_freeze$"), cin(r"l1_reset_keep_reset$")
    if not block:
        die("XSCore has no l1_reset_block input: not a configuration with EnableCoreReset")
    s = head(rtl, cfg, "stub of XSCore for the tile isolation test", "XSCore", cports)
    s.append("  wire iso = $root.tile_iso_tb.iso_now, bsy = $root.tile_iso_tb.busy_now;")
    s.append("  logic [%d:0][31:0] rw; logic cyc0 = 1'b0;" % (nw - 1))
    s.append("  always @(posedge clock) begin cyc0 <= !cyc0; for (int i = 0; i < %d; i++) rw[i] <= $urandom; end" % nw)
    s.append("  wire [%d:0] rv = rw;" % (nw * 32 - 1))
    s.append("  wire [%d:0] side = cyc0 ? '1 : rv;   // side band: ones in every other cycle" % (nw * 32 - 1))
    s.append("  // the first 1..4 cycles of its reset: every output random (reset domain crossing)")
    s.append("  logic rst_q = 1'b0; logic [2:0] garb_n = 3'd0;")
    s.append("  always @(posedge clock) begin rst_q <= reset; if (reset && !rst_q) garb_n <= 3'($urandom_range(1, 4)); else if (garb_n != 0) garb_n <= garb_n - 3'd1; end")
    s.append("  wire garb = reset && (!rst_q || garb_n != 0);")
    s.append("  // the DCache: missIdle 20 cycles after block, idle 10 cycles later")
    s.append("  logic [5:0] blk_cnt; logic [2:0] fe_cnt;")
    s.append("  always @(posedge clock or posedge reset)")
    s.append("    if (reset) begin blk_cnt <= '0; fe_cnt <= 3'd4; end")
    s.append("    else begin blk_cnt <= !%s ? '0 : (blk_cnt < 6'd63 ? blk_cnt + 6'd1 : blk_cnt); if (fe_cnt != 0) fe_cnt <= fe_cnt - 3'd1; end" % block)
    s.append("  wire ti_fe = reset || fe_cnt != 0, ti_reset = reset;")
    s.append("  wire ti_block = %s;" % block)
    s.append("  wire ti_freeze = %s;" % (freeze or "1'b0"))
    s.append("  wire ti_keep_reset = %s;" % (keep_reset or "1'b0"))
    off, counted = 0, []
    for w, n in outs:
        r, sd = "rv[%d +: %d]" % (off, w), "side[%d +: %d]" % (off, w)
        off += w
        tl = n.startswith("auto_") and "pf_sender" not in n and re.search(r"_[a-e]_(valid|ready)$", n)
        if re.search(r"l1_reset_missIdle$", n):
            e = "garb || iso ? %s : %s && blk_cnt >= 6'd20" % (r, block)
        elif re.search(r"l1_reset_idle$", n):
            e = "garb || iso ? %s : %s && blk_cnt >= 6'd30" % (r, block)
        elif re.search(r"resetInFrontend$", n):
            e = "garb ? %s : ti_fe" % r
        elif re.search(r"l2_flush_en$", n):
            e = "bsy ? 1'b1 : %s" % r
        elif tl and n.endswith("_a_valid"):
            e = "garb || iso ? %s : 1'b1" % r        # offered and never taken (L2Top stub: ready 0): for T8
        elif tl and n.endswith("_valid"):
            e = "garb || iso ? %s : 1'b0" % r
        elif tl:
            e = "garb || iso ? %s : 1'b%d" % (r, 0 if "icachectrl" in n else 1)
        elif n.startswith("auto_") and "pf_sender" not in n:
            e = r
        else:
            e = sd
        s.append("  assign %s = %s;" % (n, e))
        if n in ruled and ruled[n][1] != "" and not re.search(r"resetInFrontend$", n):
            counted.append(n)
    s.append("  // the monitors are not vacuous: every side band output was nonzero while busy")
    for n in counted:
        s.append("  int s_%s = 0;" % n)
        s.append("  always @(posedge clock) if ($root.tile_iso_tb.chk_busy && (|%s)) s_%s++;" % (n, n))
    s.append("  function automatic int vacuous();")
    s.append("    int v = 0;")
    for n in counted:
        s.append('    if (s_%s == 0) begin v++; $display("ERROR: bench: %s was never nonzero while busy"); end' % (n, n))
    flush = next((n for n in counted if re.search(r"l2_flush_en$", n)), None)
    s.append("    return v;")
    s.append("  endfunction")
    s.append("  int n_flush_quiesce = 0;")
    if flush:
        s.append("  always @(posedge clock) if ($root.tile_iso_tb.chk_busy && $root.tile_iso_tb.st_now == 3'd1 && %s) n_flush_quiesce++;" % flush)
    code, rep_core = monitors("XSCore", core_checks, [], None, cnames, allow)
    s.extend(code)
    s.append("endmodule")
    open(os.path.join(out, "stub_XSCore_%s.sv" % cfg), "w").write("\n".join(s) + "\n")

    # ---- L2Top stub
    lnames = {n for _, _, n in lports}
    s = head(rtl, cfg, "stub of L2Top for the tile isolation test", "L2Top", lports)
    for d, w, n in lports:
        if d != "output":
            continue
        e = reset_and_clock(n, w)
        if e is None:
            # the request of L2 to the core's TLB and the A of the client of icachectrl are always offered
            e = "1'b1" if (re.search(r"l2_tlb_req_req_valid$", n) or n in tile_a_src) else "'0"
        s.append("  assign %s = %s;" % (n, e))
    stable = [(w, n) for d, w, n in lports if d == "input" and n not in ("clock", "reset")]
    code, rep_l2 = monitors("L2Top", l2_checks, stable, b_full, lnames, allow)
    s.extend(code)
    s.append("endmodule")
    open(os.path.join(out, "stub_L2Top_%s.sv" % cfg), "w").write("\n".join(s) + "\n")

    # ---- XSTile wrapper
    req = {find_port(tile.ports, r"debug_reset$", "input"): "req_debug",
           find_port(tile.ports, r"hart_reset$", "input"): "req_hart",
           find_port(tile.ports, r"core_reset_req$", "input"): "req_cluster"}
    o_busy = find_port(tile.ports, r"core_reset_busy$", "output")
    o_inr = find_port(tile.ports, r"core_in_reset$", "output")
    o_hir = find_port(tile.ports, r"hartIsInReset$", "output")
    mon_out = [(w, n) for d, w, n in tile.ports if d == "output"]
    code, rep_t = monitors("XSTile", tile_checks, mon_out, None, {n for _, n in mon_out}, allow)
    body = ["  assign ti_core_reset_busy = %s; assign ti_core_in_reset = %s; assign ti_hart_in_reset = %s;" % (o_busy, o_inr, o_hir)]
    body += code
    open(os.path.join(out, "tile_iso_dut_%s.sv" % cfg), "w").write(wrapper(
        rtl, cfg, tile, "tile_iso_dut",
        "input clock, input reset, input req_debug, input req_hart, input req_cluster,\n"
        "                    output ti_core_reset_busy, output ti_core_in_reset, output ti_hart_in_reset",
        lambda n: req.get(n), body))

    # ---- names, files, report
    with open(os.path.join(out, "tile_iso_names_%s.svh" % cfg), "w") as f:
        f.write("// generated by scripts/make_stubs.py (%s)\n" % cfg)
        f.write("`define TI_CORE tile_iso_tb.dut.u_tile.%s\n" % tile.core[1])
        f.write("`define TI_L2 tile_iso_tb.dut.u_tile.%s\n" % tile.l2[1])
        f.write("`define TI_CTRL tile_iso_tb.dut.u_tile.%s\n" % tile.ctl[1])
        f.write("`define TI_CFG \"%s\"\n" % cfg)
        f.write("`define TI_N_GATES %d\n" % len(tile.gates))
        for g in GATES:
            f.write("`define TI_A_%s %s\n" % (g, a_far[g].replace("`TI_L2", "`TI_L2").strip()))
        if freeze:
            f.write("`define TI_HAS_FREEZE\n")
        if keep_reset:
            f.write("`define TI_HAS_KEEP_RESET\n")
        if has_flush:
            f.write("`define TI_HAS_FLUSH\n")
        f.write("`define TI_T2_SKIP \"%s\"\n" % "; ".join(skip).replace("\\", "/").replace('"', "'"))
    nfiles = write_files(os.path.join(out, "tile_iso_files_%s.f" % cfg), tile, {"XSCore", "L2Top"}, override)
    with open(os.path.join(out, "tile_iso_signals_%s.txt" % cfg), "w") as f:
        f.write("# %s: core %s, l2top %s, controller %s, keep_reset %s, freeze %s\n"
                % (cfg, tile.core[1], tile.l2[1], tile.ctl[1], keep_reset, freeze))
        f.write("# T2 SKIP: %s\n" % ("; ".join(skip) or "none"))
        f.write("\n".join(classes + rep_core + rep_l2 + rep_t) + "\n")
    print("make_stubs %s: %d modules, %d side band monitors (L2Top %d, XSTile %d), %d TileLink handshake monitors, keep_reset %s%s"
          % (cfg, nfiles,
             sum(1 for c in (l2_checks, tile_checks) for v in c.values() if v[0] != "tl"),
             sum(1 for v in l2_checks.values() if v[0] != "tl"), len(tile_checks),
             sum(1 for c in (core_checks, l2_checks) for v in c.values() if v[0] == "tl"),
             keep_reset or "-", "; T2 SKIP: " + "; ".join(skip) if skip else ""))


# ---------------------------------------------------------------------------------------------------------- BEU test
def beu(rtl, cfg, out, tile, l2mod, override):
    cports = tile.mports("XSCore")
    if l2mod not in tile.mods:
        die("L2 module %s not found" % l2mod)
    mports = tile.mports(l2mod)
    gate = tile.gates.get("gate_d_mmio")
    if not gate:
        die("XSTile: no gate_d_mmio")
    net = gate[2].get("auto_in_a_valid", "")
    a_valid = next((n for d, _, n in cports if d == "output" and tile.core[2].get(n) == net), None)
    if not a_valid or not a_valid.endswith("_a_valid"):
        die("XSCore: no output drives the A valid of gate_d_mmio")
    pre = a_valid[:-len("a_valid")]              # auto_..._out_

    def cp(rx, d):
        return find_port(cports, rx, d)

    block = cp(r"l1_reset_block$", "input")
    miss, idle, fe = cp(r"l1_reset_missIdle$", "output"), cp(r"l1_reset_idle$", "output"), cp(r"resetInFrontend$", "output")
    nmi = cp(r"beu_local_int_sink_in_0$", "input")
    errs = {k: (cp(r"beu_errors_%s_\w*valid$" % k, "output"), cp(r"beu_errors_%s_\w*bits$" % k, "output"))
            for k in ("icache", "dcache", "uncache")}

    s = head(rtl, cfg, "XSCore of the BEU test: the bench drives d_mmio and the errors", "XSCore", cports)
    s.append("  logic rst_q = 1'b0; logic [5:0] blk_cnt; logic [2:0] fe_cnt; logic [2:0] rnd; logic [47:0] rnd_a;")
    s.append("  always @(posedge clock) begin rnd <= $urandom; rnd_a <= {$urandom, $urandom}; end")
    s.append("  always @(posedge clock or posedge reset)")
    s.append("    if (reset) begin blk_cnt <= '0; fe_cnt <= 3'd4; end")
    s.append("    else begin blk_cnt <= !%s ? '0 : (blk_cnt < 6'd63 ? blk_cnt + 6'd1 : blk_cnt); if (fe_cnt != 0) fe_cnt <= fe_cnt - 3'd1; end" % block)
    s.append("  wire ti_reset = reset;")
    s.append("  wire err_mode = $root.beu_tb.err_mode, bsy = $root.beu_tb.busy_now;")
    drive = {miss: "%s && blk_cnt >= 6'd20" % block, idle: "%s && blk_cnt >= 6'd30" % block,
             fe: "reset || fe_cnt != 0"}
    for i, k in enumerate(("icache", "dcache", "uncache")):
        v, b = errs[k]
        # B6: all three valid from the first busy cycle, random under the asynchronous reset
        drive[v] = "err_mode ? (bsy && (!reset || rnd[%d])) : $root.beu_tb.err_pulse[%d]" % (i, i)
        drive[b] = "err_mode ? rnd_a : $root.beu_tb.err_addr"
    drive[pre + "a_valid"] = "!reset && $root.beu_tb.a_valid"
    drive[pre + "a_bits_opcode"] = "$root.beu_tb.a_opcode"
    drive[pre + "a_bits_size"] = "2'd3"
    drive[pre + "a_bits_address"] = "$root.beu_tb.a_address"
    drive[pre + "a_bits_mask"] = "8'hff"
    drive[pre + "a_bits_data"] = "$root.beu_tb.a_data"
    drive[pre + "d_ready"] = "1'b1"
    known = {n for d, _, n in cports if d == "output"}
    for p in (pre + "a_valid", pre + "a_bits_opcode", pre + "a_bits_address", pre + "a_bits_data", pre + "d_ready"):
        if p not in known:
            die("XSCore: no port %s" % p)
    for d, w, n in cports:
        if d != "output":
            continue
        e = drive.get(n)
        if e is None:
            ready = n.startswith("auto_") and re.search(r"_[bd]_ready$", n) and "icachectrl" not in n
            e = "1'b1" if ready else "'0"
        s.append("  assign %s = %s;" % (n, e))
    s.append("endmodule")
    open(os.path.join(out, "stub_XSCore_%s.sv" % cfg), "w").write("\n".join(s) + "\n")

    s = head(rtl, cfg, "stub of the L2 for the BEU test: outputs 0, ready 1, ECC error from the bench", l2mod, mports)
    mnames = {n for d, _, n in mports if d == "output"}
    for n in ("io_error_valid", "io_error_address"):
        if n not in mnames:
            die("%s: no output %s" % (l2mod, n))
    for d, w, n in mports:
        if d != "output":
            continue
        e = reset_and_clock(n, w)
        if n == "io_error_valid":
            e = "$root.beu_tb.l2_err_valid"
        elif n == "io_error_address":
            e = "$root.beu_tb.err_addr[%d:0]" % (w - 1)
        elif e is None:
            e = "1'b1" if re.search(r"_ready$", n) else "'0"
        s.append("  assign %s = %s;" % (n, e))
    s.append("endmodule")
    open(os.path.join(out, "stub_%s_%s.sv" % (l2mod, cfg)), "w").write("\n".join(s) + "\n")

    req = find_port(tile.ports, r"core_reset_req$", "input")
    o_busy = find_port(tile.ports, r"core_reset_busy$", "output")
    plic = find_port(tile.ports, r"^auto_l2top_inner_beu_int\w*_out_0$", "output")
    body = ["  assign beu_busy = %s; assign beu_plic = %s;" % (o_busy, plic)]
    open(os.path.join(out, "beu_dut_%s.sv" % cfg), "w").write(wrapper(
        rtl, cfg, tile, "beu_dut", "input clock, input reset, input req_cluster, output beu_busy, output beu_plic",
        lambda n: "req_cluster" if n == req else None, body))
    with open(os.path.join(out, "beu_names_%s.svh" % cfg), "w") as f:
        f.write("// generated by scripts/make_stubs.py (%s)\n" % cfg)
        f.write("`define BEU_CORE beu_tb.dut.u_tile.%s\n" % tile.core[1])
        f.write("`define BEU_CFG \"%s\"\n" % cfg)
        f.write("`define BEU_NMI `BEU_CORE.%s\n" % nmi)
        f.write("`define BEU_ERR_ANY (%s)\n" % " | ".join("`BEU_CORE.%s" % errs[k][0] for k in errs))
        for sig in ("a_ready", "d_valid", "d_bits_data"):
            p = find_port(cports, "^%s%s$" % (re.escape(pre), sig), "input")
            f.write("`define BEU_%s `BEU_CORE.%s\n" % (sig.upper(), p))
    nfiles = write_files(os.path.join(out, "beu_files_%s.f" % cfg), tile, {"XSCore", l2mod}, override)
    print("make_stubs %s (BEU): %d modules, L2 stub %s, d_mmio %s*, NMI %s, PLIC %s" % (cfg, nfiles, l2mod, pre, nmi, plic))


def l2_module(rtl):
    mods = module_files(rtl)
    if "L2Top" not in mods:
        die("module L2Top not found under %s" % rtl)
    r = [i[0] for i in instances(module_text(mods["L2Top"], "L2Top"), mods) if re.search(r"l2cache$", i[1])]
    if len(r) != 1:
        die("L2Top: %d instances *l2cache (1 expected): %s" % (len(r), r))
    return r[0]


def main():
    a = sys.argv[1:]
    if len(a) == 2 and a[0] == "--l2-module":
        print(l2_module(a[1]))
        return
    opts = {"--allow": None, "--xstile": None, "--cut": None}
    for o in opts:
        if o in a:
            i = a.index(o)
            opts[o] = a[i + 1]
            del a[i:i + 2]
    if len(a) != 3:
        die(__doc__)
    rtl, cfg, out = a
    os.makedirs(out, exist_ok=True)
    tile = Tile(rtl, opts["--xstile"])
    cut = (opts["--cut"] or "XSCore,L2Top").split(",")
    if len(cut) != 2 or cut[0] != "XSCore":
        die("--cut must be XSCore,<L2Top | module of the L2>")
    if cut[1] == "L2Top":
        tile_iso(rtl, cfg, out, tile, load_allow(opts["--allow"]), opts["--xstile"])
    else:
        beu(rtl, cfg, out, tile, cut[1], opts["--xstile"])


if __name__ == "__main__":
    main()

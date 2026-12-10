"""Build, simulate, synthesize and measure each HDL implementation of a design. See README.md ("Running comparisons")."""
import argparse
import contextlib
import fcntl
import gzip
import json
import os
import re
import subprocess
import sys
import time
import tomllib
from pathlib import Path

from fanout import buffer_fanout
from metrics import LANGS, SETTINGS, generated_metrics, identifiers, source_mapping, source_metrics

ROOT = Path(__file__).resolve().parent.parent
TOOLS = ROOT / "tools"
LIB = TOOLS / "sky130" / "sky130_fd_sc_hd__tt_025C_1v80.lib"
CLOCK_NS = 10  # Matches the testbenches' clock (`timescale 1ns, #5 half-period).
# yosys-slang's treatment of unpacked arrays: as flip-flops by default; as memories (still mapped to flip-flops) for
# designs whose RAMs need it (design.toml memories = true: e.g. dual-port arrays written from two processes).
SLANG_MEM = "--no-implicit-memories"


def run(cmd, log, cwd=None, timeout=1800):
    """Run cmd (list) with the repo env, logging to log. Return (ok, wall seconds, output)."""
    start = time.monotonic()
    p = subprocess.run(["bash", "-c", 'source "$0/bin/env" && exec "$@"', str(ROOT), *map(str, cmd)], cwd=cwd,
                       stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                       timeout=timeout)
    secs = time.monotonic() - start
    log.write_text(p.stdout)
    return p.returncode == 0, secs, p.stdout


def first(pattern, text, cast=float):
    m = re.search(pattern, text, re.M)
    return cast(m.group(1)) if m else None


def toolchain(impl):
    """An implementation directory's toolchain: its name, minus any "@<variant>" suffix."""
    return impl.split("@")[0]


HEAVY_SLOTS = 2  # Full runs (synthesis, gate-level simulation) at once, across all bin/compare processes.


@contextlib.contextmanager
def heavy_slot(light):
    """Hold one of HEAVY_SLOTS machine-wide slots for a full run (a large design's synthesis and gate-level builds
    take tens of gigabytes; more at once can exhaust memory). A light run (--sim-only) needs none."""
    if light:
        yield
        return
    (ROOT / "build").mkdir(exist_ok=True)
    while True:
        for i in range(HEAVY_SLOTS):
            f = open(ROOT / "build" / f"heavy{i}.lock", "w")
            try:
                fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                f.close()
                continue
            try:
                yield
            finally:
                f.close()
            return
        time.sleep(10)


def config(design):
    """The design's flow settings (designs/<design>/design.toml, optional). By default an implementation's module is
    <design>_dut (top: another name) with clock "clk". A drop-in design instead replaces modules of existing Verilog (dropin: their
    files, in the host's source directory): the implementation's modules take their names and must match their
    ports exactly, and the testbench also compiles the rest of the host. With several, a module in the design's
    directory (top: its name, in <top>.sv) instantiates them all, to be measured as one; synthesis keeps the
    modules' hierarchy, so its netlist still provides the modules the host instantiates. replaces: further host
    files (e.g. the drop-in's submodules) left out of the host, which the implementation needn't provide; with
    whole = true, the drop-in replaces the whole host: none of the host's files are compiled. (Either way, the
    implementation provides every module it uses.)"""
    d = ROOT / "designs" / design
    cfg = {"clock": "clk", "extra": [], **(tomllib.loads((d / "design.toml").read_text()) if (d / "design.toml").exists() else {})}
    if "dropin" in cfg:
        originals = [ROOT / f for f in ([cfg["dropin"]] if isinstance(cfg["dropin"], str) else cfg["dropin"])]
        cfg.update(originals=originals, roots=[o.stem for o in originals],
                   host=[] if cfg.get("whole") else
                   sorted(f for f in originals[0].parent.iterdir() if f.suffix in (".v", ".sv") and f not in originals
                          and f not in [ROOT / r for r in cfg.get("replaces", [])]))
        if len(originals) == 1:
            cfg["top"] = originals[0].stem
        else:
            cfg["extra"] = [d / f"{cfg['top']}.sv"]
    cfg = {"top": f"{design}_dut", "host": [], **cfg}
    return {"roots": [cfg["top"]], **cfg}


def ports(files, top, inc, log):
    """A module's ports, {name: (direction, width)}, as Yosys reads them."""
    ok, _, _ = run(["yosys", "-m", "slang", "-p", f"read_slang -I {inc} {' '.join(map(str, files))} --top {top}; "
                    f"hierarchy -top {top}; write_json {log.with_suffix('.json')}"], log)
    if not ok:
        return None
    mods = json.loads(log.with_suffix(".json").read_text())["modules"]
    log.with_suffix(".json").unlink()  # (Hundreds of megabytes for a large design.)
    return {n: (p["direction"], len(p["bits"])) for n, p in mods[top]["ports"].items()}


def code_metrics(src, res):
    """Set res's source metrics (every file in a known language, adapters included, and build settings files but a
    formatter's; METRICS.md "Code"); return the source files."""
    counted = lambda f: f.suffix in LANGS or (
        (f.name in SETTINGS or f.suffix in SETTINGS) and f.name != "analysis_options.yaml")
    sources = sorted(f for f in src.rglob("*") if counted(f) and
                     not any(part.startswith(("build", ".")) or part == "dev" for part in f.relative_to(src).parts[:-1]))
    res["sources"] = [str(f.relative_to(src)) for f in sources]
    res["code"] = source_metrics(sources)
    if res["code"].pop("stray", 0):
        res["error"] = "core lines outside component regions (METRICS.md \"Code tiers\")"
    return sources


def compare(design, hdl, out, sim_only=False, tb_name=None):
    """Measure implementation designs/<design>/<hdl> (a toolchain name, optionally with "@<variant>")."""
    src = ROOT / "designs" / design / hdl
    cfg = config(design)
    global SLANG_MEM
    SLANG_MEM = "" if cfg.get("memories") else "--no-implicit-memories"
    top = cfg["top"]  # The adapter's (or generated) module, instantiated as "dut" by the testbench.
    res = {"hdl": hdl}
    out.mkdir(parents=True, exist_ok=True)

    sources = code_metrics(src, res)
    if "error" in res:
        return res

    # Build (see build_time()).
    if (secs := build_time(src, out)) is None:
        res["error"] = "build failed (see build.log)"
        return res
    res["build_s"] = secs
    res["version"] = (out / "version.txt").read_text().strip() if (out / "version.txt").exists() else None
    gen = sorted(f for f in (out / "gen").rglob("*") if f.suffix in (".v", ".sv"))
    res["generated"] = generated_metrics(gen, gen_roots(src, cfg["roots"]))
    # Generated files to compile, and an include directory for those they `include.
    inc = out / "gen" / "include"
    rtl = rtl_files(gen, inc, src, cfg)
    for orig in cfg.get("originals", []):  # A drop-in's ports must be the original's: names, directions and widths.
        m = orig.stem
        lib = [f for f in orig.parent.iterdir() if f.suffix in (".v", ".sv") and f != orig]  # (Its submodules.)
        want, got = ports([orig, *lib], m, inc, out / f"ports_original_{m}.log"), ports(rtl, m, inc, out / f"ports_{m}.log")
        if got is None:
            res["error"] = f"{m}: ports unreadable (see ports_{m}.log)"
            return res
        if diff := sorted(f"{n}: {got.get(n, 'missing')} (original: {want.get(n, 'none')})"
                          for n in set(want) | set(got) if got.get(n) != want.get(n)):
            res["error"] = f"{m}: ports differ from the original's: " + "; ".join(diff)
            return res

    # Simulate with the design's shared testbench (its top: the file named *_tb, or else the first), plus any host; a
    # variant with its own testbench (tb@<variant>/, e.g. one checking timing more loosely) uses that.
    tbdir = ROOT / "designs" / design / "tb"
    if tb_name:  # (A testbench chosen on the command line, e.g. a change study's step: --tb.)
        tbdir = tbdir.with_name("tb@" + tb_name)
    elif "@" in hdl and (vtb := tbdir.with_name("tb@" + hdl.split("@")[1])).is_dir():
        tbdir = vtb
    tb = sorted(f for f in tbdir.iterdir() if f.suffix in (".sv", ".v"))
    tb.sort(key=lambda f: not f.stem.endswith("_tb"))
    tb += cfg["host"]
    subprocess.run(["rm", "-rf", out / "obj"])  # (So verilate_s times a full Verilator build.)
    ok, secs, txt = run(["verilator", "--binary", "--timing", "--trace-vcd", "-Wno-fatal", "-Wno-lint", "-Wno-style",
                         "-Wno-MULTITOP", "-Wno-USEBEFOREDECL", "--top-module", tb[0].stem, f"-I{inc}", "-Mdir", out / "obj", "-o", "sim", *tb,
                         *rtl], out / "verilate.log")
    res["verilate_s"] = round(secs, 2)
    if ok:
        ok, _, txt = run([out / "obj" / "sim", f"+vcd={out / 'sim.vcd'}", f"+tbdir={tbdir}"], out / "sim.log")
    passed = re.search(r"^PASS(.*)", txt, re.M) if ok else None
    res["sim"] = "PASS" if passed else "FAIL"
    if passed and (tb_metrics := {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", passed.group(1))}):
        res["tb_metrics"] = tb_metrics  # The testbench's own measurements (e.g. cycle counts), as key=value on PASS.
    if sim_only:
        return res
    # (Power comes from the gate-level simulations' activity, so the RTL waveform, up to tens of gigabytes, goes now
    # rather than through synthesis.)
    (out / "sim.vcd").unlink(missing_ok=True)
    res["verilog"] = verilog_metrics(gen, rtl, inc, top, sources, out)

    # Synthesize: sky130 standard cells (as written, and with clock gates inserted by synthesis), and iCE40 LUTs.
    # sky130 synthesis skips FSM extraction (-nofsm): its one-hot recoding of whichever state registers it happens to
    # recognize drops their enables, so clock gating can't use them (ANALYSIS.md "Aligning designer choices").
    # For sky130, generated code may instantiate sky130 cells (e.g. a clock gate) under `ifdef SYNTHESIS.
    read = f"read_slang {SLANG_MEM} -I {inc} {' '.join(map(str, rtl))} --top {top}; hierarchy -top {top}"
    # (With several drop-in modules, each is also elaborated as a top, so the netlist has them under the names the
    # host instantiates; statistics are of the measurement top alone. yosys-slang inlines each top's hierarchy, and
    # synth's hierarchy and flatten steps would delete the extra tops, so those are skipped.)
    tops = " ".join(f"--top {t}" for t in [top] + (cfg["roots"] if cfg["extra"] else []))
    read_sky = (f"read_liberty -lib {LIB}; read_slang {SLANG_MEM} -D SYNTHESIS -I {inc} {' '.join(map(str, rtl))} "
                f"{tops}" + ("" if cfg["extra"] else f"; hierarchy -top {top}"))
    for tag, gate in (("", ""), ("_cg", f"clockgate -liberty {LIB}; ")):
        # (Synthesis writes the netlist as JSON, buffered for fanout, flow/fanout.py, before the Verilog netlist and its
        # statistics; logic depth is of the unbuffered netlist.)
        unbuffered = out / f"netlist{tag}_unbuffered.json"
        ok, _, _ = run(["yosys", "-m", "slang", "-p", f"{read_sky}; synth -nofsm {'-run coarse:check' if cfg['extra'] else f'-flatten -top {top}'}; {gate}"
                        f"dfflibmap -liberty {LIB}; abc -liberty {LIB}; opt_clean; write_json {unbuffered}"],
                       out / f"synth_sky130{tag}.log")
        if not ok:
            continue
        res[f"fanout_buffers{tag}"] = buffer_fanout(unbuffered, out / f"netlist{tag}.json")
        # (opt_clean -purge drops the JSON's alias net names, which write_verilog would otherwise emit, one assign
        # each: millions, for a generator that names every expression, e.g. Spade's jpeg-decoder.)
        ok, _, txt = run(["yosys", "-p", f"read_liberty -lib {LIB}; read_json {out / f'netlist{tag}.json'}; "
                          f"opt_clean -purge; write_verilog -noattr {out / f'netlist{tag}.v'}; hierarchy -top {top}; "
                          f"stat -liberty {LIB}"], out / f"stat_sky130{tag}.log")
        (out / f"netlist{tag}.json").unlink()
        if tag:
            unbuffered.unlink()
        else:
            subprocess.run(["gzip", "-f", unbuffered])  # (For logic depth; Yosys reads it gzipped.)
        if not ok:
            continue
        cells = lambda pattern: sum(int(n) for n in re.findall(rf"^\s+(\d+)\s+\S+\s+sky130_fd_sc_hd__{pattern}$", txt, re.M))
        res[f"sky130{tag}_cells"] = first(r"^\s+(\d+)\s+\S+\s+cells$", txt, int)
        res[f"sky130{tag}_area_um2"] = first(rf"Chip area for (?:top )?module '\\{top}':\s+([\d.]+)", txt)
        res[f"flops{tag}"] = cells(r"\w*df\w+")
        res[f"clock_gates{tag}"] = cells(r"dlclkp\w*")
        # (Yosys writes a wide assignment on one line, which can exceed Verilator's 40,000 tokens a line: break it
        # after its commas, where only whitespace changes.)
        netlist = out / f"netlist{tag}.v"
        netlist.write_text(re.sub(r"^  assign .{10000,}$", lambda m: m[0].replace(", ", ",\n    "), netlist.read_text(),
                                  flags=re.M))
        # Gate-level simulation of the netlist: verifies it, and records every net's activity for power analysis.
        (out / f"gls{tag}.vcd").unlink(missing_ok=True)
        # (A large netlist is hundreds of megabytes of C++: build it in parallel, and give it and its simulation two
        # hours.)
        ok, _, _ = run(["verilator", "--binary", "--timing", "--trace-vcd", "--trace-underscore", "-Wno-fatal",
                        "-Wno-lint", "-Wno-style", "-Wno-MULTITOP", "-Wno-USEBEFOREDECL", "--build-jobs", "3",
                        "--top-module", tb[0].stem, "-Mdir",
                        out / f"obj_gls{tag}", "-o", "sim", *tb, out / f"netlist{tag}.v", TOOLS / "sky130" / "cells_sim.v"],
                       out / f"verilate_gls{tag}.log", timeout=7200)
        txt = ""
        if ok:
            ok, _, txt = run([out / f"obj_gls{tag}" / "sim", f"+vcd={out / f'gls{tag}.vcd'}", "+vcdall",
                              f"+tbdir={tbdir}"],
                             out / f"sim_gls{tag}.log", timeout=7200)
        res[f"gate_sim{tag}"] = "PASS" if ok and re.search(r"^PASS", txt, re.M) else "FAIL"
        subprocess.run(["rm", "-rf", out / f"obj_gls{tag}"])
        crit, power = sta(out, top, tb, tag, cfg["clock"])
        (out / f"gls{tag}.vcd").unlink(missing_ok=True)  # (Gigabytes, for the larger designs.)
        res[f"critical_path{tag}_ns"] = crit
        res[f"power{tag}_mw"] = power if res[f"gate_sim{tag}"] == "PASS" else None  # (Activity of a failing netlist.)
    res["logic_depth"] = logic_depth(out, top)
    # (Waveforms, gigabytes for the larger designs, and the simulator build are only needed until power is known.)
    for f in out.glob("*.vcd"):
        f.unlink()
    subprocess.run(["rm", "-rf", out / "obj"])
    for f in out.glob("*.log"):  # (Synthesis logs of a large design run to tens of megabytes.)
        if f.stat().st_size > 4_000_000:
            subprocess.run(["gzip", "-f", f])
    # (Without SYNTHESIS, which yosys-slang predefines, so code uses behavioral models, not sky130 cells.)
    ok, _, txt = run(["yosys", "-m", "slang", "-p", f"{read.replace('read_slang', 'read_slang -U SYNTHESIS', 1)}; "
                      f"synth_ice40 -top {top}; stat"], out / "synth_ice40.log")
    if ok:
        res["ice40_luts"] = first(r"^\s+(\d+)\s+SB_LUT4$", txt, int)
    return res


SNAPSHOT_LINES = 1500


def snapshot(design, hdl):
    """Record the generated Verilog of build/<design>/<hdl>/gen (all files, each headed by its name; its first
    SNAPSHOT_LINES lines) as designs/<design>/generated/<hdl>.v.gz, for the report's code cards (deterministic, so
    unchanged code doesn't churn)."""
    gen = sorted(f for f in (ROOT / "build" / design / hdl / "gen").rglob("*") if f.suffix in (".v", ".sv", ".svh"))
    if gen:
        text = "".join(f"// ---- {f.relative_to(ROOT / 'build' / design / hdl / 'gen')}\n" + f.read_text(errors="replace")
                       for f in gen)
        lines = text.splitlines(keepends=True)
        if len(lines) > SNAPSHOT_LINES:  # (The largest outputs are the least readable: keep their beginning.)
            text = "".join(lines[:SNAPSHOT_LINES]) + f"// ... {len(lines) - SNAPSHOT_LINES:,} more lines not recorded\n"
        out = ROOT / "designs" / design / "generated" / f"{hdl}.v.gz"
        out.parent.mkdir(exist_ok=True)
        out.write_bytes(gzip.compress(text.encode(), 9, mtime=0))


def build_time(src, out):
    """Build src with its toolchain's build.sh twice, timing the second (so first-use downloads don't count); return
    its seconds, or None if it failed. build.sh writes generated Verilog to out/gen and keeps intermediates in
    out/work, both cleared for each build, so neither build reuses the other."""
    build = ROOT / "toolchains" / toolchain(src.name) / "build.sh"
    for attempt in range(2):
        subprocess.run(["rm", "-rf", out / "gen", out / "work"])
        (out / "gen").mkdir(parents=True)
        (out / "work").mkdir()
        ok, secs, _ = run(["bash", build, src, out], out / "build.log")
        if not ok:
            return None
    return round(secs, 2)


def logic_depth(out, top):
    """Logic levels: the most sky130 cells on any path between flip-flops, latches and ports in the netlist before
    fanout buffering (out/netlist_unbuffered.json.gz)."""
    netlist = out / "netlist_unbuffered.json.gz"
    if not netlist.exists():
        return None
    ok, _, txt = run(["yosys", "-p", f"read_json {netlist}; hierarchy -top {top}; "  # (With the cells' blackboxes.)
                      "flatten; ltp -noff * t:*df* %d t:*dl* %d"], out / "logic_depth.log")
    return first(r"Longest topological path .*\(length=(\d+)\)", txt, int) if ok else None


def flop_bits(rtl, inc, top, out):
    """Flip-flop bits in the generated RTL as Yosys infers them: all, those with a reset, and those with an enable."""
    ok, _, _ = run(["yosys", "-m", "slang", "-p", f"read_slang {SLANG_MEM} -U SYNTHESIS -I {inc} {' '.join(map(str, rtl))} "
                    f"--top {top}; hierarchy -top {top}; proc; flatten; opt; write_json {out / 'rtl_flops.json'}"],
                   out / "rtl_flops.log")
    if not ok:
        return {}
    bits = {"flop_bits": 0, "reset_bits": 0, "enable_bits": 0}
    for cell in json.loads((out / "rtl_flops.json").read_text())["modules"][top]["cells"].values():
        t = cell["type"]
        if t.startswith(("$dff", "$sdff", "$adff", "$aldff", "$dffsr")):
            w = int(cell["parameters"].get("WIDTH", "1"), 2)
            bits["flop_bits"] += w
            bits["reset_bits"] += w * t.startswith(("$sdff", "$adff", "$aldff", "$dffsr"))
            bits["enable_bits"] += w * (t.endswith("e") or t == "$sdffce")
    return bits


def sta(out, top, tb, tag, clock):
    """Critical path (ns) and power (mW) of out/netlist<tag>.v, with switching activity from its gate-level
    simulation."""
    if not (TOOLS / "bin" / "sta").exists():
        return None, None
    sdc = (f"create_clock -name clk -period {CLOCK_NS} [get_ports {clock}]\n"
           f"set_input_delay 0 -clock clk [delete_from_list [all_inputs] [get_ports {clock}]]\n"
           "set_output_delay 0 -clock clk [all_outputs]\n")
    tcl = (f"read_liberty {LIB}\nread_verilog {out / f'netlist{tag}.v'}\nlink_design {top}\n{sdc}"
           + (f"read_vcd -scope {tb[0].stem}/dut {out / f'gls{tag}.vcd'}\n" if (out / f"gls{tag}.vcd").exists() else "")
           + "report_activity_annotation\n"
           + "report_checks -path_delay max -fields {fanout cap slew} -digits 3\n"
             "report_worst_slack -max -digits 3\nreport_power -digits 6\nexit\n")
    (out / f"sta{tag}.tcl").write_text(tcl)
    ok, _, txt = run(["sta", "-no_init", "-no_splash", "-exit", out / f"sta{tag}.tcl"], out / f"sta{tag}.log")
    slack = first(r"^worst slack max\s+(-?[\d.]+)", txt)
    total = re.search(r"^Total\s+([-\d.e+]+)\s+([-\d.e+]+)\s+([-\d.e+]+)\s+([-\d.e+]+)", txt, re.M)
    return (round(CLOCK_NS - slack, 3) if slack is not None else None,
            round(float(total.group(4)) * 1000, 4) if total else None)


def gen_roots(src, roots):
    """The generated modules the testbench uses: the roots, or those the adapter names."""
    adapter = src / "adapter.sv"
    return roots + (re.findall(r"\\\S+|\w+", re.sub(r"//.*", "", adapter.read_text())) if adapter.exists() else [])


def rtl_files(gen, inc, src, cfg):
    """The Verilog to compile and synthesize: the generated files (but those for `include), any adapter, and the
    design's own measurement top (a drop-in design of several modules)."""
    return ([f for f in gen if inc not in f.parents] + ([src / "adapter.sv"] if (src / "adapter.sv").exists() else [])
            + cfg["extra"])


def names_preserved(text, sources):
    """Name preservation (heuristic): the share (%) of the core's signal-like identifiers (lowercase-initial, not
    keywords/library names, not M4/M5 macro variables) that appear within identifiers of the generated text."""
    src_ids = {i for f in sources if f.suffix in LANGS for i in identifiers(f, core=True)
               if i[0].islower() and not re.match(r"m[45]_", i)} - STOP_WORDS
    gen_ids = set(re.findall(r"[A-Za-z_][A-Za-z0-9_$]*", text))
    return round(100 * sum(any(s in g for g in gen_ids) for s in src_ids) / len(src_ids)) if src_ids else None


def verilog_metrics(gen, rtl, inc, top, sources, out):
    """Characteristics of the generated (intermediate) Verilog. See METRICS.md."""
    text = "\n".join(f.read_text(errors="replace") for f in gen)
    m = {"modules": len(re.findall(r"^\s*module\s", text, re.M)),
         "dialect": "SystemVerilog" if re.search(r"\b(logic|always_ff|always_comb|typedef|struct|interface|unique|"
                                                 r"priority)\b", text) else "Verilog",
         "source_mapping": source_mapping(gen, sources)}
    # Lint: Verilator -Wall warnings located in generated files.
    ok, _, txt = run(["verilator", "--lint-only", "-Wall", "-Wno-fatal", "--top-module", top, f"-I{inc}", *rtl],
                     out / "lint.log")
    gen_dir = str(out / "gen")
    warnings = re.findall(r"^%Warning-(\w+): (\S+?):\d+", txt, re.M)
    m["lint_warnings"] = sum(1 for _, f in warnings if f.startswith(gen_dir) or not f.startswith("/"))
    # Structure as Yosys sees it, before and after generic optimization (how much cleanup the code relies on).
    read = f"read_liberty -lib {LIB}; read_slang {SLANG_MEM} -I {inc} {' '.join(map(str, rtl))} --top {top}; hierarchy -top {top}"
    ok, _, _ = run(["yosys", "-m", "slang", "-p", f"{read}; proc; flatten; opt_clean; tee -q -o {out / 'rtl_raw.json'} "
                    f"stat -json; opt -full; opt_clean; tee -q -o {out / 'rtl_opt.json'} stat -json"], out / "rtl_stat.log")
    if ok:
        for key in ("raw", "opt"):
            design = json.loads((out / f"rtl_{key}.json").read_text())["design"]
            m[f"rtl_cells_{key}"] = design["num_cells"]
            m[f"rtl_named_wires_{key}"] = design["num_pub_wires"]
    if (pct := names_preserved(text, sources)) is not None:
        m["names_preserved_pct"] = pct
    m.update(flop_bits(rtl, inc, top, out))
    return m


# Keywords and library names of the HDLs here (and Verilog's), excluded from name preservation: they aren't the
# designer's names, and Verilog keywords would match trivially.
STOP_WORDS = set("""
    always always_comb always_ff and assign begin bit bits bool case else end endcase endgenerate endmodule for
    function generate genvar if input int integer localparam logic module negedge not or output parameter posedge reg
    signed typedef struct unsigned wire packed type var let const mut fn entity pub mod use import from return match
    true false none some nothing just maybe option self this val def class extends new object until while then where
    data deriving init in out true false True False None Some Nothing Just Maybe Option Bool UInt SInt Vec VecInit Reg
    RegInit RegNext Mux Wire Signal Seq fill map zip unzip unzip3 zipWith zipWith3 repeat register signal process
    downto others std_logic std_logic_vector unsigned rising_edge architecture rtl is of array record range generic
    port component library ieee numeric_std all comb sync eq Module Const Cat Array range len enumerate rule
    log2Ceil log2Up log2Floor clog2
    endrule method endmethod interface endinterface action endaction Action Integer Bit valueOf fromInteger isValid
    validValue tagged Valid Invalid mkReg mkRegU mkRWire RWire wset wget replicateM Put ReadOnly genWith reg_spec
    Reg_spec Signal create clock clear spec wires assign mux2 Of_signal Array module_ always_ready constant natural
    when bundle unbundle indicesI rotateRight isNothing dom shift_front last unwrap is_some is_none
    """.split())


TABLE = [  # (heading, function of result)
    ("HDL", lambda r: r["hdl"]),
    ("Core lines", lambda r: (r["code"]["core"] or {}).get("lines")),
    ("Core tokens", lambda r: (r["code"]["core"] or {}).get("tokens")),
    ("Component tokens", lambda r: (r["code"].get("component") or {}).get("tokens")),
    ("Stitch tokens", lambda r: (r["code"].get("stitch") or {}).get("tokens")),
    ("Total lines", lambda r: r["code"]["total"].get("lines")),
    ("Total tokens", lambda r: r["code"]["total"].get("tokens")),
    ("Total chars", lambda r: r["code"]["total"].get("chars")),
    ("Build (s)", lambda r: r.get("build_s")),
    ("Sim", lambda r: r.get("sim") or r.get("error")),
    ("Gate sim", lambda r: r.get("gate_sim")),
    ("Generated lines", lambda r: (r.get("generated") or {}).get("lines")),
    ("sky130 cells", lambda r: r.get("sky130_cells")),
    ("sky130 area (µm²)", lambda r: r.get("sky130_area_um2")),
    ("Flops", lambda r: r.get("flops")),
    ("iCE40 LUTs", lambda r: r.get("ice40_luts")),
    ("Crit. path (ns)", lambda r: r.get("critical_path_ns")),
    ("Logic depth", lambda r: r.get("logic_depth")),
    ("Bench cycles", lambda r: (r.get("tb_metrics") or {}).get("bench_cycles")),
    ("Power (mW)", lambda r: r.get("power_mw")),
    ("Clock gates", lambda r: r.get("clock_gates")),
    ("Area, tool-gated (µm²)", lambda r: r.get("sky130_cg_area_um2")),
    ("Power, tool-gated (mW)", lambda r: r.get("power_cg_mw")),
]


VERILOG_TABLE = [  # The generated (intermediate) Verilog.
    ("HDL", lambda r: r["hdl"]),
    ("Dialect", lambda r: (r.get("verilog") or {}).get("dialect")),
    ("Modules", lambda r: (r.get("verilog") or {}).get("modules")),
    ("Source mapping", lambda r: ", ".join((r.get("verilog") or {}).get("source_mapping") or []) or None),
    ("Lint warnings", lambda r: (r.get("verilog") or {}).get("lint_warnings")),
    ("Gen. cells", lambda r: (r.get("verilog") or {}).get("rtl_cells_raw")),
    ("Gen. cells (opt.)", lambda r: (r.get("verilog") or {}).get("rtl_cells_opt")),
    ("Named wires", lambda r: (r.get("verilog") or {}).get("rtl_named_wires_raw")),
    ("Names preserved (%)", lambda r: (r.get("verilog") or {}).get("names_preserved_pct")),
    ("Flop bits: reset / enable", lambda r: (lambda v: f"{v['reset_bits']} / {v['enable_bits']}" if "reset_bits" in v
                                              else None)(r.get("verilog") or {})),
    ("Verilate (s)", lambda r: r.get("verilate_s")),
]


def md_table(columns, results):
    fmt = lambda v: "–" if v is None else (f"{v:g}" if isinstance(v, float) else str(v))
    columns = [(h, f) for h, f in columns if any(f(r) is not None for r in results)]  # (E.g. testbench metrics.)
    rows = ["| " + " | ".join(h for h, _ in columns) + " |", "|" + "---|" * len(columns)]
    return "\n".join(rows + ["| " + " | ".join(fmt(f(r)) for _, f in columns) + " |" for r in results])


def markdown(design, results):
    versions = "\n".join(f"- {r['hdl']}: {r.get('version') or '?'}" for r in results)
    return (f"# {design}: measured results\n\nGenerated by `bin/compare {design}`; don't edit. Metric definitions: "
            f"[METRICS.md](../../METRICS.md). Analysis: [ANALYSIS.md](../../ANALYSIS.md). Charts and "
            f"the feature matrix: `bin/report`.\n\n{md_table(TABLE, results)}\n\n## Generated Verilog\n\n"
            f"{md_table(VERILOG_TABLE, results)}\n\nTool versions:\n\n{versions}\n")


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("design")
    ap.add_argument("hdls", nargs="*", help="Default: all implementations of the design.")
    ap.add_argument("--no-record", action="store_true",
                    help="Don't update the design's results.json/RESULTS.md (e.g. while developing an implementation).")
    ap.add_argument("--code-only", action="store_true",
                    help="Just recompute the recorded results' code metrics from the sources (e.g. after moving core "
                         "markers), and the generated code's and netlist's metrics from the last build, without "
                         "building, simulating or synthesizing.")
    ap.add_argument("--from-build", action="store_true",
                    help="Record the results of earlier --no-record runs (build/<design>/<hdl>/result.json) instead of "
                         "running the flow again.")
    ap.add_argument("--build-times", action="store_true",
                    help="Just rebuild each HDL's implementation (twice, timing the second) and update the recorded build "
                         "time, e.g. after recording --no-record runs made under load with --from-build.")
    ap.add_argument("--sim-only", action="store_true",
                    help="Just build and simulate (for quick iteration while developing; implies --no-record).")
    ap.add_argument("--tb", metavar="NAME",
                    help="Simulate with the design's tb@NAME testbench (e.g. a change study's step; implies "
                         "--sim-only).")
    ap.add_argument("-j", "--jobs", type=int, default=1,
                    help="HDLs to process in parallel (skews build times; use 1 for recorded results).")
    args = ap.parse_args()
    args.sim_only |= bool(args.tb)
    ddir = ROOT / "designs" / args.design
    hdls = args.hdls or sorted(d.name for d in ddir.iterdir()
                               if (ROOT / "toolchains" / toolchain(d.name) / "build.sh").exists())
    rjson = ddir / "results.json"
    if args.code_only:
        results = json.loads(rjson.read_text())
        cfg = config(args.design)
        for r in results:
            if r["hdl"] in hdls:
                code_metrics(ddir / r["hdl"], r)
                gen = sorted(f for f in (ROOT / "build" / args.design / r["hdl"] / "gen").rglob("*") if f.suffix in (".v", ".sv"))
                if gen:  # (From the last build, if it's still there.)
                    r["generated"] = generated_metrics(gen, gen_roots(ddir / r["hdl"], cfg["roots"]))
                    r.setdefault("verilog", {})["source_mapping"] = source_mapping(gen, r["sources"])
                    r["verilog"]["names_preserved_pct"] = names_preserved(
                        "\n".join(f.read_text(errors="replace") for f in gen), [ddir / r["hdl"] / f for f in r["sources"]])
                    out = ROOT / "build" / args.design / r["hdl"]
                    inc = out / "gen" / "include"
                    rtl = rtl_files(gen, inc, ddir / r["hdl"], cfg)
                    r["verilog"].update(flop_bits(rtl, inc, cfg["top"], out))
                    r["logic_depth"] = logic_depth(out, cfg["top"])
        for r in results:
            if r["hdl"] in hdls:
                snapshot(args.design, r["hdl"])
        # (Merged into the file as it is now, under the lock, as concurrent runs may have recorded meanwhile.)
        (ROOT / "build" / args.design).mkdir(parents=True, exist_ok=True)
        lock = open(ROOT / "build" / args.design / "results.lock", "w")
        fcntl.flock(lock, fcntl.LOCK_EX)
        new = {r["hdl"]: r for r in results if r["hdl"] in hdls}
        results = [new.get(r["hdl"], r) for r in json.loads(rjson.read_text())]
        rjson.write_text(json.dumps(results, indent=1) + "\n")
        (ddir / "RESULTS.md").write_text(markdown(args.design, results))
        return
    from concurrent.futures import ThreadPoolExecutor
    def one(hdl):
        try:
            with heavy_slot(args.sim_only):
                r = compare(args.design, hdl, ROOT / "build" / args.design / hdl, args.sim_only, args.tb)
            (ROOT / "build" / args.design / hdl / "result.json").write_text(json.dumps(r, indent=1) + "\n")
        except Exception as e:  # Report, and carry on with other HDLs.
            r = {"hdl": hdl, "code": {"total": {}, "core": None}, "error": repr(e)}
        print(f"{hdl}: " + ", ".join(f"{h}={f(r)}" for h, f in TABLE[1:] if f(r) is not None), flush=True)
        return r
    if args.build_times:
        results = json.loads(rjson.read_text())
        for r in results:
            if r["hdl"] in hdls:
                out = ROOT / "build" / args.design / r["hdl"]
                r["build_s"] = build_time(ddir / r["hdl"], out)
                print(f"{r['hdl']}: build {r['build_s']} s", flush=True)
        rjson.write_text(json.dumps(results, indent=1) + "\n")
        (ddir / "RESULTS.md").write_text(markdown(args.design, results))
        return
    if args.from_build:  # (With code metrics recomputed from the current sources.)
        new = {h: json.loads(f.read_text()) for h in hdls if (f := ROOT / "build" / args.design / h / "result.json").exists()}
        for h, r in new.items():
            code_metrics(ddir / h, r)
    else:
        with ThreadPoolExecutor(args.jobs) as ex:
            new = {r["hdl"]: r for r in ex.map(one, hdls)}
    if args.no_record or args.sim_only:
        sys.exit(0 if all(r.get("sim") == "PASS" for r in new.values()) else 1)
    # Merge with prior results, so comparing a subset of HDLs updates just those (dropping removed implementations),
    # locked against concurrent runs on the design.
    (ROOT / "build" / args.design).mkdir(parents=True, exist_ok=True)
    lock = open(ROOT / "build" / args.design / "results.lock", "w")
    fcntl.flock(lock, fcntl.LOCK_EX)
    results = {r["hdl"]: r for r in json.loads(rjson.read_text())} if rjson.exists() else {}
    results.update(new)
    results = {k: v for k, v in results.items() if (ddir / k).is_dir()}
    results = [results[k] for k in sorted(results)]
    for h in new:
        snapshot(args.design, h)
    for f in (ddir / "generated").glob("*.v.gz"):  # (Removed implementations.)
        if f.name[:-5] not in {r["hdl"] for r in results}:
            f.unlink()
    rjson.write_text(json.dumps(results, indent=1) + "\n")
    (ddir / "RESULTS.md").write_text(markdown(args.design, results))
    sys.exit(0 if all(r.get("sim") == "PASS" for r in new.values()) else 1)


if __name__ == "__main__":
    main()

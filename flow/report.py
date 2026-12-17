"""Generate the report (CSV data, Vega-Lite charts rendered to SVG, and a static web page) in build/report/ from
the designs' recorded results.json and the feature assessments (features.toml, toolchains/*/features.toml).
See README.md ("Report")."""
import base64
import collections
import copy
import csv
import difflib
import functools
import html
import json
import re
import shutil
import subprocess
import sys
import tempfile
import tomllib
from pathlib import Path

import markdown

sys.path.insert(0, str(Path(__file__).parent))
from metrics import core_code  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "build" / "report"
REPO_URL = "https://github.com/stevehoover/hdl-apples-to-apples/blob/main/"
VEGA = {"vega": "6.4.0", "vega-lite": "6.4.0", "vega-embed": "7.4.0"}  # Browser libraries (CDN).
VL_VERSION = "6.4"  # vl-convert's matching Vega-Lite, for the SVGs.

# Palette (the dataviz skill's reference instance), light and dark. Categorical slots 1-2 are "kind"; the ordinal
# ramp shows feature levels (validated with scripts/validate_palette.js --ordinal).
THEMES = {
    "light": {"surface": "#fcfcfb", "page": "#f9f9f7", "primary": "#0b0b0b", "secondary": "#52514e",
              "muted": "#898781", "grid": "#e1e0d9", "baseline": "#c3c2b7", "series1": "#2a78d6",
              "series2": "#eb6834", "series3": "#1baf7a", "light1": "#86b6ef", "deemph": "#c3c2b7",
              "ordinal": ["#86b6ef", "#3987e5", "#256abf", "#104281"], "ordinal_ink": ["#0b0b0b", "#0b0b0b", "#fcfcfb", "#fcfcfb"],
              "tiers": ["#104281", "#3987e5", "#86b6ef"],  # (Code tiers, most to least emphasized.)
              "core_parts": ["#c2410c", "#1baf7a"],  # (Within the core: stitching, library.)
              "categorical": ["#2a78d6", "#eb6834", "#1baf7a", "#eda100", "#e87ba4", "#008300", "#6250d6", "#e34948"],
              "border": "rgba(11,11,11,0.10)"},
    "dark": {"surface": "#1a1a19", "page": "#0d0d0d", "primary": "#f0efec", "secondary": "#c3c2b7",
             "muted": "#898781", "grid": "#2c2c2a", "baseline": "#383835", "series1": "#3987e5",
             "series2": "#d95926", "series3": "#199e70", "light1": "#184f95", "deemph": "#383835",
             "ordinal": ["#184f95", "#256abf", "#3987e5", "#86b6ef"], "ordinal_ink": ["#f0efec", "#f0efec", "#0b0b0b", "#0b0b0b"],
             "tiers": ["#86b6ef", "#3987e5", "#184f95"],
             "core_parts": ["#f08a4b", "#199e70"],
             "categorical": ["#3987e5", "#d95926", "#199e70", "#c98500", "#d55181", "#008300", "#9085e9", "#e66767"],
             "border": "rgba(255,255,255,0.10)"},
}
FONT = 'system-ui, -apple-system, "Segoe UI", sans-serif'


def load():
    taxonomy = tomllib.loads((ROOT / "features.toml").read_text())
    hdls = {p.parent.name: tomllib.loads(p.read_text()) for p in sorted(ROOT.glob("toolchains/*/features.toml"))}
    order = lambda p: (DESIGN_ORDER.index(p.parent.name) if p.parent.name in DESIGN_ORDER else len(DESIGN_ORDER), p)
    designs = {p.parent.name: json.loads(p.read_text()) for p in sorted(ROOT.glob("designs/*/results.json"), key=order)}
    return taxonomy, hdls, designs


DESIGN_ORDER = ["ring", "riscv", "riscv-change", "uart", "jpeg-input", "jpeg-idct", "jpeg-idct2d", "jpeg-output", "jpeg-decoder"]  # (Others follow, alphabetically.)


def display(impl, hdls):
    """Display name of an implementation (toolchain, plus variant)."""
    tc, _, variant = impl.partition("@")
    name = hdls.get(tc, {}).get("name", tc)
    if variant in hdls.get(tc, {}).get("variant_names", {}):  # A variant that's a language in its own right.
        return hdls[tc]["variant_names"][variant]
    if not variant:
        return name
    return f"{name[:-1]}, {variant})" if name.endswith(")") else f"{name} ({variant})"


def rows(design, results, hdls):
    """Flat per-implementation records (the CSV, and the charts' data)."""
    out = []
    for r in results:
        tc, _, variant = r["hdl"].partition("@")
        core = r["code"].get("core") or {}
        comp = r["code"].get("component") or {}
        v = r.get("verilog") or {}
        out.append({
            "design": design, "impl": r["hdl"], "name": display(r["hdl"], hdls), "hdl": tc, "variant": variant,
            "kind": hdls.get(tc, {}).get("kind"), "sim": r.get("sim") or r.get("error"), "version": r.get("version"),
            "gate_sim": r.get("gate_sim"),
            "core_lines": core.get("lines"), "core_tokens": core.get("tokens"), "core_chars": core.get("chars"),
            "component_lines": comp.get("lines"), "component_tokens": comp.get("tokens"),
            "component_chars": comp.get("chars"),
            **{f"{tier}_{u}": (r["code"].get(tier) or {}).get(u) for tier in ("stitch", "library")
               for u in ("lines", "tokens", "chars")},
            "total_lines": r["code"]["total"].get("lines"), "total_tokens": r["code"]["total"].get("tokens"),
            "total_chars": r["code"]["total"].get("chars"), "build_s": r.get("build_s"),
            "verilate_s": r.get("verilate_s"), "gen_lines": (r.get("generated") or {}).get("lines"),
            "gen_tokens": (r.get("generated") or {}).get("tokens"), "gen_chars": (r.get("generated") or {}).get("chars"), "gen_modules": v.get("modules"),
            "gen_dialect": v.get("dialect"), "gen_source_mapping": "; ".join(v.get("source_mapping") or []) or None,
            "gen_lint_warnings": v.get("lint_warnings"), "rtl_cells_raw": v.get("rtl_cells_raw"),
            "rtl_cells_opt": v.get("rtl_cells_opt"), "rtl_named_wires": v.get("rtl_named_wires_raw"),
            "names_preserved_pct": v.get("names_preserved_pct"), "sky130_cells": r.get("sky130_cells"),
            "sky130_area_um2": r.get("sky130_area_um2"), "flops": r.get("flops"), "ice40_luts": r.get("ice40_luts"),
            "critical_path_ns": r.get("critical_path_ns"), "power_mw": r.get("power_mw"),
            "clock_gates": r.get("clock_gates"), "sky130_cg_area_um2": r.get("sky130_cg_area_um2"),
            "power_cg_mw": r.get("power_cg_mw"), "logic_depth": r.get("logic_depth"),
            "reset_bits": v.get("reset_bits"), "enable_bits": v.get("enable_bits"), "bench_cycles": (r.get("tb_metrics") or {}).get("bench_cycles"),
            # (Promptness, from testbenches that report it in tenths of a cycle: uart's @sequential.)
            **{k: (r.get("tb_metrics") or {})[f"{k}_x10"] / 10 for k in ("tx_gap", "rx_latency")
               if f"{k}_x10" in (r.get("tb_metrics") or {})},
            **change_fields(design).get(r["hdl"], {}),
        })
    return out


def change_steps(design):
    """A change study's steps (designs/<design>/change.toml; METRICS.md "Change studies"), else []."""
    f = ROOT / "designs" / design / "change.toml"
    return tomllib.loads(f.read_text())["step"] if f.exists() else []


@functools.cache
def change_fields(design):
    """Per implementation of a change study, per step k: core LLM tokens changed (added + removed), chg<k>_tokens;
    hunks, chg<k>_hunks; and the agent's attempts and failed attempts, chg<k>_attempts and chg<k>_failed; plus totals
    (chg_tokens, chg_hunks) and churn (core tokens changed over the base implementation's core)."""
    if not (steps := change_steps(design)):
        return {}
    base_design = tomllib.loads((ROOT / "designs" / design / "change.toml").read_text())["base"]
    base = {r["hdl"]: (r["code"].get("core") or {}).get("tokens")
            for r in json.loads((ROOT / "designs" / base_design / "results.json").read_text())}
    effort = collections.defaultdict(lambda: collections.Counter())
    for r in ai_rounds({design: None}).get(design, []):
        effort[r["impl"], r.get("step")].update(attempts=r["attempts"], failed=r["failed_attempts"])
    out = {}
    for log in (ROOT / "designs" / design / "changes").glob("*/log.json"):
        hdl, f = log.parent.name, {}
        for e in json.loads(log.read_text()):
            if (k := e["step"]) and (c := e.get("change", {}).get("core")):
                f[f"chg{k}_tokens"] = c["tokens_added"] + c["tokens_removed"]
                f[f"chg{k}_hunks"] = c["hunks"]
                f[f"chg{k}_attempts"] = effort[hdl, k]["attempts"]
                f[f"chg{k}_failed"] = effort[hdl, k]["failed"]
        if len([k for k in f if k.endswith("_tokens")]) == len(steps):
            f["chg_tokens"] = sum(f[f"chg{k}_tokens"] for k in range(1, len(steps) + 1))
            f["chg_hunks"] = sum(f[f"chg{k}_hunks"] for k in range(1, len(steps) + 1))
            f["chg_churn"] = round(f["chg_tokens"] / base[hdl], 2) if base.get(hdl) else None
        out[hdl] = f
    return out


def write_csv(path, records):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(dict.fromkeys(k for r in records for k in r)))
        w.writeheader()
        w.writerows(records)


# ---------------------------------------------------------------------------------------------------------------
# Charts (Vega-Lite). Each function returns a spec without data values or config; chart() adds them.

def vl_config(t):
    return {
        "background": t["surface"], "font": FONT, "padding": 12, "view": {"stroke": None},
        "axis": {"domainColor": t["baseline"], "gridColor": t["grid"], "tickColor": t["baseline"],
                 "labelColor": t["muted"], "titleColor": t["secondary"], "labelFontSize": 11, "titleFontSize": 11,
                 "titleFontWeight": "normal", "labelLimit": 220},
        "axisY": {"grid": False, "labelColor": t["secondary"]},
        "legend": {"labelColor": t["secondary"], "titleColor": t["secondary"], "orient": "top", "titleFontWeight": "normal"},
        "title": {"color": t["primary"], "anchor": "start", "fontSize": 14, "fontWeight": 600,
                  "subtitleColor": t["secondary"], "subtitleFontSize": 12, "offset": 12},
        "bar": {"cornerRadiusEnd": 4, "color": t["series1"]},
        "rule": {"color": t["baseline"]}, "text": {"color": t["secondary"], "fontSize": 11},
        "range": {"category": [t["series1"], t["series2"], t["series3"]]},
    }


def sort_by(field, order="ascending"):
    return {"field": field, "order": order}


UNITS = {"Characters": "chars", "Lines": "lines", "LLM tokens": "tokens"}  # (Size measures; the first is the default.)
UNIT_PARAM = {"name": "unit", "value": next(iter(UNITS)),
              "bind": {"input": "select", "options": list(UNITS), "name": "Measure: "}}


def pick_unit(prefix):
    """Vega expression: the datum's {prefix}_<chars|lines|tokens>, as the shared "unit" selection picks."""
    return " : ".join(f"unit === '{k}' ? datum.{prefix}_{v}" for k, v in UNITS.items()) + " : null"


def chart_code_size(t, core=True, parts=()):
    """Stacked bars of the code tiers (METRICS.md "Code tiers") per HDL: the core, the component beyond it, and the
    module beyond that, in characters, lines or LLM tokens, sorted by a selectable tier (the core by default).
    Without core regions (core false), just the total. parts: the core's marked parts the design's implementations
    use ("Stitching", "Library"), shown as segments of the core (the rest of it labeled "Logic")."""
    tiers = (["Logic", *parts, "Component", "Module"] if parts else ["Core", "Component", "Module"]) if core else ["Module"]
    first = "Logic" if parts else "Core"
    pick = pick_unit
    tooltip = [{"field": "name", "title": "HDL"}] + [
        {"field": f"{kind}_{unit}", "title": f"{kind.capitalize()} {unit}"}
        for unit in ("tokens", "chars", "lines") for kind in ("core", *[p.lower().replace("stitching", "stitch")
                                                                     for p in parts], "component", "total")]
    return {
        "title": {"text": "Code size", "subtitle": ("The core (" + ", ".join(["its logic", *[p.lower() for p in parts]])
                  + "), the component it's part of" if parts else "The core logic, the component it's part of")
                  + ", and the whole module (comments excluded; methodology: Code tiers)" if core else
                  "The whole source (comments excluded)"},
        "height": {"step": 22}, "width": 560,
        "params": [UNIT_PARAM]
                  + ([{"name": "sortby", "value": "Core",
                       "bind": {"input": "select", "options": ["Core", *(["Logic"] if parts else []), "Component", "Module"],
                                "name": "Sort by: "}}] if core else []),
        "transform": [{"calculate": pick("core"), "as": "core"},
                      # (A component with no markers is its core.)
                      {"calculate": f"isValid(datum.component_tokens) ? ({pick('component')}) : datum.core",
                       "as": "component"},
                      {"calculate": pick("total"), "as": "total"},
                      {"calculate": f"({pick('stitch')}) || 0", "as": "Stitching"},
                      {"calculate": f"({pick('library')}) || 0", "as": "Library"},
                      {"calculate": "datum.core" + "".join(f" - datum.{p}" for p in parts), "as": first},
                      {"calculate": "datum.component - datum.core", "as": "Component"},
                      {"calculate": "datum.total - datum.component", "as": "Module"},
                      {"calculate": "sortby === 'Module' ? datum.total : sortby === 'Component' ? datum.component : "
                                    "sortby === 'Logic' ? datum.Logic : datum.core" if core else "datum.total", "as": "key"},
                      {"fold": tiers, "as": ["tier", "size"]},
                      {"calculate": f"indexof({json.dumps(tiers)}, datum.tier)", "as": "tier_order"}],
        "mark": {"type": "bar", "height": 14},
        "encoding": {
            "y": {"field": "name", "type": "nominal", "title": None, "sort": {"field": "key", "op": "min"}},
            "x": {"field": "size", "type": "quantitative", "stack": "zero", "title": "Size (characters, lines or LLM tokens)"},
            "order": {"field": "tier_order", "type": "quantitative"},
            "color": {"field": "tier", "type": "nominal", "title": None,
                      "scale": {"domain": tiers, "range": t["tiers"][-len(tiers):] if not core else
                                [t["tiers"][0], *[t["core_parts"][["Stitching", "Library"].index(p)] for p in parts],
                                 *t["tiers"][1:]]},
                      **({} if core else {"legend": None})},
            "tooltip": tooltip},
    }


# (A layered chart's shared axis keeps a field sort only with op min or max.)
AREA_Y = {"field": "name", "type": "nominal", "title": None, "sort": {**sort_by("sky130_area_um2"), "op": "min"}}


def chart_area(t, baseline):
    """Bars with emphasis: implementations whose sky130 area differs from SystemVerilog's."""
    return {
        "title": {"text": "Synthesized area (sky130)",
                  "subtitle": "Highlighted: implementations whose area differs from SystemVerilog's (the line)."},
        "height": {"step": 18}, "width": 560,
        "transform": [{"filter": "isValid(datum.sky130_area_um2)"},
                      {"calculate": f"abs(datum.sky130_area_um2 - {baseline}) > 2 ? 'differs' : 'same'", "as": "vs_sv"}],
        "layer": [
            {"mark": {"type": "bar", "size": 12},
             "encoding": {"y": AREA_Y, "x": {"field": "sky130_area_um2", "type": "quantitative", "title": "Area (µm²)"},
                          "color": {"field": "vs_sv", "type": "nominal", "legend": None,
                                    "scale": {"domain": ["differs", "same"], "range": [t["series1"], t["deemph"]]}},
                          "tooltip": [{"field": "name", "title": "Implementation"},
                                      {"field": "sky130_area_um2", "title": "Area (µm²)", "format": ".0f"},
                                      {"field": "sky130_cells", "title": "Cells"}, {"field": "flops", "title": "Flops"},
                                      {"field": "critical_path_ns", "title": "Critical path (ns)"},
                                      {"field": "power_mw", "title": "Power (mW)"}]}},
            {"mark": {"type": "text", "align": "left", "dx": 4},
             "transform": [{"filter": "datum.vs_sv === 'differs'"}],
             "encoding": {"y": AREA_Y, "x": {"field": "sky130_area_um2", "type": "quantitative"},
                          "text": {"field": "sky130_area_um2", "format": ".0f"}}},
            {"mark": {"type": "rule", "strokeWidth": 1, "color": t["secondary"]}, "data": {"values": [{"b": baseline}]},
             "encoding": {"x": {"field": "b", "type": "quantitative"}}},
        ],
    }


KIND_LABELS = {"standalone": "Standalone compiler", "host-subset": "Host-language subset", "embedded": "Embedded DSL"}


def chart_build_time(t):
    return {
        "title": {"text": "Build time", "subtitle": "Source to Verilog, warm caches (log scale)"},
        "height": {"step": 22}, "width": 560,
        "transform": [{"filter": "datum.build_s > 0"},
                      {"calculate": f"({json.dumps(KIND_LABELS)})[datum.kind] || datum.kind", "as": "Kind"}],
        "mark": {"type": "bar", "size": 14, "clip": True},
        "encoding": {"y": {"field": "name", "type": "nominal", "title": None, "sort": sort_by("build_s")},
                     "x": {"field": "build_s", "type": "quantitative", "title": "Seconds",
                           "scale": {"type": "log", "domainMin": 0.005}},
                     "x2": {"datum": 0.005},  # (Log-scale bars need an explicit positive baseline.)
                     "color": {"field": "Kind", "type": "nominal", "title": None,
                               "scale": {"domain": list(KIND_LABELS.values())}},
                     "tooltip": [{"field": "name", "title": "HDL"}, {"field": "build_s", "title": "Build (s)"},
                                 {"field": "Kind"}, {"field": "version", "title": "Version"}]},
    }


def chart_bars(field, title, subtitle, axis, log=False, fmt=None, order="ascending"):
    """Single-series horizontal bars over base implementations, sorted by field in order (put what's better on top)."""
    x = {"field": field, "type": "quantitative", "title": axis}
    enc = {}
    if log:
        x["scale"] = {"type": "log", "domainMin": 1}
        enc["x2"] = {"datum": 1}  # (Log-scale bars need an explicit positive baseline.)
    return {
        "title": {"text": title, "subtitle": subtitle}, "height": {"step": 22}, "width": 560,
        "transform": [{"filter": f"isValid(datum.{field})"}],
        "mark": {"type": "bar", "size": 14},
        "encoding": {"y": {"field": "name", "type": "nominal", "title": None, "sort": sort_by(field, order)}, "x": x, **enc,
                     "tooltip": [{"field": "name", "title": "HDL"}, {"field": field, "title": axis, **({"format": fmt} if fmt else {})},
                                 {"field": "gen_dialect", "title": "Dialect"},
                                 {"field": "gen_source_mapping", "title": "Source mapping"}]},
    }


def chart_gen_size():
    """Bars: size of the generated Verilog relative to its source (its whole implementation), in characters, lines or
    LLM tokens (the shared selection; log scale)."""
    return {
        "title": {"text": "Generated Verilog size",
                  "subtitle": "Relative to its source, the whole implementation (comments excluded; log scale)"},
        "height": {"step": 22}, "width": 560,
        "params": [UNIT_PARAM],
        "transform": [{"filter": "isValid(datum.gen_lines) && datum.total_lines > 0"},
                      {"calculate": f"100 * ({pick_unit('gen')}) / ({pick_unit('total')})", "as": "size"}],
        "mark": {"type": "bar", "size": 14},
        "encoding": {"y": {"field": "name", "type": "nominal", "title": None, "sort": {"field": "size", "op": "min"}},
                     "x": {"field": "size", "type": "quantitative", "title": "Generated, % of source",
                           "scale": {"type": "log", "domainMin": 10},
                           "axis": {"values": [10, 30, 100, 300, 1000, 3000, 10000, 30000]}},
                     "x2": {"datum": 10},
                     "tooltip": [{"field": "name", "title": "HDL"}, {"field": "size", "title": "% of source", "format": ".0f"},
                                 {"field": "gen_chars", "title": "Characters"},
                                 {"field": "gen_lines", "title": "Lines"}, {"field": "gen_tokens", "title": "LLM tokens"},
                                 {"field": "gen_modules", "title": "Modules"}, {"field": "gen_dialect", "title": "Dialect"},
                                 {"field": "gen_source_mapping", "title": "Source mapping"}]},
    }


def chart_rtl_cleanup(t):
    """Dumbbell: Yosys cells as generated -> after generic optimization."""
    return {
        "title": {"text": "Structure of the generated Verilog",
                  "subtitle": "Yosys cells as elaborated, and after generic optimization (how much cleanup it relies on)"},
        "height": {"step": 22}, "width": 560,
        "transform": [{"filter": "isValid(datum.rtl_cells_raw)"},
                      {"fold": ["rtl_cells_raw", "rtl_cells_opt"], "as": ["measure", "cells"]},
                      {"calculate": "datum.measure === 'rtl_cells_raw' ? 'As generated' : 'Optimized'", "as": "Stage"}],
        "encoding": {"y": {"field": "name", "type": "nominal", "title": None, "sort": sort_by("rtl_cells_raw")}},
        "layer": [
            {"mark": {"type": "rule", "strokeWidth": 2},
             "encoding": {"x": {"aggregate": "min", "field": "cells", "type": "quantitative"},
                          "x2": {"aggregate": "max", "field": "cells"}}},
            {"mark": {"type": "point", "filled": True, "size": 90, "stroke": t["surface"], "strokeWidth": 2, "opacity": 1},
             "encoding": {"x": {"field": "cells", "type": "quantitative", "title": "Yosys cells (word-level)"},
                          "color": {"field": "Stage", "type": "nominal", "title": None,
                                    "scale": {"domain": ["As generated", "Optimized"], "range": [t["series1"], t["light1"]]}},
                          "tooltip": [{"field": "name", "title": "HDL"}, {"field": "rtl_cells_raw", "title": "Cells as generated"},
                                      {"field": "rtl_cells_opt", "title": "Cells optimized"},
                                      {"field": "rtl_named_wires", "title": "Named wires"}]}},
        ],
    }


def chart_feature_vs_size(t, taxonomy, hdls, records):
    """Strip plot: core tokens of each HDL's base implementation, by its level of a selectable feature."""
    feats = taxonomy["feature"]
    values = [{"impl": r["impl"], "name": r["name"], "core_tokens": r["core_tokens"], "feature": f["name"], "level": a["level"],
               "level_label": f'{a["level"]}: {f["levels"][a["level"]].split(":")[0]}'}
              for r in records if r["core_tokens"]
              for f in feats if (a := hdls.get(r["hdl"], {}).get("features", {}).get(f["id"]))]
    return {
        "title": {"text": "Feature level vs code size",
                  "subtitle": "Core tokens of each implementation, grouped by its HDL's level of the selected feature"},
        "data": {"values": values},
        "params": [{"name": "feature", "value": "Declaration burden",
                    "bind": {"input": "select", "options": [f["name"] for f in feats], "name": "Feature: "}}],
        "transform": [{"filter": "datum.feature === feature"}],
        "facet": {"row": {"field": "level_label", "type": "ordinal", "title": None, "sort": "ascending",
                          "header": {"labelAngle": 0, "labelAlign": "left", "labelAnchor": "start",
                                     "labelColor": t["secondary"], "labelFontSize": 12, "labelPadding": 4,
                                     "labelOrient": "top"}}},
        "resolve": {"scale": {"y": "independent"}},
        "spacing": 14,
        "spec": {
            "width": 560, "height": {"step": 20},
            "mark": {"type": "point", "filled": True, "size": 90, "stroke": t["surface"], "strokeWidth": 2,
                     "opacity": 1, "color": t["series1"]},
            "encoding": {"x": {"field": "core_tokens", "type": "quantitative", "title": "Core tokens",
                               "scale": {"zero": True}},
                         "y": {"field": "name", "type": "nominal", "title": None, "sort": sort_by("core_tokens")},
                         "tooltip": [{"field": "name", "title": "HDL"}, {"field": "level_label", "title": "Level"},
                                     {"field": "core_tokens", "title": "Core tokens"}]},
        },
    }


def chart_power(t):
    """Dumbbell: power as written vs with clock gates inserted by synthesis, for base and @low-power implementations."""
    return {
        "title": {"text": "Power and clock gating",
                  "subtitle": "As written and with clock gates inserted by synthesis"},
        "height": {"step": 22}, "width": 560,
        "transform": [{"filter": "isValid(datum.power_mw)"},
                      {"fold": ["power_mw", "power_cg_mw"], "as": ["measure", "mw"]},
                      {"calculate": "datum.measure === 'power_mw' ? 'As written' : 'Tool-gated'", "as": "Synthesis"}],
        "encoding": {"y": {"field": "name", "type": "nominal", "title": None, "sort": sort_by("power_cg_mw")}},
        "layer": [
            {"mark": {"type": "rule", "strokeWidth": 2},
             "encoding": {"x": {"aggregate": "min", "field": "mw", "type": "quantitative"},
                          "x2": {"aggregate": "max", "field": "mw"}}},
            {"mark": {"type": "point", "filled": True, "size": 90, "stroke": t["surface"], "strokeWidth": 2, "opacity": 1},
             "encoding": {"x": {"field": "mw", "type": "quantitative", "title": "Power at 100 MHz (mW)",
                                "scale": {"zero": False}},
                          "color": {"field": "Synthesis", "type": "nominal", "title": None,
                                    "scale": {"domain": ["As written", "Tool-gated"], "range": [t["series1"], t["light1"]]}},
                          "tooltip": [{"field": "name", "title": "Implementation"},
                                      {"field": "power_mw", "title": "Power (mW)"},
                                      {"field": "power_cg_mw", "title": "Tool-gated (mW)"},
                                      {"field": "clock_gates", "title": "Clock gates (in code)"},
                                      {"field": "sky130_area_um2", "title": "Area (µm²)"}]}},
        ],
    }


def learning_data(hdls):
    """Per-HDL learning data for charts, in the charts' shared row order (days from scratch, then name)."""
    rows = []
    for h, d in hdls.items():
        L = d.get("learning", {})
        if not isinstance(L.get("days_scratch"), (int, float)):
            continue
        vo, gr, cc = L.get("vocabulary", {}), L.get("grammar", {}), L.get("concepts", {})
        rows.append({"base_name": d.get("name", h), "base": L.get("base") or "none", "From scratch": L["days_scratch"],
                     "From base": L["days_base"], "Vocabulary|Base": vo.get("base", 0), "Vocabulary|New": vo.get("new", 0),
                     "Grammar|Base": gr.get("base", 0), "Grammar|New": gr.get("new", 0),
                     "Concepts|Base": len(cc.get("base", [])), "Concepts|New": len(cc.get("new", []))})
    return sorted(rows, key=lambda r: (r["From scratch"], r["base_name"].lower()))


def bug_study():
    """bugs/results.json (flow/bug_study.py), or None."""
    p = ROOT / "bugs" / "results.json"
    return json.loads(p.read_text()) if p.exists() else None


def chart_bug_likelihood(t, hdls):
    """Stacked bars: of the study's real bugs, how many each HDL would make unlikely, less likely, or leave as likely."""
    study = bug_study()
    if not study:
        return None
    allbugs = [b for c in study["cores"].values() for b in c["bugs"].values()]
    values = []
    for h in study["hdls"]:
        c = collections.Counter(b["likelihood"][h] for b in allbugs)
        for i, (level, label) in enumerate((("unlikely", "Unlikely"), ("less", "Less likely"),
                                            ("similar", "About as likely"))):
            values.append({"base_name": hdls.get(h, {}).get("name", h), "Likelihood": label, "bugs": c[level],
                           "rank": -(2 * c["unlikely"] + c["less"]), "stack": i})
    return {
        "title": {"text": "Real bugs, if written in each HDL",
                  "subtitle": f"{len(allbugs)} RTL bugs from CV32E40P and Ibex, by whether the HDL's properties would "
                              "prevent or reduce them"},
        "data": {"values": values}, "height": {"step": 20}, "width": 560,
        "mark": {"type": "bar", "stroke": t["surface"], "strokeWidth": 1},
        "encoding": {
            "y": {"field": "base_name", "type": "nominal", "title": None, "sort": {"field": "rank", "op": "min"}},
            "x": {"field": "bugs", "type": "quantitative", "stack": "zero", "title": "Bugs"},
            "color": {"field": "Likelihood", "type": "nominal", "title": None,
                      "scale": {"domain": ["Unlikely", "Less likely", "About as likely"],
                                "range": [t["series1"], t["light1"], t["deemph"]]}},
            "order": {"field": "stack", "sort": "ascending"},
            "tooltip": [{"field": "base_name", "title": "HDL"}, {"field": "Likelihood"}, {"field": "bugs", "title": "Bugs"}]},
    }


def chart_bug_classes(t, hdls):
    """Stacked bars: the study's bugs by root cause, split by whether any language property addresses them."""
    study = bug_study()
    if not study:
        return None
    rows = collections.Counter()
    for c in study["cores"].values():
        for b in c["bugs"].values():
            name = f'{b["class"]}. {study["classes"][str(b["class"])]}'
            kind = ("Prevented by some HDLs" if b["prevented_by"] else
                    "Reduced by some HDLs" if b["reduced_by"] else "No language property helps")
            rows[(name, kind, b["class"])] += 1
    stack = {"Prevented by some HDLs": 0, "Reduced by some HDLs": 1, "No language property helps": 2}
    values = [{"Root cause": n, "Effect": k, "bugs": v, "order": c, "stack": stack[k]} for (n, k, c), v in rows.items()]
    return {
        "title": {"text": "Real bugs by root cause",
                  "subtitle": "And whether a language property would prevent or reduce them"},
        "data": {"values": values}, "height": {"step": 20}, "width": 560,
        "mark": {"type": "bar", "stroke": t["surface"], "strokeWidth": 1},
        "encoding": {
            "y": {"field": "Root cause", "type": "nominal", "title": None, "sort": {"field": "order", "op": "min"}},
            "x": {"field": "bugs", "type": "quantitative", "stack": "zero", "title": "Bugs"},
            "color": {"field": "Effect", "type": "nominal", "title": None,
                      "scale": {"domain": ["Prevented by some HDLs", "Reduced by some HDLs", "No language property helps"],
                                "range": [t["series1"], t["light1"], t["deemph"]]}},
            "order": {"field": "stack", "sort": "ascending"},
            "tooltip": [{"field": "Root cause"}, {"field": "Effect"}, {"field": "bugs", "title": "Bugs"}]},
    }


def chart_learning(t, hdls):
    """Dumbbell: days to become productive from the base language -> from scratch, per HDL."""
    values = learning_data(hdls)
    if not values:
        return None
    return {
        "title": {"text": "Learning effort", "subtitle": "Days to become productive: knowing the base language vs from scratch"},
        "data": {"values": values}, "height": {"step": 22}, "width": 560,
        "transform": [{"fold": ["From base", "From scratch"], "as": ["Scenario", "days"]},
                      {"filter": "datum.base != 'none' || datum.Scenario == 'From scratch'"}],  # No base: one point
        "encoding": {"y": {"field": "base_name", "type": "nominal", "title": None,
                           "sort": [v["base_name"] for v in values]}},
        "layer": [
            {"mark": {"type": "rule", "strokeWidth": 2},
             "encoding": {"x": {"aggregate": "min", "field": "days", "type": "quantitative"},
                          "x2": {"aggregate": "max", "field": "days"}}},
            {"mark": {"type": "point", "filled": True, "size": 90, "stroke": t["surface"], "strokeWidth": 2, "opacity": 1},
             "encoding": {"x": {"field": "days", "type": "quantitative", "title": "Days"},
                          "color": {"field": "Scenario", "type": "nominal", "title": None,
                                    "scale": {"domain": ["From base", "From scratch"], "range": [t["light1"], t["series1"]]}},
                          "tooltip": [{"field": "base_name", "title": "HDL"}, {"field": "base", "title": "Base language"},
                                      {"field": "Scenario"}, {"field": "days", "title": "Days"}]}},
        ],
    }


def chart_learning_counts(t, hdls):
    """Small multiples sharing the HDL axis: vocabulary, grammar and concepts, each stacked as base language + new.
    (Not one stacked bar: the units differ.)"""
    values = learning_data(hdls)
    if not values:
        return None
    order = [v["base_name"] for v in values]
    def panel(measure, first):
        parts = ["Base", "New"]
        return {
            "width": 200, "height": {"step": 22},
            "transform": [{"fold": [f"{measure}|{p}" for p in parts], "as": ["key", "count"]},
                          {"calculate": "split(datum.key, '|')[1] == 'Base' ? 'Base language' : 'New in the HDL'",
                           "as": "Part"},
                          {"joinaggregate": [{"op": "sum", "field": "count", "as": "total"}], "groupby": ["base_name"]}],
            "mark": {"type": "bar", "cornerRadiusEnd": 0, "stroke": t["surface"], "strokeWidth": 1},
            "encoding": {
                "y": {"field": "base_name", "type": "nominal", "title": None, "sort": order,
                      **({} if first else {"axis": None})},
                "x": {"field": "count", "type": "quantitative", "stack": "zero", "title": measure,
                      "axis": {"tickCount": 4}},
                "color": {"field": "Part", "type": "nominal", "title": None,
                          "scale": {"domain": ["Base language", "New in the HDL"], "range": [t["light1"], t["series1"]]}},
                "order": {"field": "Part", "sort": "ascending"},
                "tooltip": [{"field": "base_name", "title": "HDL"}, {"field": "base", "title": "Base language"},
                            {"field": "Part"}, {"field": "count", "title": measure},
                            {"field": "total", "title": "Total"}]},
        }
    return {
        "title": {"text": "What there is to learn",
                  "subtitle": "Counts needed for idiomatic hardware design, from the base language and new in the HDL "
                              "(rows as in Learning effort)"},
        "data": {"values": values}, "spacing": 14,
        "hconcat": [panel(m, i == 0) for i, m in enumerate(["Vocabulary", "Grammar", "Concepts"])],
        "resolve": {"scale": {"color": "shared"}},
    }


def chart_change(t, steps, measure, title, subtitle, axis):
    """A change study's stacked bars: measure (chg<k>_<measure>) per implementation, a segment per step."""
    names = [f"{k}. {s['name']}" for k, s in enumerate(steps, 1)]
    fields = [f"chg{k}_{measure}" for k in range(1, len(steps) + 1)]
    return {
        "title": {"text": title, "subtitle": subtitle}, "height": {"step": 22}, "width": 560,
        "transform": [{"filter": f"isValid(datum.{fields[0]})"},
                      {"fold": fields, "as": ["field", "value"]},
                      {"calculate": f"indexof({json.dumps(fields)}, datum.field)", "as": "step_index"},
                      {"calculate": f"{json.dumps(names)}[datum.step_index]", "as": "step"},
                      {"joinaggregate": [{"op": "sum", "field": "value", "as": "total"}], "groupby": ["impl"]}],
        "mark": {"type": "bar", "size": 14},
        "encoding": {
            "y": {"field": "name", "type": "nominal", "title": None, "sort": {"field": "total", "op": "max"}},
            "x": {"field": "value", "type": "quantitative", "aggregate": "sum", "title": axis},
            "color": {"field": "step", "type": "nominal", "title": "Step",
                      "scale": {"domain": names, "range": t["categorical"][:len(names)]}},
            "order": {"field": "step_index", "type": "quantitative"},
            "tooltip": [{"field": "name", "title": "HDL"}, {"field": "step", "title": "Step"},
                        {"field": "value", "title": axis}, {"field": "total", "title": "All steps"}]},
    }


def charts(records, theme, taxonomy=None, hdls=None):
    sv = next((r["sky130_area_um2"] for r in records if r["impl"] == "systemverilog"), None)
    steps = change_steps(records[0]["design"]) if records else []
    specs = {} if not steps else {
        "change-size": chart_change(theme, steps, "tokens", "Change size",
                                    "Core LLM tokens added and removed by each step, comments and formatting "
                                    "excluded (see methodology)", "LLM tokens changed"),
        "change-scatter": chart_change(theme, steps, "hunks", "Change scatter",
                                       "Contiguous runs of changed core lines (hunks) per step", "Hunks"),
        "change-attempts": chart_change(theme, steps, "attempts", "Change effort",
                                        "The agent's compile/simulate attempts per step", "Attempts"),
    }
    specs |= {
        "code-size": chart_code_size(theme, any(r.get("core_tokens") for r in records),
                                     [p for p, f in (("Stitching", "stitch_tokens"), ("Library", "library_tokens"))
                                      if any(r.get(f) for r in records)]),
        "generated-lines": chart_gen_size(),
        "build-time": chart_build_time(theme),
        "area": chart_area(theme, sv or 0),
        "names-preserved": chart_bars("names_preserved_pct", "Names preserved in generated Verilog",
                                      "Share of the core's signal names found in the output (heuristic)", "Percent",
                                      order="descending"),
        "rtl-cleanup": chart_rtl_cleanup(theme),
        "timing": chart_bars("critical_path_ns", "Critical path (sky130)",
                             "Worst path delay, from static timing of the unplaced netlist (see methodology)", "ns"),
        "power": chart_power(theme),
    }
    if taxonomy:
        specs["feature-vs-size"] = chart_feature_vs_size(theme, taxonomy, hdls, records)
    # Nor charts of measures a design has none of (e.g. hardware of a module without logic).
    for cid, field in CHART_FIELDS.items():
        if cid in specs and not any(r.get(field) for r in records):
            del specs[cid]
    return specs


CHART_FIELDS = {"change-size": "chg1_tokens", "change-scatter": "chg1_tokens", "change-attempts": "chg1_tokens",
                "area": "sky130_area_um2", "timing": "critical_path_ns", "power": "power_mw",
                "names-preserved": "core_tokens", "rtl-cleanup": "core_tokens", "feature-vs-size": "core_tokens"}
CHART_IDS = ("change-size", "change-scatter", "change-attempts", "code-size", "generated-lines", "build-time", "area", "names-preserved", "rtl-cleanup",
             "timing", "power", "feature-vs-size")


# Selection (set by the page): the selected implementations' ids (sel), display names (selnames), and the HDL names
# of selected base and @generic implementations (selbases, for charts pairing those by HDL). Marks of unselected implementations fade, and selected names on y axes are emphasized.
# (Aggregated marks, like a dumbbell's connector, have no impl, so they match by name.)
SEL_TEST = ("length(sel) == 0 || indexof(sel, datum.impl) >= 0 || (!datum.impl && (indexof(selnames, datum.name) >= 0"
            " || indexof(selbases, datum.base_name) >= 0))")


def with_selection(spec, t):
    """spec, with selection highlighting added to every mark and every y axis of implementation names."""
    def walk(node):
        if isinstance(node, dict):
            if "mark" in node:
                enc = node.setdefault("encoding", {})
                enc["opacity"] = {"condition": {"test": SEL_TEST, "value": 1}, "value": 0.15}
            for enc in [node.get("encoding")] if isinstance(node.get("encoding"), dict) else []:
                y = enc.get("y")
                if (isinstance(y, dict) and y.get("field") in ("name", "base_name") and y.get("type") == "nominal"
                        and y.get("axis", {}) is not None):
                    names = "selnames" if y["field"] == "name" else "selbases"
                    emph = f"indexof({names}, datum.value) >= 0"
                    y.setdefault("axis", {}).update(
                        {"labelFontWeight": {"condition": {"test": emph, "value": "bold"}, "value": "normal"},
                         "labelColor": {"condition": {"test": emph, "value": t["primary"]}, "value": t["secondary"]}})
            for v in node.values():
                walk(v)
        elif isinstance(node, list):
            for v in node:
                walk(v)
    walk(spec)
    spec["params"] = spec.get("params", []) + [{"name": n, "value": []} for n in ("sel", "selnames", "selbases")] + [
        {"name": "selonly", "value": False}]
    # "Selected only": drop unselected implementations (last, so pairing transforms see every implementation).
    spec["transform"] = spec.get("transform", []) + [
        {"filter": f"!selonly || {SEL_TEST}"}]
    return spec


def finish(spec, records, theme, select=True):
    """A complete spec; with the model selection's highlighting unless select is False (charts not about HDLs)."""
    spec = copy.deepcopy(spec)  # (Specs share sub-dicts, e.g. AREA_Y, that with_selection modifies per theme.)
    spec = {"$schema": "https://vega.github.io/schema/vega-lite/v6.json", "data": {"values": records}, **spec,
            "config": vl_config(theme)}
    return with_selection(spec, theme) if select else spec


# ---------------------------------------------------------------------------------------------------------------
# Page.

def md_text(text, base_dir):
    """Markdown text to HTML, with links relative to base_dir (repo-relative) pointing at GitHub."""
    text = re.sub(r"\]\((?!https?:|#)([^)]+)\)", lambda m: f"]({REPO_URL}{base_dir}{m.group(1)})", text)
    return markdown.markdown(text, extensions=["tables", "fenced_code"])


def md(path):
    """Markdown file to HTML, with repo-relative links pointing at GitHub."""
    text = (ROOT / path).read_text()
    base = REPO_URL + str(Path(path).parent) + "/"
    text = re.sub(r"\]\((?!https?:|#)([^)]+)\)", lambda m: f"]({base}{m.group(1)})", text)
    return markdown.markdown(text, extensions=["tables", "fenced_code"])


def rating_cells(dims, ratings):
    """Ordinal rating cells for dims (feature-like definitions) from ratings ({id: {level, how, note, evidence}})."""
    cells = []
    for f in dims:
        a = ratings.get(f["id"])
        if not a:
            cells.append('<td class="lvl na">–</td>')
            continue
        lvl = a["level"]
        n = len(f["levels"])
        tip = f'<b>{html.escape(f["name"])}: {html.escape(f["levels"][lvl])}</b>'
        if a.get("how"):
            tip += f'<code>{html.escape(a["how"])}</code>'
        if a.get("note"):
            tip += html.escape(a["note"])
        ev = a.get("evidence")
        if ev:
            url = ev if ev.startswith("http") else REPO_URL + ev
            tip += f'<br><a href="{html.escape(url)}">Evidence</a>' if " " not in ev else f"<br>Evidence: {html.escape(ev)}"
        # Map the level onto the 4-step ordinal ramp (dimensions have 2-4 levels).
        step = round(lvl * 3 / (n - 1)) if n > 1 else 0
        cells.append(f'<td class="lvl s{step}" tabindex="0" data-tipx="{html.escape(tip)}">{lvl}<span class="of">/{n - 1}</span></td>')
    return "".join(cells)


def level_legend(dims):
    return "".join(
        f'<div class="flegend"><h4>{html.escape(f["name"])}</h4><p class="q">{html.escape(f["question"])}</p><ol start="0">'
        + "".join(f"<li>{html.escape(l)}</li>" for l in f["levels"]) + "</ol></div>" for f in dims)


def hdl_order(taxonomy, hdls):
    """HDLs grouped by implementation kind, then by name."""
    kinds = list({c["id"]: c for c in taxonomy["categorical"]}["kind"]["values"])
    return sorted(hdls, key=lambda h: (kinds.index(hdls[h].get("kind")) if hdls[h].get("kind") in kinds else 99,
                                       hdls[h].get("name", h).lower()))


def feature_matrix(taxonomy, hdls):
    feats = taxonomy["feature"]
    cats = {c["id"]: c for c in taxonomy["categorical"]}
    head = "".join(f'<th scope="col" data-tip="{html.escape(f["question"])}">{html.escape(f["name"])}</th>' for f in feats)
    body = []
    for h in hdl_order(taxonomy, hdls):
        d = hdls[h]
        host = f' ({html.escape(d["host"])})' if d.get("host") else ""
        body.append(f'<tr data-hdl="{html.escape(h)}"><th scope="row"><span class="hdl">{html.escape(d.get("name", h))}</span>'
                    f'<span class="sub">{html.escape(d.get("kind", ""))}{host} · {html.escape(", ".join(d.get("paradigms", [])))}'
                    f'</span></th>{rating_cells(feats, d.get("features", {}))}</tr>')
    paradigm_defs = "".join(f"<dt>{html.escape(k)}</dt><dd>{html.escape(v)}</dd>" for k, v in cats["paradigms"]["values"].items())
    return (f'<div class="tablewrap"><table class="matrix"><thead><tr><th>HDL</th>{head}</tr></thead>'
            f'<tbody>{"".join(body)}</tbody></table></div>'
            f'<details><summary>Feature levels and paradigms</summary><div class="flegends">{level_legend(feats)}</div>'
            f'<dl class="paradigms">{paradigm_defs}</dl></details>')


def ai_rounds(designs):
    """Each design's AI round (METRICS.md "Working with an AI"): ai-effort.json rows of the agents given the round's
    task, for their own HDLs. In the early rounds ("You're implementing ..."), an agent's design is the one it spent
    the most calls on, and for the RISC-V core, SystemVerilog and TL-Verilog come from their re-runs ("in an HDL"),
    not from other agents' use of the coordinator's SystemVerilog reference. Later rounds' files hold only their own
    agents (flow/ai_effort.py --design); a task naming one HDL counts only that HDL, and SystemVerilog, the
    reference the others check against, counts only where it's an agent's main HDL."""
    early = lambda r: r["task"].startswith("You're implementing")
    later = re.compile(r"^You're continuing a task|hdl-brief|^Your HDL is .*(decoder|change)-brief")
    ai = {d: [r for r in json.loads(f.read_text()) if (early(r) and (
              d != "riscv" or r["impl"] not in ("systemverilog", "tl-verilog") or " in an HDL" in r["task"]))
              or later.search(r["task"])]
          for d in designs if (f := ROOT / "designs" / d / "ai-effort.json").exists()}
    calls = collections.Counter()
    for d, rows in ai.items():
        calls.update({(r["agent"], d): r["calls"] for r in rows if early(r)})
    main = {a: max((n, d) for (a2, d), n in calls.items() if a2 == a)[1] for a, _ in calls}
    top = collections.defaultdict(lambda: ("", 0))  # (An agent's most-called HDL, per design.)
    for d, rows in ai.items():
        for r in rows:
            if r["calls"] > top[r["agent"], d][1]:
                top[r["agent"], d] = (r["impl"], r["calls"])
    def own(r, d):
        if early(r):
            return main[r["agent"]] == d
        named = re.search(r'for HDL "([\w-]+)"|^Your HDL is ([\w-]+)', r["task"])
        if named:
            return r["impl"] == (named[1] or named[2]).lower()
        return r["impl"] != "systemverilog" or top[r["agent"], d][0] == "systemverilog"
    return {d: rows for d, rows in ((d, [r for r in rows if own(r, d)]) for d, rows in ai.items()) if rows}


def ramp(colors, n):
    """n colors evenly along the piecewise-linear ramp through colors (hex)."""
    rgb = [[int(c[k:k + 2], 16) for k in (1, 3, 5)] for c in colors]
    out = []
    for i in range(n):
        x = i / max(n - 1, 1) * (len(rgb) - 1)
        k = min(int(x), len(rgb) - 2)
        out.append("#" + "".join(f"{round(a + (b - a) * (x - k)):02x}" for a, b in zip(rgb[k], rgb[k + 1])))
    return out


def chart_ai_effort(t, hdls, designs, measure="failed"):
    """Stacked bars: failed (measure "failed") or all ("attempts") compile/simulate attempts per HDL in each AI
    round."""
    values = [{"name": hdls.get(r["impl"], {}).get("name", r["impl"]), "hdl": r["impl"], "design": design_intro(d)[0],
               "failed": r["failed_attempts"], "attempts": r["attempts"]}
              for d, rows in ai_rounds(designs).items() for r in rows if "@" not in r["impl"]]
    if not values:
        return None
    order = [design_intro(d)[0] for d in DESIGN_ORDER if any(v["design"] == design_intro(d)[0] for v in values)]
    for v in values:
        v["round"] = order.index(v["design"])
    return {
        "title": {"text": f"Working with an AI: {'failed attempts' if measure == 'failed' else 'attempts'}",
                  "subtitle": f"{'Failed compile' if measure == 'failed' else 'Compile'}/simulate attempts per design's round "
                              "(later JPEG rounds less controlled: methodology)"},
        "data": {"values": values}, "height": {"step": 20}, "width": 560,
        "mark": {"type": "bar", "size": 14},
        "encoding": {
            "y": {"field": "name", "type": "nominal", "title": None, "sort": {"field": measure, "op": "sum"}},
            "x": {"field": measure, "type": "quantitative", "aggregate": "sum",
                  "title": "Failed attempts" if measure == "failed" else "Attempts"},
            "color": {"field": "design", "type": "nominal", "title": "Design",
                      "scale": {"domain": order, "range": ramp(t["ordinal"][::-1], len(order))}},
            "order": {"field": "round", "type": "quantitative"},
            "tooltip": [{"field": "name", "title": "HDL"}, {"field": "design", "title": "Design"},
                        {"field": "failed", "title": "Failed attempts"}, {"field": "attempts", "title": "Attempts"}]},
    }


def sources_table(taxonomy, hdls, designs):
    """Each HDL's version as recorded and its links (toolchains/<hdl>/features.toml `links`)."""
    versions = {r["hdl"]: r.get("version") for results in designs.values() for r in results if "@" not in r["hdl"]}
    rows_ = "".join(
        f'<tr><th scope="row">{html.escape(hdls[h].get("name", h))}</th>'
        f'<td>{html.escape(versions.get(h) or "–")}</td><td>'
        + " · ".join(f'<a href="{html.escape(url)}">{html.escape(kind)}</a>'
                     for kind, url in hdls[h].get("links", {}).items())
        + "</td></tr>" for h in hdl_order(taxonomy, hdls))
    return ('<table class="sources"><thead><tr><th scope="col">HDL</th><th scope="col">Version used</th>'
            f'<th scope="col">Links</th></tr></thead><tbody>{rows_}</tbody></table>')


def ecosystem_matrix(taxonomy, hdls, designs):
    """Tools and ecosystem ratings (features.toml [[ecosystem]]), with measurements across designs."""
    dims = taxonomy.get("ecosystem", [])
    if not any(hdls[h].get("ecosystem") for h in hdls):
        return ""
    base = {d: {r["hdl"]: r for r in results if "@" not in r["hdl"]} for d, results in designs.items()}
    ai = ai_rounds(designs)
    def num(v, fmt="{:g}", sort=None):
        return (f'<td class="num" data-sort="{v if sort is None else sort}">{fmt.format(v)}</td>' if v is not None
                else '<td class="na">–</td>')
    head = ("".join(f'<th scope="col" data-tip="{html.escape(f["question"])}">{html.escape(f["name"])}</th>' for f in dims)
            + '<th scope="col" data-tip="Share of the core&#39;s signal names found in the generated Verilog, averaged over the '
              'designs (heuristic; see methodology)">Names kept %</th>'
            + f'<th scope="col" data-tip="Source to Verilog, warm caches, for each design">Build (s): {" / ".join(map(html.escape, base))}</th>'
            + '<th scope="col" data-tip="Compile/simulate attempts that failed while an AI agent implemented each design '
              f'(methodology: Working with an AI)">AI failures: {" / ".join(map(html.escape, ai))}</th>')
    body = []
    for h in hdl_order(taxonomy, hdls):
        d = hdls[h]
        eco = d.get("ecosystem", {})
        codegen = "".join(f'<li><code>{html.escape(c["option"])}</code>{" (used)" if c.get("used") else ""}: '
                          f'{html.escape(c["effect"])}</li>' for c in eco.get("codegen", []))
        tip = (f'<b>{html.escape(d.get("name", h))}: generated-code options</b>'
               + (f"<ul>{codegen}</ul>" if codegen else "<br>None.") + html.escape(eco.get("codegen_note", "")))
        names = [b[h].get("verilog", {}).get("names_preserved_pct") for b in base.values() if h in b]
        names = [n for n in names if n is not None]
        fails = [sum(r["failed_attempts"] for r in rows if r["impl"] == h) if any(r["impl"] == h for r in rows) else None
                 for rows in ai.values()]
        body.append(f'<tr data-hdl="{html.escape(h)}"><th scope="row" class="tipcell" tabindex="0" data-tipx="{html.escape(tip)}">'
                    f'<span class="hdl">{html.escape(d.get("name", h))}</span></th>{rating_cells(dims, eco)}'
                    + num(round(sum(names) / len(names)) if names else None)
                    + (lambda t: f'<td class="num" data-sort="{t[-1] or 0}">{" / ".join("–" if v is None else f"{v:g}" for v in t)}</td>')(
                        [b[h].get("build_s") if h in b else None for b in base.values()])
                    + f'<td class="num" data-sort="{sum(f or 0 for f in fails)}">{" / ".join("–" if f is None else str(f) for f in fails)}</td>'
                    + "</tr>")
    return (f'<div class="tablewrap"><table class="matrix sortable eco"><thead><tr><th>HDL</th>{head}</tr></thead>'
            f'<tbody>{"".join(body)}</tbody></table></div>'
            f'<details><summary>Ecosystem levels</summary><div class="flegends">{level_legend(dims)}</div></details>')


def diagnostics_table(taxonomy, hdls):
    """The diagnostics test (diagnostics/SPEC.md): how each toolchain reports the same three bugs."""
    files = {p.stem: tomllib.loads(p.read_text()) for p in sorted((ROOT / "diagnostics").glob("*.toml"))}
    if not files:
        return ""
    bugs = [("undefined", "Misspelled name"), ("paren", "Unbalanced paren"), ("syntax", "Unclosed block*"),
            ("width", "Width mismatch"), ("multiple", "Conflicting assignments"), ("loop", "Combinational loop")]
    where = {("compiler", "source"): "source", ("compiler", "generated"): "generated", ("compiler", "other"): "unlocated",
             ("lint", "source"): "lint, source", ("lint", "generated"): "lint, generated", ("lint", "other"): "lint"}
    body = []
    for h in hdl_order(taxonomy, hdls):
        if h not in files:
            continue
        cells, total = [], 0
        for bug, title in bugs:
            b = files[h].get(bug, {})
            lvl = b.get("level")
            if lvl is None:
                cells.append('<td class="na">–</td>')
                continue
            total += lvl
            status, icon, label = STATUS[3 - lvl]
            tip = (f'<b>{html.escape(hdls[h].get("name", h))}: {title}, level {lvl}</b><br>{html.escape(b.get("mutation", ""))}'
                   + (f'<code>{html.escape(b["message"].strip())}</code>' if b.get("message", "").strip() else "<br>")
                   + html.escape(b.get("note", "")))
            text = where.get((b.get("stage"), b.get("cites")), "none")
            cells.append(f'<td class="st {status} tipcell" tabindex="0" data-sort="{lvl}" data-tipx="{html.escape(tip)}">'
                         f'<span class="si" aria-label="{label}">{icon}</span>{lvl} <span class="sub">{text}</span></td>')
        body.append(f'<tr data-hdl="{html.escape(h)}"><th scope="row">{html.escape(hdls[h].get("name", h))}</th>'
                    f'{"".join(cells)}<td class="num" data-sort="{total}"><b>{total}</b>/{3 * len(bugs)}</td></tr>')
    head = "".join(f"<th>{t}</th>" for _, t in bugs)
    return (f'<h3 id="diagnostics">Error messages: the same six bugs in each language</h3>'
            f'<p class="section-intro">Each ring implementation with one bug at a time. Level 3: pinpointed and '
            f'explained; 2: located (or only in generated code, or downstream); 1: reported but not located; 0: not '
            f'reported. A cell says where the first report points: the HDL source, the generated Verilog, or neither, '
            f'and "lint" if only Verilator or Yosys on the output caught it. Width mismatches, conflicting assignments '
            f'and (in languages with sequential semantics) loops can be legal by a language\'s design. *For languages '
            f'scoped by indentation, an over-indented statement instead. Hover a cell for the edit and the message. '
            f'Method: <a href="{REPO_URL}diagnostics/SPEC.md">diagnostics/SPEC.md</a>.</p>'
            f'<div class="tablewrap"><table class="matrix sortable diag"><thead><tr><th>HDL</th>{head}<th>Total</th></tr>'
            f'</thead><tbody>{"".join(body)}</tbody></table></div>')


def learning_table(taxonomy, hdls):
    """Learning curve per HDL (toolchains/<hdl>/features.toml [learning]); see features.toml [learning]."""
    def tip(title, items):
        return f"<b>{html.escape(title)}</b><ul>" + "".join(f"<li>{html.escape(str(i))}</li>" for i in items) + "</ul>"
    def triple(base, new, t=""):
        """total (base + new), sorting by the total, with t (HTML) on hover."""
        if base is None and new is None:
            return '<td class="na">–</td>'
        b, n = base or 0, new or 0
        attr = f' tabindex="0" data-tipx="{html.escape(t)}"' if t else ""
        return (f'<td class="num trip{" tipcell" if attr else ""}"{attr} data-sort="{b + n}"><b>{b + n}</b> '
                f'<span class="parts">(<span class="b">{b}</span>+<span class="n">{n}</span>)</span></td>')
    def days(v):
        return f'<td class="num" data-sort="{v}">{v:g}</td>' if isinstance(v, (int, float)) else '<td class="na">–</td>'
    body = []
    for h in sorted(hdls, key=lambda h: hdls[h].get("name", h).lower()):
        L = hdls[h].get("learning")
        if not L or "days_scratch" not in L:
            continue
        base = L.get("base") or "–"
        rel = f' <span class="sub">({html.escape(L["base_relation"])})</span>' if L.get("base_relation") else ""
        note = html.escape(f'<b>{hdls[h].get("name", h)}</b><br>{html.escape(L.get("note", ""))}')
        vo, gr, cc = L.get("vocabulary", {}), L.get("grammar", {}), L.get("concepts", {})
        counting = (f'<b>{html.escape(hdls[h].get("name", h))}: counting</b><br>{html.escape(L["counting"])}'
                    if L.get("counting") else "")
        concepts = "".join(tip(title, cc[k]) for k, title in (("base", "From the base language"), ("new", "New"))
                           if cc.get(k))
        rules = tip("New grammar rules", L.get("grammar_items", [])) if L.get("grammar_items") else ""
        body.append(f'<tr data-hdl="{html.escape(h)}"><th scope="row" class="tipcell" tabindex="0" data-tipx="{note}">'
                    f'{html.escape(hdls[h].get("name", h))}</th><td>{html.escape(base)}{rel}</td>'
                    f'{days(L.get("days_scratch"))}{days(L.get("days_base"))}'
                    f'{triple(vo.get("base"), vo.get("new"), counting)}{triple(gr.get("base"), gr.get("new"), rules + counting)}'
                    f'{triple(len(cc.get("base", [])), len(cc.get("new", [])), concepts)}</tr>')
    if not body:
        return ""
    lt = taxonomy["learning"]
    return (f'<p class="section-intro">{html.escape(lt["scenarios"]["scratch"])}. {html.escape(lt["scenarios"]["base"])}. '
            f'{html.escape(lt["productive"])}. Counts are the <b>total</b> needed for idiomatic hardware design '
            f'(<span class="b">from the base language</span> + <span class="n">new in the HDL</span>). Vocabulary is the '
            f'tokens whose meaning must be learned (keywords, library names, operators, sigils), grammar the rules for '
            f'combining them (counted by rule), concepts the ideas beyond both. Hover a name for the rationale for its '
            f'days, vocabulary for how it was counted, grammar for the new rules, and concepts for their lists. '
            f'Definitions: '
            f'<a href="{REPO_URL}features.toml">features.toml</a> [learning].</p>'
            '<div class="tablewrap"><table class="matrix learning sortable"><thead><tr><th>HDL</th><th>Base language</th>'
            '<th>Days, from scratch</th><th>Days, from base</th><th>Vocabulary</th><th>Grammar</th><th>Concepts</th>'
            f'</tr></thead><tbody>{"".join(body)}</tbody></table></div>'
            '<div class="panel"><div id="chart-learning"></div></div>'
            '<div class="panel"><div id="chart-learning-counts"></div></div>')


def core_listing(lines):
    """A file's core regions as shown in a card (verbatim, with comments), else the whole file. "⋮" marks elided
    code. A region continues the previous one's context (keeping their relative indentation) unless the code between
    them steps out to a shallower indentation; each context is dedented separately."""
    indent = lambda l: len(l) - len(l.lstrip())
    regions, gaps, inside, gap = [], [], False, []
    for line in lines:
        if "END-CORE" in line:
            inside, gap = False, []
        elif "BEGIN-CORE" in line:
            inside = True
            regions.append([])
            gaps.append(gap)
        elif inside:
            regions[-1].append(line)
        else:
            gap.append(line)
    kept = [(g, r) for g, r in zip(gaps, regions) if any(l.strip() for l in r)]
    if not kept:
        return "\n".join(lines).strip("\n")
    out, base = [], 0
    for k, (gap, region) in enumerate(kept):
        low = min(indent(l) for l in region if l.strip())
        new_context = k == 0 or any(l.strip() and indent(l) < low for l in gap)
        if new_context:
            base = low
        if k:
            out.append(" " * (0 if new_context else low - base) + "⋮")
        out += [l[base:] if l.strip() else "" for l in region]
    while out and not out[-1].strip():
        out.pop()
    return "\n".join(out)


def change_versions(design, hdl):
    """A change study's implementation at each step, rebuilt from the base implementation and the recorded step
    patches (designs/<design>/changes/<hdl>/step<k>.patch): [{path: text}] for steps 0 (the base) to the last
    recorded."""
    base = ROOT / "designs" / tomllib.loads((ROOT / "designs" / design / "change.toml").read_text())["base"] / hdl
    names = subprocess.run(["git", "ls-files", "-co", "--exclude-standard", "."], cwd=base, capture_output=True,
                           text=True).stdout.split()
    patches = sorted((ROOT / "designs" / design / "changes" / hdl).glob("step*.patch"), key=lambda f: int(f.stem[4:]))
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        for name in names:
            (work / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(base / name, work / name)
        read = lambda: {str(f.relative_to(work)): f.read_text(errors="replace") for f in work.rglob("*") if f.is_file()}
        versions = [read()]
        for patch in patches:
            subprocess.run(["patch", "-s", "-p1", "-E", "-d", str(work), "-i", str(patch)], check=True)
            versions.append(read())
    return versions


def diff_html(old, new, sources):
    """The core listings (core_listing) of two versions of an implementation's files ({path: text}) as a unified
    diff, in HTML: changed lines marked, unchanged runs elided (⋯), each file named if several changed. Lines are
    compared ignoring whitespace, as the change measures are (METRICS.md "Change studies"), so a re-indented line
    is unchanged (shown as in the new version)."""
    def listings(files):
        files = {n: t.splitlines() for n, t in files.items() if n in sources}
        marked = {n for n, l in files.items() if any("BEGIN-CORE" in x for x in l)}
        return {n: core_listing(l).splitlines() for n, l in files.items() if not marked or n in marked}
    a, b = listings(old), listings(new)
    parts = []
    key = lambda ls: [" ".join(l.split()) for l in ls]
    for name in sorted(set(a) | set(b)):
        old_l, new_l = a.get(name, []), b.get(name, [])
        lines = []
        for group in difflib.SequenceMatcher(None, key(old_l), key(new_l), autojunk=False).get_grouped_opcodes(3):
            lines.append("@@")
            for tag, i1, i2, j1, j2 in group:
                lines += [" " + l for l in new_l[j1:j2]] if tag == "equal" else (
                    ["-" + l for l in old_l[i1:i2]] + ["+" + l for l in new_l[j1:j2]])
        if lines:
            parts.append((name, lines))
    cls = {"+": "dadd", "-": "ddel"}
    out = []
    for name, lines in parts:
        if len(parts) > 1:
            out.append(f'<span class="dfile">── {html.escape(name)} ──</span>')
        for l in lines:
            out.append('<span class="dhunk">⋯</span>' if l.startswith("@@") else
                       f'<span class="{cls[l[0]]}">{html.escape(l)}</span>' if l[:1] in cls else html.escape(l))
    return "\n".join(out) or "(No change to the core.)"


def code_heading(design, results):
    """The heading of a design's code cards."""
    if change_steps(design):
        return "Changes, side by side"
    return f'{"Core logic" if any(r["code"].get("core") for r in results) else "Code"}, side by side'


def code_intro(design, results):
    """What a design's code cards show (see code_gallery)."""
    if change_steps(design):
        base = tomllib.loads((ROOT / "designs" / design / "change.toml").read_text())["base"]
        return (f"Each implementation's changes to its core: all steps together, from its "
                f"{html.escape(design_intro(base)[0])} implementation, or one step at a time (Show), with added and removed lines marked and lines "
                "compared ignoring whitespace, as the change measures are (see methodology); the badge counts the "
                "view's tokens and hunks. Show also offers the finished core (Source) and the Verilog generated "
                "from it.")
    if any(r["code"].get("core") for r in results):
        return ("The marked core of each implementation (see methodology), or the Verilog generated from it "
                "(Show).")
    return "Each implementation, whole, or the Verilog generated from it (Show)."


def code_gallery(design, results, hdls):
    """Cards of each implementation's core code, with controls to choose, arrange and size them (variants start
    hidden); for a change study, also each step's diff and all steps' together. See SCRIPT for the behavior."""
    steps = change_steps(design)
    size = lambda r: r["code"].get("core") or r["code"]["total"]  # (The whole file, where nothing is marked core.)
    ordered = sorted(results, key=lambda r: ("@" in r["hdl"], size(r).get("tokens") or 1e9))
    cards = []
    for r in ordered:
        src = ROOT / "designs" / design / r["hdl"]
        parts = []
        files = [(src / rel).read_text().splitlines() for rel in r.get("sources", [])]
        marked = [f for f in files if any("BEGIN-CORE" in l for l in f)]
        for lines in marked or files:  # (The core regions; whole files only where nothing is marked core.)
            parts.append(core_listing(lines))
        stats = lambda m: html.escape(f'{m.get("tokens", "–")} tokens · {m.get("lines", "–")} lines')
        name = html.escape(display(r["hdl"], hdls))
        impl = html.escape(r["hdl"])
        variant = "@" in r["hdl"]
        modes, badges = "", ""
        log = ROOT / "designs" / design / "changes" / r["hdl"] / "log.json"
        if steps and log.exists():
            versions = change_versions(design, r["hdl"])
            current = {rel: (src / rel).read_text() for rel in r.get("sources", [])}
            core = {e["step"]: e["change"]["core"] for e in json.loads(log.read_text()) if e.get("change")}
            mstats = lambda cs: html.escape(f'+{sum(c["tokens_added"] for c in cs)} / '
                                            f'−{sum(c["tokens_removed"] for c in cs)} tokens · '
                                            f'{sum(c["hunks"] for c in cs)} hunks')
            for mode, old, new, cs in [("all", versions[0], current, list(core.values()))] + [
                    (f"step{k}", versions[k - 1], versions[k], [core[k]]) for k in range(1, len(versions)) if k in core]:
                modes += f'<template data-mode="{mode}">{diff_html(old, new, set(r.get("sources", [])))}</template>'
                badges += f' data-{mode}="{mstats(cs)}"'
        cards.append(
            f'<article class="card" data-impl="{impl}">'
            f'<header draggable="true" title="Drag to move"><span class="grip" aria-hidden="true">⠿</span><a href="{REPO_URL}designs/{design}/{impl}/">{name}</a>'
            f'<span class="badge" data-source="{stats(size(r))}" data-generated="{stats(r.get("generated") or {})}"{badges}>'
            f'{stats(size(r))}</span>'
            f'<span class="cardbtns"><button type="button" data-hide aria-label="Hide {name}">✕</button></span></header>'
            f'<pre><code>{html.escape(chr(10).join(parts))}</code></pre>{modes}</article>')
    changes = ('<option value="all">Changes: all steps</option>'
               + "".join(f'<option value="step{k}">Step {k}: {html.escape(st["name"])}</option>'
                         for k, st in enumerate(steps, 1))) if steps else ""
    tools = ('<div class="gtools"><div class="gbtns"><select data-add aria-label="Add a model"></select>'
             f'<label>Show <select data-show>{changes}<option value="source">Source</option>'
             '<option value="generated">Generated Verilog</option></select></label>'
             '<label>Columns <select data-cols><option value="">Auto</option>'
             '<option>1</option><option>2</option><option>3</option><option>4</option></select></label>'
             '<button type="button" data-reset>Reset order</button></div></div>')
    return tools + (f'<div class="gallery" data-design="{html.escape(design)}"{" data-change" if steps else ""}>'
                    f'{"".join(cards)}</div>')


VARIANT_ORDER = ["", "generic", "low-power"]  # Then any others, alphabetically.


def selection_bar(records, designs_of):
    """The model selection, shared by every section: a summary bar, and a grid of languages by model type with
    row, column and individual selectors (each model's designs in data-designs: those the current design lacks are
    dimmed)."""
    langs = sorted({r["hdl"]: r for r in records if not r["variant"]}.values(), key=lambda r: r["name"].lower())
    variants = VARIANT_ORDER + sorted({r["variant"] for r in records} - set(VARIANT_ORDER))
    by = {(r["hdl"], r["variant"]): r for r in records}
    label = lambda v: (v or "base").capitalize()
    head = "".join(f'<th scope="col"><button type="button" data-col="{html.escape(v)}" title="Select or clear the column">'
                   f'{html.escape(label(v))}</button></th>' for v in variants)
    rows = []
    for lang in langs:
        cells = "".join(
            f'<td><input type="checkbox" value="{html.escape(m["impl"])}" aria-label="{html.escape(m["name"])}" '
            f'data-designs="{" ".join(designs_of[m["impl"]])}"></td>'
            if (m := by.get((lang["hdl"], v))) else '<td class="none">·</td>' for v in variants)
        rows.append(f'<tr><th scope="row"><button type="button" data-row="{html.escape(lang["hdl"])}" '
                    f'title="Select or clear the row">{html.escape(lang["name"])}</button></th>{cells}</tr>')
    grid = (f'<table class="selgrid"><thead><tr><th><button type="button" data-sel="all">All</button> '
            f'<button type="button" data-sel="none">None</button></th>{head}</tr></thead><tbody>{"".join(rows)}</tbody>'
            '</table>')
    return ('<div class="selbar"><div class="selrow"><b>Selected models:</b> <span id="selsummary"></span>'
            '<label><input type="checkbox" data-selonly> Selected only</label>'
            '<button type="button" data-choose aria-expanded="false">Choose models ▾</button>'
            '<button type="button" data-sel="none">Clear</button></div>'
            '<div class="selpanel" hidden><p class="selhelp">Click a language or model type to select or clear its '
            'row or column; check cells for individual models.</p>' + grid +
            '<p><button type="button" data-done>Done</button></p></div></div>')


TABLE_COLS = [("name", "Implementation"), ("core_tokens", "Core tokens"), ("core_chars", "Core chars"),
              ("total_tokens", "Total tokens"),
              ("core_lines", "Core lines"), ("build_s", "Build (s)"), ("sim", "Sim"), ("gate_sim", "Gate sim"), ("gen_lines", "Gen. lines"),
              ("gen_chars", "Gen. chars"),
              ("gen_dialect", "Gen. dialect"), ("gen_source_mapping", "Source mapping"),
              ("names_preserved_pct", "Names kept (%)"), ("gen_lint_warnings", "Lint warnings"),
              ("rtl_cells_raw", "Gen. cells"), ("rtl_cells_opt", "Gen. cells (opt.)"), ("sky130_cells", "sky130 cells"),
              ("sky130_area_um2", "Area (µm²)"), ("flops", "Flops"), ("ice40_luts", "iCE40 LUTs"),
              ("critical_path_ns", "Crit. path (ns)"), ("logic_depth", "Logic depth"),
              ("reset_bits", "Reset flops"), ("enable_bits", "Enable flops"), ("bench_cycles", "Bench cycles"), ("tx_gap", "TX gap (cycles)"), ("rx_latency", "RX latency (cycles)"),
              ("power_mw", "Power (mW)"), ("clock_gates", "Clock gates"),
              ("power_cg_mw", "Power, tool-gated (mW)"), ("version", "Version")]


# Stoplight ratings for results-table cells: column -> function(value, column values, baseline value) -> 0 (good)
# .. 3 (critical), or None. Ratios are to the column's best value, or (hardware) to SystemVerilog's.
def _ratio(limits):
    return lambda v, col, base: next((i for i, l in enumerate(limits) if v <= l * min(col)), 3) if min(col) > 0 else None
def _vs_base(limits):
    return lambda v, col, base: next((i for i, l in enumerate(limits) if v <= l * base), 3) if base else None
def _levels(limits, higher_better=False):
    return lambda v, col, base: next((i for i, l in enumerate(limits) if (v >= l if higher_better else v <= l)), 3)
HARDWARE = _vs_base([1.02, 1.2, 1.5])
RATINGS = {
    "core_tokens": _ratio([1.5, 2, 3]), "core_chars": _ratio([1.5, 2, 3]), "total_tokens": _ratio([1.5, 2, 3]), "core_lines": _ratio([1.5, 2, 3]), "build_s": _levels([0.5, 2, 5]),
    "sim": lambda v, col, base: 0 if v == "PASS" else 3, "gate_sim": lambda v, col, base: 0 if v == "PASS" else 3, "gen_lines": _ratio([2, 5, 20]), "gen_chars": _ratio([2, 5, 20]),
    "gen_source_mapping": lambda v, col, base: 0, "names_preserved_pct": _levels([90, 70, 40], higher_better=True),
    "gen_lint_warnings": _levels([0, 5, 30]), "rtl_cells_raw": _ratio([1.3, 1.8, 2.5]),
    "rtl_cells_opt": _ratio([1.3, 1.8, 2.5]), "sky130_cells": HARDWARE, "sky130_area_um2": HARDWARE,
    "flops": HARDWARE, "ice40_luts": HARDWARE, "critical_path_ns": HARDWARE, "power_mw": HARDWARE,
    "bench_cycles": HARDWARE, "logic_depth": HARDWARE, "power_cg_mw": lambda v, col, base: _vs_base([1.02, 1.2, 1.5])(v, col, POWER_BASE[0]),
}
POWER_BASE = [None]  # SystemVerilog's (ungated) power; tool-gated power is rated against it. Set by results_table.
STATUS = [("good", "✓", "Good"), ("warning", "!", "Fair"), ("serious", "▲", "Poor"), ("critical", "✕", "Bad")]


def results_table(design, records):
    # Columns with data for this design (e.g. not testbench measurements another design's testbench makes).
    TABLE = [(k, h) for k, h in TABLE_COLS if k == "gen_source_mapping" or any(r.get(k) is not None for r in records)]
    head = "".join(f'<th scope="col" data-col="{i}">{html.escape(h)}</th>' for i, (_, h) in enumerate(TABLE))
    base = next((r for r in records if r["impl"] == "systemverilog"), {})
    POWER_BASE[0] = base.get("power_mw")
    cols = {k: [r[k] for r in records if isinstance(r.get(k), (int, float))] for k, _ in TABLE}

    def cell(k, v):
        if v is None and k == "gen_source_mapping":
            return '<td class="st critical" title="Bad"><span class="si" aria-label="Bad">✕</span>none</td>'
        if v is None:
            return '<td class="na">–</td>'
        text = f"{v:g}" if isinstance(v, float) else html.escape(str(v))
        rate = RATINGS.get(k)
        level = rate(v, cols[k], base.get(k)) if rate and (cols[k] or not isinstance(v, (int, float))) else None
        cls = "num" if isinstance(v, (int, float)) else ""
        if level is None:
            return f'<td class="{cls}">{text}</td>'
        status, icon, label = STATUS[level]
        return (f'<td class="{cls} st {status}" title="{label}" data-sort="{v}"><span class="si" aria-label="{label}">'
                f'{icon}</span>{text}</td>')
    body = "".join(f'<tr data-impl="{html.escape(r["impl"])}" draggable="true">'
                   + "".join(cell(k, r.get(k)) for k, _ in TABLE) + "</tr>" for r in records)
    legend = ('<p class="stlegend">Shading rates each value against the column\'s best (code, generated Verilog) or '
              'SystemVerilog\'s (hardware): ' + " ".join(f'<span class="st {s}"><span class="si">{i}</span>{l}</span>'
                                                         for s, i, l in STATUS) +
              '. Thresholds are in <code>flow/report.py</code> (RATINGS). Click rows to select models; drag rows to '
              'reorder; click a heading to sort.</p>')
    return (legend + f'<div class="tablewrap"><table class="results sortable" data-design="{html.escape(design)}"><thead><tr>{head}</tr></thead>'
            f'<tbody>{body}</tbody></table></div>')


def css():
    def vars_(t):
        return "".join(f"--{k}: {v};" for k, v in t.items() if isinstance(v, str)) + "".join(
            f"--ord{i}: {c}; --ordink{i}: {t['ordinal_ink'][i]};" for i, c in enumerate(t["ordinal"]))
    return (f":root {{ color-scheme: light; {vars_(THEMES['light'])} }}"
            f"@media (prefers-color-scheme: dark) {{ :root:where(:not([data-theme=light])) {{ color-scheme: dark; {vars_(THEMES['dark'])} }} }}"
            f":root[data-theme=dark] {{ color-scheme: dark; {vars_(THEMES['dark'])} }}" + STATIC_CSS)


STATIC_CSS = """
* { box-sizing: border-box; }
body { margin: 0; background: var(--page); color: var(--primary); font: 15px/1.55 system-ui, -apple-system, "Segoe UI", sans-serif; }
header.top, main { max-width: 1180px; margin: 0 auto; padding: 0 24px; }
header.top { padding-top: 36px; }
h1 { font-size: 30px; margin: 0 0 6px; font-weight: 650; }
h2 { font-size: 21px; margin: 44px 0 6px; font-weight: 620; }
h3 { font-size: 16px; }
p.lede { color: var(--secondary); max-width: 820px; margin: 4px 0 0; }
nav { margin: 18px 0 0; display: flex; gap: 18px; flex-wrap: wrap; font-size: 14px; }
a { color: var(--series1); }
nav a { color: var(--secondary); text-decoration: none; } nav a:hover { color: var(--primary); }
.kpis { display: flex; gap: 12px; flex-wrap: wrap; margin: 24px 0 0; }
.kpi { background: var(--surface); border: 1px solid var(--border); border-radius: 10px; padding: 12px 16px; min-width: 150px; }
.kpi .v { font-size: 26px; font-weight: 620; } .kpi .l { color: var(--secondary); font-size: 13px; }
.section-intro { color: var(--secondary); max-width: 860px; }
.panel { background: var(--surface); border: 1px solid var(--border); border-radius: 12px; padding: 12px; margin: 14px 0; overflow-x: auto; }
.charts { display: grid; grid-template-columns: repeat(auto-fit, minmax(560px, 1fr)); gap: 14px; }
.charts .panel { margin: 0; }
.tablewrap { overflow-x: auto; background: var(--surface); border: 1px solid var(--border); border-radius: 12px; margin: 14px 0; }
table { border-collapse: collapse; font-size: 13px; width: 100%; }
th, td { padding: 6px 10px; text-align: left; border-bottom: 1px solid var(--grid); white-space: nowrap; }
thead th { color: var(--secondary); font-weight: 560; position: sticky; top: 0; background: var(--surface); }
td.num { text-align: right; font-variant-numeric: tabular-nums; } td.na { color: var(--muted); text-align: center; }
table.sortable th { cursor: pointer; } table.sortable th:hover { color: var(--primary); }
table.matrix th[scope=row] { font-weight: 560; } .hdl { display: block; } .sub { display: block; color: var(--muted); font-size: 12px; font-weight: 400; }
table.matrix thead th { white-space: normal; min-width: 92px; vertical-align: bottom; }
table.eco thead th { min-width: 62px; } table.eco td.lvl { min-width: 52px; }
td.lvl { text-align: center; font-weight: 620; font-variant-numeric: tabular-nums; border: 2px solid var(--surface); border-radius: 6px; cursor: help; min-width: 64px; }
td.lvl .of { font-weight: 400; opacity: .75; font-size: 11px; }
td.s0 { background: var(--ord0); color: var(--ordink0); } td.s1 { background: var(--ord1); color: var(--ordink1); }
td.s2 { background: var(--ord2); color: var(--ordink2); } td.s3 { background: var(--ord3); color: var(--ordink3); }
td.lvl:focus { outline: 2px solid var(--primary); }
#tip { position: absolute; z-index: 10; max-width: min(640px, calc(100vw - 24px)); max-height: 70vh; overflow-y: auto; background: var(--surface); color: var(--primary); border: 1px solid var(--border);
       box-shadow: 0 6px 24px rgba(0,0,0,.18); border-radius: 10px; padding: 10px 12px; font-size: 13px; display: none; white-space: normal; }
#tip ul { margin: 4px 0; padding-left: 18px; }
td.trip .b { color: var(--secondary); } td.trip .n { color: var(--primary); } td.trip .parts { font-size: 12px; }
.stlegend .b, .section-intro .b { color: var(--secondary); } .section-intro .n { color: var(--primary); } .tipcell { cursor: help; }
#tip code { display: block; margin: 6px 0; padding: 4px 6px; background: var(--page); border-radius: 6px; font-size: 12px; white-space: pre-wrap; }
details { margin: 10px 0; } summary { cursor: pointer; color: var(--secondary); }
.flegends { display: grid; grid-template-columns: repeat(auto-fit, minmax(270px, 1fr)); gap: 10px 24px; }
.flegend h4 { margin: 12px 0 2px; } .flegend .q { color: var(--secondary); margin: 0; font-size: 13px; } .flegend ol { margin: 4px 0; padding-left: 22px; font-size: 13px; }
dl.paradigms { display: grid; grid-template-columns: max-content 1fr; gap: 4px 14px; font-size: 13px; } dl.paradigms dt { font-weight: 600; }
.gallery { display: grid; grid-template-columns: repeat(auto-fill, minmax(520px, 1fr)); gap: 12px; }
.card[hidden] { display: none; }
.card { background: var(--surface); border: 1px solid var(--border); border-radius: 12px; overflow: hidden; display: flex; flex-direction: column; }
.card header { display: flex; justify-content: space-between; gap: 8px; padding: 8px 12px; border-bottom: 1px solid var(--grid); font-weight: 600; }
.card header a { color: var(--primary); text-decoration: none; } .badge { color: var(--muted); font-weight: 400; font-size: 12px; }
.dadd { display: inline-block; min-width: 100%; background: color-mix(in srgb, var(--series3) 18%, transparent); }
.ddel { display: inline-block; min-width: 100%; background: color-mix(in srgb, #e34948 18%, transparent); }
.dhunk, .dfile { color: var(--muted); }
.card pre { margin: 0; padding: 10px 12px; overflow: auto; font-size: 11.5px; line-height: 1.45; max-height: 420px; }
.designtabs { display: flex; gap: 6px; border-bottom: 1px solid var(--border); margin: 10px 0; }
.designtabs button { font: inherit; background: none; border: 0; border-bottom: 3px solid transparent; padding: 6px 12px; cursor: pointer; color: var(--secondary); }
.designtabs button[aria-selected=true] { color: var(--primary); border-bottom-color: var(--series1); font-weight: 600; }
h3 { margin: 30px 0 4px; }
.prose { max-width: 900px; } .prose table { width: auto; } .prose code { font-size: 13px; }
.theme { position: absolute; top: 16px; right: 24px; background: var(--surface); color: var(--secondary); border: 1px solid var(--border); border-radius: 8px; padding: 4px 10px; cursor: pointer; }
.gtools { display: flex; flex-direction: column; gap: 8px; margin: 10px 0; }
.chips { display: flex; flex-wrap: wrap; gap: 6px; }
.chip { display: inline-flex; gap: 4px; align-items: center; font-size: 12.5px; padding: 3px 9px; border: 1px solid var(--border); border-radius: 999px; background: var(--surface); cursor: pointer; }
.chip.variant { border-style: dashed; } .chip:has(input:checked) { border-color: var(--series1); }
.gbtns { display: flex; gap: 8px; flex-wrap: wrap; align-items: center; font-size: 13px; color: var(--secondary); }
.gbtns button, .gbtns select, .cardbtns button, .stlegend label { font: inherit; background: var(--surface); color: var(--secondary); border: 1px solid var(--border); border-radius: 6px; padding: 2px 8px; cursor: pointer; }
.card header { align-items: center; cursor: grab; } .card header a { flex: 1; } .grip { color: var(--muted); }
.cardbtns { display: inline-flex; gap: 2px; } .cardbtns button { padding: 0 5px; font-size: 11px; }
.card.dragging { opacity: .4; } .card.dropbefore { box-shadow: -3px 0 0 var(--series1); }
.card.dropafter { box-shadow: 3px 0 0 var(--series1); }
.gallery.arranging .card pre { display: none; }
table.diag td.st { white-space: nowrap; } table.diag td .sub { display: inline; margin-left: 4px; }
td.st { --c: var(--muted); background: color-mix(in srgb, var(--c) 20%, var(--surface)); }
.st.good { --c: #0ca30c; } .st.warning { --c: #fab219; } .st.serious { --c: #ec835a; } .st.critical { --c: #d03b3b; }
.si { color: var(--c); font-weight: 700; margin-right: 5px; font-size: 11px; }
.stlegend { color: var(--secondary); font-size: 13px; } .stlegend .st { margin: 0 6px; }
.designbar { position: sticky; top: 0; z-index: 8; background: var(--page); border-bottom: 1px solid var(--border); }
.designbar .designtabs { margin: 0; border-bottom: 0; }
.selbar { padding: 4px 0 6px; font-size: 13px; }
.selrow { max-width: 1180px; margin: 0 auto; display: flex; gap: 10px; align-items: center; flex-wrap: wrap; color: var(--secondary); }
.selrow b { color: var(--primary); font-weight: 600; } #selsummary { flex: 1; min-width: 200px; }
.selrow button { font: inherit; background: var(--surface); color: var(--secondary); border: 1px solid var(--border); border-radius: 6px; padding: 2px 9px; cursor: pointer; }
.selpanel { max-width: 1180px; margin: 6px auto 2px; max-height: 70vh; overflow: auto; }
.selhelp { margin: 4px 0 8px; color: var(--secondary); }
table.selgrid { width: auto; font-size: 13px; } table.selgrid th, table.selgrid td { padding: 2px 8px; text-align: center; border-bottom: 1px solid var(--grid); }
table.selgrid th[scope=row] { text-align: left; }
table.selgrid button { font: inherit; background: none; border: 0; color: var(--series1); cursor: pointer; padding: 2px 4px; }
table.selgrid thead th { position: static; } td.none { color: var(--muted); } td.absent { opacity: .35; }
.selrow label { display: inline-flex; gap: 4px; align-items: center; }
[data-done] { font: inherit; background: var(--series1); color: var(--surface); border: 0; border-radius: 6px; padding: 4px 14px; cursor: pointer; }
table.hassel tr[data-impl]:not(.sel), table.hassel tr[data-hdl]:not(.sel) { opacity: .45; }
tr.sel td, tr.sel th { box-shadow: inset 0 2px 0 var(--series1), inset 0 -2px 0 var(--series1); }
tr.sel td:first-child, tr.sel th:first-child { font-weight: 700; box-shadow: inset 3px 0 0 var(--series1), inset 0 2px 0 var(--series1), inset 0 -2px 0 var(--series1); }
table.results tbody tr { cursor: pointer; } tr.dragging { opacity: .4; } tr.dropbefore td { box-shadow: inset 0 3px 0 var(--series1); }
tr.dropafter td { box-shadow: inset 0 -3px 0 var(--series1); }
footer { color: var(--muted); font-size: 13px; padding: 40px 24px; text-align: center; }
"""

SCRIPT = """
// Charts: per chart, a spec per theme, and for a design's charts, the design whose records (DATA, held once per
// design) its data names.
const SPECS = __SPECS__;
const DATA = __DATA__;
const GEN = __GEN__;  // {design: {impl: gzipped, base64-encoded generated Verilog}}
const withData = (spec, design) => design ? {...spec, data: {values: DATA[design]}} : spec;
const IMPLS = __IMPLS__;  // {impl, name, hdl, variant, base_name} per implementation.
// The model selection, shared by every section and remembered in this browser.
const SKEY = 'a2a-selection';
// (By default, the base implementations, and only those shown: variants are a selection away.)
let sel = IMPLS.filter(m => !m.variant).map(m => m.impl);
try { const s = JSON.parse(localStorage.getItem(SKEY)); if (s) sel = s.filter(id => IMPLS.some(m => m.impl === id)); } catch (e) {}
const views = [];
const selected = () => IMPLS.filter(m => sel.includes(m.impl));
const OKEY = 'a2a-selonly', selOnly = () => document.querySelector('[data-selonly]').checked;
document.querySelector('[data-selonly]').checked = localStorage.getItem(OKEY) !== 'false';
const selectable = v => { try { v.signal('sel'); return true; } catch (e) { return false; } };  // (Charts not about HDLs have no selection.)
const signals = v => selectable(v) && v.signal('sel', sel).signal('selonly', selOnly()).signal('selnames', selected().map(m => m.name))
  .signal('selbases', [...new Set(selected().filter(m => ['', 'generic'].includes(m.variant)).map(m => m.base_name))])
  .runAsync();
const theme = () => document.documentElement.dataset.theme ||
  (matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light');
// Chart selections (bound parameters, e.g. the size measure), shared by every chart that has them and remembered in
// this browser, so they hold across designs, theme changes and visits.
const PKEY = 'a2a-chart-params', SHARED = ['unit', 'sortby', 'feature'];
let params = {};
try { params = JSON.parse(localStorage.getItem(PKEY)) || {}; } catch (e) {}
const has = (v, n) => { try { v.signal(n); return true; } catch (e) { return false; } };
function share(v) {
  for (const n of SHARED.filter(n => has(v, n))) {
    if (n in params) v.signal(n, params[n]);
    v.addSignalListener(n, (_, value) => {
      if (params[n] === value) return;
      params[n] = value; localStorage.setItem(PKEY, JSON.stringify(params));
      views.forEach(o => { if (o !== v && has(o, n) && o.signal(n) !== value) o.signal(n, value).runAsync(); });
    });
  }
  v.runAsync();
}
function render() {
  const t = theme();
  views.length = 0;
  for (const [id, specs] of Object.entries(SPECS))
    vegaEmbed('#chart-' + id, withData(specs[t], specs.design), {actions: {export: true, source: false, compiled: false, editor: true},
                                         renderer: 'svg'})
      .then(r => { views.push(r.view); share(r.view); signals(r.view); });
}
function applySel() {
  localStorage.setItem(SKEY, JSON.stringify(sel));
  localStorage.setItem(OKEY, selOnly());
  const on = sel.length > 0, hdls = new Set(selected().map(m => m.hdl)), only = selOnly() && on;
  document.querySelectorAll('.selgrid input').forEach(i => i.checked = sel.includes(i.value));
  const names = selected().map(m => m.name).sort();
  document.getElementById('selsummary').textContent = !on ? 'none (showing all)' :
    names.length > 6 ? `${names.length}: ${names.slice(0, 5).join(', ')}, …` : names.join(', ');
  document.getElementById('selsummary').title = names.join(', ');
  document.querySelectorAll('tr[data-impl]').forEach(r => r.classList.toggle('sel', sel.includes(r.dataset.impl)));
  document.querySelectorAll('tr[data-hdl]').forEach(r => r.classList.toggle('sel', hdls.has(r.dataset.hdl)));
  document.querySelectorAll('table.results, table.matrix').forEach(t => t.classList.toggle('hassel', on));
  document.querySelectorAll('table.results tr[data-impl]').forEach(r => r.hidden = only && !sel.includes(r.dataset.impl));
  document.querySelectorAll('table.learning tr[data-hdl]').forEach(r => r.hidden = only && !hdls.has(r.dataset.hdl));
  document.querySelectorAll('table.matrix tr[data-hdl]').forEach(r => r.hidden = only && !hdls.has(r.dataset.hdl));
  gallerySync();
  views.forEach(signals);
}
const toggle = id => { sel = sel.includes(id) ? sel.filter(x => x !== id) : [...sel, id]; applySel(); };
document.querySelectorAll('.selgrid input').forEach(i => i.addEventListener('change', () => toggle(i.value)));
// Row/column selectors: select the whole row/column, or clear it if it's all selected already.
const group = ids => { const all = ids.every(id => sel.includes(id));
  sel = all ? sel.filter(id => !ids.includes(id)) : [...sel, ...ids.filter(id => !sel.includes(id))]; applySel(); };
document.querySelectorAll('[data-row]').forEach(b => b.addEventListener('click', () =>
  group(IMPLS.filter(m => m.hdl === b.dataset.row).map(m => m.impl))));
document.querySelectorAll('[data-col]').forEach(b => b.addEventListener('click', () =>
  group(IMPLS.filter(m => m.variant === b.dataset.col).map(m => m.impl))));
document.querySelectorAll('[data-sel]').forEach(b => b.addEventListener('click', () => {
  sel = b.dataset.sel === 'all' ? IMPLS.map(m => m.impl) : []; applySel(); }));
const panel = document.querySelector('.selpanel'), chooser = document.querySelector('[data-choose]');
const openPanel = open => { panel.hidden = !open; chooser.setAttribute('aria-expanded', open);
  chooser.textContent = open ? 'Done ▴' : 'Choose models ▾'; };
chooser.addEventListener('click', () => openPanel(panel.hidden));
document.querySelector('[data-done]').addEventListener('click', () => openPanel(false));
document.addEventListener('keydown', e => { if (e.key === 'Escape') openPanel(false); });
document.addEventListener('click', e => { if (!panel.hidden && !e.target.closest('.selbar')) openPanel(false); });
document.querySelector('[data-selonly]').addEventListener('change', applySel);
document.querySelector('.theme').addEventListener('click', () => {
  document.documentElement.dataset.theme = theme() === 'dark' ? 'light' : 'dark'; render(); });
matchMedia('(prefers-color-scheme: dark)').addEventListener('change', render);
render();
// Drag to reorder the children of container (cards, side by side, or table rows, stacked); onDone saves. The dragged
// item goes before or after the one under the pointer, by which half of it the pointer is in.
function reorderable(container, sel, onDone, horizontal) {
  let dragged = null;
  const after = (e, c) => { const r = c.getBoundingClientRect();
    return horizontal ? e.clientX > r.left + r.width / 2 : e.clientY > r.top + r.height / 2; };
  const clear = () => container.querySelectorAll('.dropbefore, .dropafter')
    .forEach(x => x.classList.remove('dropbefore', 'dropafter'));
  container.addEventListener('dragstart', e => { dragged = e.target.closest(sel); dragged?.classList.add('dragging'); });
  container.addEventListener('dragend', () => { dragged?.classList.remove('dragging'); clear(); dragged = null; onDone(); });
  container.addEventListener('dragover', e => { const c = e.target.closest(sel); if (!dragged || !c || c === dragged) return;
    e.preventDefault(); clear(); c.classList.add(after(e, c) ? 'dropafter' : 'dropbefore'); });
  container.addEventListener('drop', e => { const c = e.target.closest(sel); if (!dragged || !c || c === dragged) return;
    e.preventDefault(); after(e, c) ? c.after(dragged) : c.before(dragged); });
}
// Code galleries (one per design): show the selected models (or, with none selected, the base implementations);
// drag a card by its header to arrange.
const shownIds = () => sel.length ? sel : IMPLS.filter(m => !m.variant).map(m => m.impl);
const galleries = [...document.querySelectorAll('.gallery')], CKEY = 'a2a-gallery-cols', SHKEY = 'a2a-gallery-show';
const adders = [];  // (Each gallery's "Add" menu, refreshed with the selection.)
function gallerySync() { const ids = shownIds();
  galleries.forEach(g => [...g.children].forEach(c => c.hidden = !ids.includes(c.dataset.impl)));
  adders.forEach(f => f()); }
galleries.forEach(gallery => {
  const tools = gallery.previousElementSibling, colsSel = tools.querySelector('[data-cols]');
  const GKEY = 'a2a-gallery-' + gallery.dataset.design, cards = () => [...gallery.children];
  const cols = n => { gallery.style.gridTemplateColumns = n ? `repeat(${n}, minmax(0, 1fr))` : ''; colsSel.value = n; };
  const save = () => localStorage.setItem(GKEY, JSON.stringify({order: cards().map(c => c.dataset.impl)}));
  // While a card is dragged, every card shrinks to its header, so any position is in reach (the dragged card's
  // header staying under the pointer); they expand again on the drop, with the moved card in view.
  const keepAt = (c, f) => { const top = c.getBoundingClientRect().top; f(); scrollBy(0, c.getBoundingClientRect().top - top); };
  gallery.addEventListener('dragstart', e => { const c = e.target.closest('.card');
    if (c) setTimeout(() => keepAt(c, () => gallery.classList.add('arranging'))); });
  gallery.addEventListener('dragend', e => { const c = e.target.closest('.card');
    gallery.classList.remove('arranging'); c?.scrollIntoView({block: 'nearest'}); });
  const initialOrder = cards().map(c => c.dataset.impl);
  try { const st = JSON.parse(localStorage.getItem(GKEY));
    st.order.forEach(id => { const c = gallery.querySelector(`[data-impl="${id}"]`); if (c) gallery.appendChild(c); });
  } catch (e) {}
  cols(localStorage.getItem(CKEY) || '');
  colsSel.addEventListener('change', e => { localStorage.setItem(CKEY, e.target.value);  // (Every design's gallery.)
    document.querySelectorAll('[data-cols]').forEach(s => s.dispatchEvent(new Event('sync'))); });
  colsSel.addEventListener('sync', () => cols(localStorage.getItem(CKEY) || ''));
  // Show each card's source, or the Verilog generated from it (decompressed on first use; every design's gallery).
  const showSel = tools.querySelector('[data-show]'), source = new Map(cards().map(c => [c, c.querySelector('code').textContent]));
  const generated = async c => {
    if (!c.dataset.gen) {
      const b64 = (GEN[gallery.dataset.design] || {})[c.dataset.impl];
      c.dataset.gen = !b64 ? '(No generated Verilog recorded.)' : await new Response(new Blob([Uint8Array.from(atob(b64),
        ch => ch.charCodeAt(0))]).stream().pipeThrough(new DecompressionStream('gzip'))).text();
    }
    return c.dataset.gen;
  };
  // (A change study's gallery also shows diffs, from each card's templates, and keeps its own choice: MKEY.)
  const MKEY = SHKEY + ('change' in gallery.dataset ? '-change' : ''), MDEF = 'change' in gallery.dataset ? 'all' : 'source';
  const show = async mode => { showSel.value = mode;
    for (const c of cards()) { const t = c.querySelector(`template[data-mode="${mode}"]`), code = c.querySelector('code');
      if (t) code.innerHTML = t.innerHTML; else code.textContent = mode === 'generated' ? await generated(c) : source.get(c);
      const badge = c.querySelector('.badge'); badge.textContent = badge.dataset[mode]; } };
  show(localStorage.getItem(MKEY) || MDEF);
  showSel.addEventListener('change', e => { localStorage.setItem(MKEY, e.target.value);
    document.querySelectorAll('[data-show]').forEach(s => s.dispatchEvent(new Event('sync'))); });
  showSel.addEventListener('sync', () => show(localStorage.getItem(MKEY) || MDEF));
  // Add a card (a model of this design not shown: one closed, or a variant), which selects it everywhere.
  const addSel = tools.querySelector('[data-add]');
  adders.push(() => { const ids = shownIds(), off = cards().filter(c => !ids.includes(c.dataset.impl));
    addSel.innerHTML = `<option value="">${off.length ? 'Add…' : '(all shown)'}</option>` + off.map(c =>
      `<option value="${c.dataset.impl}">${c.querySelector('header a').textContent}</option>`).join('');
    addSel.disabled = !off.length; });
  addSel.addEventListener('change', e => { if (e.target.value) { sel = [...shownIds(), e.target.value]; applySel(); } });
  tools.querySelector('[data-reset]').addEventListener('click', () => { localStorage.removeItem(GKEY);
    initialOrder.forEach(id => gallery.appendChild(gallery.querySelector(`[data-impl="${id}"]`))); });
  gallery.addEventListener('click', e => { if (!e.target.closest('[data-hide]')) return;
    const id = e.target.closest('.card').dataset.impl; sel = shownIds().filter(x => x !== id); applySel(); });
  reorderable(gallery, '.card', save, true);
});
// Results tables (one per design): click a row to select its model; drag rows to reorder (remembered).
const rowsKey = table => 'a2a-rows-' + table.dataset.design;
document.querySelectorAll('table.results').forEach(table => {
  const tbody = table.tBodies[0];
  try { JSON.parse(localStorage.getItem(rowsKey(table))).forEach(id => {
    const r = tbody.querySelector(`tr[data-impl="${id}"]`); if (r) tbody.appendChild(r); }); } catch (e) {}
  tbody.addEventListener('click', e => { const r = e.target.closest('tr[data-impl]'); if (r && !e.target.closest('a')) toggle(r.dataset.impl); });
  reorderable(tbody, 'tr', () => localStorage.setItem(rowsKey(table), JSON.stringify([...tbody.rows].map(r => r.dataset.impl))));
});
// Design tabs.
const tabs = [...document.querySelectorAll('[data-tab]')], DKEY = 'a2a-design';
function showDesign(d) {
  tabs.forEach(t => t.setAttribute('aria-selected', t.dataset.tab === d));
  document.querySelectorAll('section.design').forEach(s => s.hidden = s.dataset.design !== d);
  document.querySelectorAll('.selgrid input').forEach(i => { const absent = !i.dataset.designs.split(' ').includes(d);
    i.parentElement.classList.toggle('absent', absent); i.title = absent ? 'Not in this design' : ''; });
  localStorage.setItem(DKEY, d); views.forEach(v => v.resize().runAsync()); }
tabs.forEach(t => t.addEventListener('click', () => showDesign(t.dataset.tab)));
if (tabs.length) showDesign(tabs.some(t => t.dataset.tab === localStorage.getItem(DKEY)) ? localStorage.getItem(DKEY) : tabs[0].dataset.tab);
applySel();
// Feature-matrix tooltips (hover and keyboard focus).
const tip = document.getElementById('tip');
function show(el) { tip.innerHTML = el.dataset.tipx || el.dataset.tip; tip.style.display = 'block'; tip.scrollTop = 0;
  // Below the element if it fits (else wherever there's more room), within the window.
  const r = el.getBoundingClientRect(), w = tip.offsetWidth, h = tip.offsetHeight;
  tip.style.left = scrollX + Math.max(12, Math.min(r.left, innerWidth - w - 12)) + 'px';
  const below = innerHeight - r.bottom - 6, above = r.top - 6;
  tip.style.top = scrollY + (h <= below || below >= above ? r.bottom + 6 : Math.max(6, r.top - 6 - h)) + 'px'; }
document.querySelectorAll('[data-tipx],[data-tip]').forEach(el => {
  el.addEventListener('mouseenter', () => show(el)); el.addEventListener('focus', () => show(el));
  el.addEventListener('mouseleave', () => { if (!tip.matches(':hover')) tip.style.display = 'none'; });
  el.addEventListener('blur', () => tip.style.display = 'none'); });
tip.addEventListener('mouseleave', () => tip.style.display = 'none');
// Sortable tables (including the Analysis's).
document.querySelectorAll('.prose table').forEach(t => t.classList.add('sortable'));
document.querySelectorAll('table.sortable').forEach(table => table.querySelectorAll('th').forEach((th, i) => {
  let asc = true;
  th.addEventListener('click', () => {
    const rows = [...table.tBodies[0].rows], num = s => parseFloat(s);
    const val = c => c.dataset.sort ?? c.textContent;
    rows.sort((a, b) => { const x = val(a.cells[i]), y = val(b.cells[i]);
      const d = (!isNaN(num(x)) && !isNaN(num(y))) ? num(x) - num(y) : x.localeCompare(y); return asc ? d : -d; });
    asc = !asc; rows.forEach(r => table.tBodies[0].appendChild(r));
    if (table.classList.contains('results')) localStorage.setItem(rowsKey(table), JSON.stringify(rows.map(r => r.dataset.impl))); }); }));
"""


def design_intro(design):
    """A design's title and summary: SPEC.md's heading (before any ':') and first paragraph."""
    text = (ROOT / "designs" / design / "SPEC.md").read_text()
    title = re.search(r"^# (.+)$", text, re.M).group(1).split(":")[0].strip()
    para = text.split("\n\n")[1].strip()
    return title, md_text(para, f"designs/{design}/")


def design_variants(design, results):
    """SPEC.md's "Variants" section, as HTML, if the design has variant implementations (else "")."""
    m = re.search(r"^## Variants\n(.*?)(?=^## |\Z)", (ROOT / "designs" / design / "SPEC.md").read_text(), re.M | re.S)
    return md_text(m.group(1).strip(), f"designs/{design}/") if m and any("@" in r["hdl"] for r in results) else ""


def page(taxonomy, hdls, designs, all_specs, data):
    records = {d: rows(d, results, hdls) for d, results in designs.items()}
    impls = list({r["impl"]: r for rs in records.values() for r in rs}.values())  # Across designs.
    designs_of = {m["impl"]: [d for d, rs in records.items() if any(r["impl"] == m["impl"] for r in rs)] for m in impls}
    total = sum(len(rs) for rs in records.values())
    passing = sum(r["sim"] == "PASS" and r["gate_sim"] == "PASS" for rs in records.values() for r in rs)
    verified = "all verified" if passing == total else f"{passing} verified in RTL and gate-level simulation"
    cdn = "".join(f'<script src="https://cdn.jsdelivr.net/npm/{lib}@{ver}"></script>' for lib, ver in VEGA.items())
    specs_json = json.dumps(all_specs).replace("</", "<\\/")
    data_json = json.dumps(data, separators=(",", ":")).replace("</", "<\\/")
    # Each implementation's generated Verilog (designs/<design>/generated/, recorded by bin/compare), gzipped and
    # base64-encoded, for the code cards' "Generated Verilog" mode.
    gen_json = json.dumps({d: {f.name[:-5]: base64.b64encode(f.read_bytes()).decode()
                               for f in sorted((ROOT / "designs" / d / "generated").glob("*.v.gz"))} for d in designs})
    impls_json = json.dumps([{k: r[k] for k in ("impl", "name", "hdl", "variant")}
                             | {"base_name": hdls.get(r["hdl"], {}).get("name", r["hdl"])} for r in impls])
    tabs, panels = [], []
    for d in designs:
        title, summary = design_intro(d)
        tabs.append(f'<button type="button" role="tab" data-tab="{d}">{html.escape(title)}</button>')
        charts = "".join(f'<div class="panel"><div id="chart-{cid}"></div></div>'
                         for cid in all_specs if cid.startswith(f"{d}-") and cid[len(d) + 1:] in CHART_IDS)
        panels.append(f"""<section class="design" data-design="{d}">
<h2 id="{d}">{html.escape(title)}</h2>
<div class="prose">{summary}</div>
{f'<details class="prose"><summary>Variants</summary>{v}</details>' if (v := design_variants(d, designs[d])) else ""}
<p class="section-intro"><a href="{REPO_URL}designs/{d}/SPEC.md">Spec</a> ·
<a href="{REPO_URL}designs/{d}/RESULTS.md">Results</a> · <a href="data/{d}-results.csv">CSV</a></p>
<h3 id="{d}-charts">Measurements</h3>
<p class="section-intro">Every chart's data is in the results table below. Definitions:
<a href="#metrics">methodology</a>.</p>
<div class="charts">{charts}</div>
<h3 id="{d}-code">{code_heading(d, designs[d])}</h3>
<p class="section-intro">{code_intro(d, designs[d])} Cards are ordered by size and show the selected models, or with
none selected, the base implementations; drag a card by its header to put languages side by side, ✕ hides one and
the menu adds it back (remembered in this browser). Click a name for the full source.</p>
{code_gallery(d, designs[d], hdls)}
<h3 id="{d}-results">Results table</h3>
{results_table(d, records[d])}
</section>""")
    return f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>HDL apples-to-apples</title><style>{css()}</style>{cdn}</head>
<body>
<button class="theme" type="button" aria-label="Toggle dark mode">◐ Theme</button>
<header class="top">
<h1>HDL apples-to-apples</h1>
<p class="lede">Hardware description languages compared on identical designs: one precise spec, one self-checking
testbench, and an idiomatic implementation per language, each compiled, verified cycle-for-cycle, synthesized and
measured by the same automated flow. <a href="{REPO_URL}README.md">Repository</a>.</p>
<div class="kpis">
<div class="kpi"><div class="v">{len(hdls)}</div><div class="l">HDLs</div></div>
<div class="kpi"><div class="v">{len(designs)}</div><div class="l">design{"s" if len(designs) != 1 else ""}</div></div>
<div class="kpi"><div class="v">{total}</div><div class="l">implementations, {verified}</div></div>
<div class="kpi"><div class="v">{len(taxonomy["feature"])}</div><div class="l">feature dimensions rated</div></div>
</div>
<nav><a href="#languages">Languages</a><a href="#learning">Learning curve</a><a href="#ecosystem">Tools and ecosystem</a>
<a href="#bugs">Real bugs</a><a href="#designs">Designs</a>
<a href="#analysis">Analysis</a><a href="#metrics">Methodology</a><a href="#sources">Sources</a></nav>
</header>
<main>
<h2 id="languages">Language features</h2>
<p class="section-intro">Each HDL rated on what it supports idiomatically (levels: 0 = least abstraction).
Hover or focus a cell for the mechanism, rationale and evidence; ratings backed by a working variant (e.g. a
<code>@generic</code> implementation) are demonstrated, not just claimed. Sources:
<a href="{REPO_URL}features.toml">features.toml</a> and each <code>toolchains/&lt;hdl&gt;/features.toml</code>.</p>
{feature_matrix(taxonomy, hdls)}
<h2 id="learning">Learning curve</h2>
{learning_table(taxonomy, hdls)}
<h2 id="ecosystem">Tools and ecosystem</h2>
<p class="section-intro">What working in each language is like beyond the language: whether tools can point back to
the source (source mapping and debug), testing, editors, error messages, libraries, documentation and maintenance,
rated like the features (hover a cell for the mechanism and evidence; hover a name for its compiler's
generated-code options), with measurements from the designs. Sources: <a href="{REPO_URL}features.toml">features.toml</a>
[[ecosystem]] and each <code>toolchains/&lt;hdl&gt;/features.toml</code> [ecosystem]; per-toolchain experience in
each <code>toolchains/&lt;hdl&gt;/README.md</code>.</p>
{ecosystem_matrix(taxonomy, hdls, designs)}
<div class="panel"><div id="chart-ai-effort"></div></div>
<div class="panel"><div id="chart-ai-attempts"></div></div>
{diagnostics_table(taxonomy, hdls)}
<h2 id="bugs">Real bugs</h2>
<p class="section-intro">Every confirmed RTL bug in the trackers of two open-source SystemVerilog RISC-V cores,
OpenHW CV32E40P and lowRISC Ibex, classified by root cause from its fix, and judged for each HDL by whether the
language's properties (strict widths, no inferred latches, single drivers, data tied to validity, stage-relative
references, ...) would make it unlikely or less likely. Most real bugs are spec gaps, missing cases and wrong
conditions, which no language feature addresses. Method, data and per-bug rationale:
<a href="{REPO_URL}bugs/SPEC.md">bugs/SPEC.md</a>, <a href="{REPO_URL}bugs/RESULTS.md">bugs/RESULTS.md</a>.</p>
<div class="panel"><div id="chart-bug-classes"></div></div>
<div class="panel"><div id="chart-bug-likelihood"></div></div>
<section class="designs">
<h2 id="designs">Designs</h2>
<div class="designbar"><div class="designtabs" role="tablist">{"".join(tabs)}</div>{selection_bar(impls, designs_of)}</div>
{"".join(panels)}
</section>
<h2 id="analysis">Analysis</h2>
<div class="prose">{md("ANALYSIS.md")}</div>
<h2 id="metrics">Methodology</h2>
<div class="prose">{md("METRICS.md")}</div>
<h2 id="sources">Sources</h2>
<p class="section-intro">The languages' toolchains, as installed by <code>bin/install</code> (pinned in each
<code>toolchains/&lt;hdl&gt;/install.sh</code>); each design's origin is in its spec (the ring from the DAC 2020
session <i>Transcending RTL</i>, the JPEG designs from core_jpeg, the RISC-V tests from riscv-tests).</p>
{sources_table(taxonomy, hdls, designs)}
<div class="prose">{md("THIRD_PARTY.md")}</div>
</main>
<footer>Generated by <code>bin/report</code> from the repository's recorded results. Third-party content (the
core_jpeg decoder, riscv-tests programs, compiler library code in generated Verilog) and its licenses:
<a href="#sources">Sources</a>.</footer>
<div id="tip" role="tooltip"></div>
<script>{SCRIPT.replace("__SPECS__", specs_json).replace("__DATA__", data_json).replace("__GEN__", gen_json).replace("__IMPLS__", impls_json)}</script>
</body></html>
"""


def add_chart(all_specs, cid, full, theme_name, vlc, design=None, records=None):
    """Add a chart to the page's specs (a design's records, which the page holds once, by reference: see SCRIPT) and,
    for the light theme, write it as Vega-Lite JSON and SVG."""
    entry = all_specs.setdefault(cid, {})
    if design and full["data"].get("values") is records:
        entry["design"] = design
        entry[theme_name] = {**full, "data": {"name": "records"}}
    else:
        entry[theme_name] = full
    if theme_name == "light":
        (OUT / "charts" / f"{cid}.vl.json").write_text(json.dumps(full, indent=1))
        (OUT / "charts" / f"{cid}.svg").write_text(vlc.vegalite_to_svg(full, vl_version=VL_VERSION))


def main():
    import vl_convert as vlc
    taxonomy, hdls, designs = load()
    if OUT.exists():
        shutil.rmtree(OUT)
    (OUT / "data").mkdir(parents=True)
    (OUT / "charts").mkdir()
    # Data.
    feature_rows = []
    for h, d in hdls.items():
        for fid, a in d.get("features", {}).items():
            feature_rows.append({"hdl": h, "name": d.get("name", h), "kind": d.get("kind"), "feature": fid,
                                 "level": a.get("level"), "how": a.get("how"), "note": a.get("note"),
                                 "evidence": a.get("evidence")})
    write_csv(OUT / "data" / "features.csv", feature_rows)
    def flat(prefix, v):  # Nested learning fields to CSV columns.
        if isinstance(v, dict):
            return {k2: x for k, sub in v.items() for k2, x in flat(f"{prefix}_{k}", sub).items()}
        if isinstance(v, list):
            return {prefix: "; ".join(map(str, v)), f"{prefix}_count": len(v)}
        return {prefix: v}
    learning_rows = [{"hdl": h, "name": d.get("name", h)} | flat("", d["learning"])
                     for h, d in hdls.items() if d.get("learning")]
    learning_rows = [{k.lstrip("_"): v for k, v in r.items()} for r in learning_rows]
    if learning_rows:
        keys = list(dict.fromkeys(k for r in learning_rows for k in r))
        write_csv(OUT / "data" / "learning.csv", [{k: r.get(k) for k in keys} for r in learning_rows])
    all_specs, data = {}, {}
    for design, results in designs.items():
        records = rows(design, results, hdls)
        for r in records:  # For charts pairing variants with their base.
            r["base_name"] = hdls.get(r["hdl"], {}).get("name", r["hdl"])
            r["is_lp"] = r["variant"] == "low-power"
        write_csv(OUT / "data" / f"{design}-results.csv",
                  [{k: v for k, v in r.items() if k not in ("base_name", "is_lp")} for r in records])
        data[design] = records
        for theme_name, theme in THEMES.items():
            for cid, spec in charts(records, theme, taxonomy, hdls).items():
                add_chart(all_specs, f"{design}-{cid}", finish(spec, records, theme), theme_name, vlc, design, records)
    for theme_name, theme in THEMES.items():  # Charts not about a design.
        for cid, measure in (("ai-effort", "failed"), ("ai-attempts", "attempts")):
            if (spec := chart_ai_effort(theme, hdls, designs, measure)):
                add_chart(all_specs, cid, finish(spec, [], theme), theme_name, vlc)
        for cid, fn in (("learning", chart_learning), ("learning-counts", chart_learning_counts),
                        ("bug-likelihood", chart_bug_likelihood), ("bug-classes", chart_bug_classes)):
            if (spec := fn(theme, hdls)):
                add_chart(all_specs, cid, finish(spec, [], theme, select=cid != "bug-classes"), theme_name, vlc)
    (OUT / "site").mkdir()
    (OUT / "site" / "index.html").write_text(page(taxonomy, hdls, designs, all_specs, data))
    shutil.copytree(OUT / "data", OUT / "site" / "data")
    shutil.copytree(OUT / "charts", OUT / "site" / "charts")
    print(f"Wrote {OUT.relative_to(ROOT)}/: data/*.csv, charts/*.svg (+ .vl.json), site/index.html")


if __name__ == "__main__":
    main()

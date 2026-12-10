"""The bug study's results (bugs/SPEC.md): merges the classifications of each core's bugs (the pilot's two raters by
consensus, then the batches; bugs/overrides.toml adjudicates), derives each HDL's likelihood for each bug from
bugs/properties.toml, measures rater agreement, and writes bugs/results.json and bugs/RESULTS.md.

Usage: python flow/bug_study.py
"""
import collections
import json
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUGS = ROOT / "bugs"
CORES = {"cv32e40p": "OpenHW CV32E40P", "ibex": "lowRISC Ibex"}
CLASSES = {1: "Spec misread / gap", 2: "Missing case", 3: "Wrong condition", 4: "Signal mix-up",
           5: "Width / indexing", 6: "State update", 7: "Pipeline hazard", 8: "Handshake / protocol",
           9: "Cycle timing", 10: "Async events", 11: "Configuration", 12: "Datapath algorithm",
           13: "HDL-semantics pitfall", 14: "Reset / clock / power"}
LEVELS = ("unlikely", "less", "similar")


def load(path):
    return tomllib.load(open(path, "rb")).get("bug", {})


def consensus(a, b):
    """One record from two raters: a's fields; prevented only where both say so; reduced where either lists it."""
    rec = dict(a)
    rec["prevented_by"] = sorted(set(a["prevented_by"]) & set(b["prevented_by"]))
    rec["reduced_by"] = sorted((set(a["prevented_by"]) | set(b["prevented_by"]) | set(a["reduced_by"])
                                | set(b["reduced_by"])) - set(rec["prevented_by"]))
    return rec


def bugs_of(core):
    """The core's classified bugs, and its pairs of independent ratings (for agreement)."""
    d = BUGS / core
    bugs, pairs = {}, []
    if (d / "pilot" / "rater-a.toml").exists():
        a, b = load(d / "pilot" / "rater-a.toml"), load(d / "pilot" / "rater-b.toml")
        bugs.update({n: consensus(a[n], b[n]) for n in a})
        pairs += [(a[n], b[n]) for n in a]
    for f in sorted((d / "classify").glob("batch-*.toml")):
        bugs.update(load(f))
    for f in sorted((d / "classify").glob("recheck-*.toml")):  # Properties added later (bugs/SPEC.md).
        for n, r in load(f).items():
            bugs[n] = {**bugs[n], "prevented_by": sorted(set(bugs[n]["prevented_by"]) | set(r["prevented_by"])),
                       "reduced_by": sorted(set(bugs[n]["reduced_by"]) | set(r["reduced_by"]))}
    if (d / "classify" / "check.toml").exists():
        pairs += [(bugs[n], r) for n, r in load(d / "classify" / "check.toml").items()]
    overrides = tomllib.load(open(BUGS / "overrides.toml", "rb")).get(core, {}) if (BUGS / "overrides.toml").exists() else {}
    for n, o in overrides.items():
        bugs[n] = {**bugs[n], **{k: v for k, v in o.items() if k != "reason"}}
    return bugs, pairs


RANK = {"no": 0, "partial": 1, "yes": 2}


def likelihood(props, bug, base):
    """An HDL's likelihood of a bug relative to SystemVerilog (whose properties are base), in which the bug occurred:
    credit only for properties the HDL has more fully than SystemVerilog (bugs/SPEC.md)."""
    better = lambda p: RANK[props.get(p, "no")] > RANK[base.get(p, "no")]
    if any(props.get(p) == "yes" and better(p) for p in bug["prevented_by"]):
        return "unlikely"
    if any(better(p) for p in bug["prevented_by"] + bug["reduced_by"]):
        return "less"
    return "similar"


def main():
    props = {h: v for h, v in tomllib.load(open(BUGS / "properties.toml", "rb")).items()
             if isinstance(v, dict) and "strict-widths" in v}
    hdls = sorted(props)
    base = props["systemverilog"]
    out = {"cores": {}, "hdls": hdls, "classes": CLASSES}
    for core, name in CORES.items():
        index = tomllib.load(open(BUGS / core / "index.toml", "rb"))["issue"]
        bugs, pairs = bugs_of(core)
        agree = {k: sum(a[k] == b[k] for a, b in pairs) for k in ("class", "in_scope")}
        agree["properties"] = sum(set(a["prevented_by"]) == set(b["prevented_by"]) and
                                  set(a["reduced_by"]) == set(b["reduced_by"]) for a, b in pairs)
        agree["likelihood"] = sum(all(likelihood(props[h], a, base) == likelihood(props[h], b, base) for h in hdls)
                                  for a, b in pairs)
        out["cores"][core] = {
            "name": name, "collected": len(index), "rtl_bugs": sum(bool(v.get("rtl_bug")) for v in index.values()),
            "pairs": len(pairs), "agreement": agree,
            "bugs": {n: {"class": b["class"], "also": b.get("also", []), "impact": b["impact"],
                         "found_by": b["found_by"], "triggers": b["triggers"], "in_scope": b["in_scope"],
                         "prevented_by": b["prevented_by"], "reduced_by": b["reduced_by"],
                         "title": index[n]["title"], "url": index[n]["url"],
                         "likelihood": {h: likelihood(props[h], b, base) for h in hdls}}
                     for n, b in sorted(bugs.items(), key=lambda kv: int(kv[0]))}}
    (BUGS / "results.json").write_text(json.dumps(out, indent=1) + "\n")
    (BUGS / "RESULTS.md").write_text(markdown(out))
    print("Wrote bugs/results.json and bugs/RESULTS.md")


def markdown(out):
    allbugs = [b for c in out["cores"].values() for b in c["bugs"].values()]
    n = len(allbugs)
    lines = ["# Bug study: results", "",
             "Generated by `flow/bug_study.py` from the classifications; don't edit. Method: [SPEC.md](SPEC.md).", "",
             "## Data", "", "| Core | Issues collected | RTL bugs | Classified | In scope for the repo's RISC-V | "
             "Second-rated (agreement: class / in scope / properties / every HDL's likelihood) |", "|---|---|---|---|---|---|"]
    for c in out["cores"].values():
        b, a, p = c["bugs"].values(), c["agreement"], c["pairs"]
        lines.append(f"| {c['name']} | {c['collected']} | {c['rtl_bugs']} | {len(b)} | {sum(x['in_scope'] for x in b)} | "
                     f"{p} ({a['class']} / {a['in_scope']} / {a['properties']} / {a['likelihood']}) |")
    lines += ["", "## Root causes", "", "| Class | Bugs | In scope | Found by formal | Mean triggers | "
              "With a preventing property | With any property |", "|---|---|---|---|---|---|---|"]
    by = collections.defaultdict(list)
    for b in allbugs:
        by[b["class"]].append(b)
    for k, name in out["classes"].items():
        bs = by.get(int(k), [])
        if bs:
            lines.append(f"| {k}. {name} | {len(bs)} | {sum(b['in_scope'] for b in bs)} | "
                         f"{sum(b['found_by'] == 'formal' for b in bs)} | {sum(b['triggers'] for b in bs) / len(bs):.1f} | "
                         f"{sum(bool(b['prevented_by']) for b in bs)} | "
                         f"{sum(bool(b['prevented_by'] or b['reduced_by']) for b in bs)} |")
    none = sum(not (b["prevented_by"] or b["reduced_by"]) for b in allbugs)
    lines += ["", f"{none} of {n} bugs ({100 * none // n}%) have no language property that would prevent or reduce them.",
              "", "## Properties", "", "| Property | Prevents | Reduces |", "|---|---|---|"]
    pc = collections.Counter(p for b in allbugs for p in b["prevented_by"])
    rc = collections.Counter(p for b in allbugs for p in b["reduced_by"])
    for p in sorted(set(pc) | set(rc), key=lambda p: (-(pc[p] * 2 + rc[p]), p)):
        lines.append(f"| `{p}` | {pc[p]} | {rc[p]} |")
    inscope = [b for b in allbugs if b["in_scope"]]
    lines += ["", "## Likelihood per HDL", "",
              f"Of the {n} bugs, how many each HDL would make unlikely or less likely (from its properties); the rest "
              f"would be about as likely as in SystemVerilog. In scope: the {len(inscope)} bugs that could occur in "
              "this repo's RISC-V design.", "",
              "| HDL | Unlikely | Less likely | Similar | In scope: unlikely / less / similar |", "|---|---|---|---|---|"]
    rows = []
    for h in out["hdls"]:
        c = collections.Counter(b["likelihood"][h] for b in allbugs)
        ci = collections.Counter(b["likelihood"][h] for b in inscope)
        rows.append((-(2 * c["unlikely"] + c["less"]), h, c, ci))
    for _, h, c, ci in sorted(rows):
        lines.append(f"| {h} | {c['unlikely']} | {c['less']} | {c['similar']} | "
                     f"{ci['unlikely']} / {ci['less']} / {ci['similar']} |")
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    main()

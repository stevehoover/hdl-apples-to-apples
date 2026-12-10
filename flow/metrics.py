"""Source-code metrics: code lines, non-whitespace characters and LLM tokens, excluding comments and blank lines, for
whole files and for their BEGIN-CORE/END-CORE region (see designs/*/SPEC.md and METRICS.md)."""
import re
from pathlib import Path

import tiktoken  # (bin/install report)

ENCODING = tiktoken.get_encoding("o200k_base")

# Language by file extension: (line-comment prefixes, (block-comment open, close) pairs).
C_LIKE = (("//",), (("/*", "*/"),))
LANGS = {
    ".sv": C_LIKE, ".v": C_LIKE, ".tlv": C_LIKE, ".scala": C_LIKE, ".veryl": C_LIKE, ".spade": C_LIKE,
    ".bsv": C_LIKE, ".prp": C_LIKE, ".c": C_LIKE, ".h": C_LIKE, ".ice": C_LIKE, ".si": C_LIKE, ".dart": C_LIKE,
    ".x": C_LIKE, ".fil": C_LIKE, ".k": C_LIKE, ".kt": C_LIKE,
    ".hs": (("--",), (("{-", "-}"),)),
    ".bs": (("--",), (("{-", "-}"),)),
    ".py": (("#",), ()),
    ".vhd": (("--",), (("/*", "*/"),)),
    ".ml": ((), (("(*", "*)"),)),
}
# Build settings, counted in drop-in designs (designs/jpeg-input/SPEC.md "Measures"), by file name or suffix.
SETTINGS = {".toml": (("#",), ()), ".yaml": (("#",), ()), ".flags": (("#",), ()), ".args": (("#",), ()),
            "dune": ((";",), ()), "dune-project": ((";",), ())}


def comment_syntax(path):
    path = Path(path)
    return LANGS.get(path.suffix) or SETTINGS.get(path.name) or SETTINGS[path.suffix]


def strip_comments(text, line_prefixes, blocks):
    """Text with comments replaced by spaces (newlines kept). Naive about comment markers inside strings."""
    out, i, n = [], 0, len(text)
    while i < n:
        for p in line_prefixes:
            if text.startswith(p, i):
                j = text.find("\n", i)
                i = n if j < 0 else j
                break
        else:
            for open_, close in blocks:
                # ("{-#" opens a Haskell pragma, which is code.)
                if text.startswith(open_, i) and not text.startswith(open_ + "#", i):
                    j = text.find(close, i + len(open_))
                    j = n if j < 0 else j + len(close)
                    out.append(re.sub(r"[^\n]", " ", text[i:j]))
                    i = j
                    break
            else:
                out.append(text[i])
                i += 1
    return "".join(out)


def measure(text):
    lines = [" ".join(l.split()) for l in text.splitlines() if l.strip()]  # (Tokens independent of formatting.)
    return {"lines": len(lines), "chars": len(re.sub(r"\s", "", text)), "tokens": len(ENCODING.encode("\n".join(lines)))}


def regions(path):
    """Comment-stripped code of a file: its BEGIN-CORE/END-CORE regions ("core"), its BEGIN-COMPONENT/END-COMPONENT
    regions ("component"), its BEGIN-STITCH/END-STITCH regions ("stitch": composition, within the core) and its
    BEGIN-LIBRARY/END-LIBRARY regions ("library": what a library could provide, within the core; each None if the
    file has none) and the whole file ("total"), plus the number of core lines outside component regions
    ("stray", if it has component regions; see METRICS.md "Code tiers")."""
    raw = Path(path).read_text()
    code = strip_comments(raw, *comment_syntax(path)).splitlines(keepends=True)
    inside = {"CORE": False, "COMPONENT": False, "STITCH": False, "LIBRARY": False}
    out = {"CORE": None, "COMPONENT": None, "STITCH": None, "LIBRARY": None}
    stray = 0
    for raw_line, line in zip(raw.splitlines(), code):
        for kind in inside:
            if f"END-{kind}" in raw_line:
                inside[kind] = False
                break
            if f"BEGIN-{kind}" in raw_line:
                inside[kind] = True
                out[kind] = out[kind] or ""
                break
        else:
            for kind in inside:
                if inside[kind]:
                    out[kind] += line
            stray += inside["CORE"] and not inside["COMPONENT"] and bool(line.strip())
    return {"core": out["CORE"], "component": out["COMPONENT"], "stitch": out["STITCH"], "library": out["LIBRARY"], "total": "".join(code),
            "stray": stray if out["COMPONENT"] is not None else 0}


def core_code(path):
    """Comment-stripped code of a file's core regions (None if it has none), and of the whole file."""
    r = regions(path)
    return r["core"], r["total"]


def identifiers(path, core=False):
    """Identifiers (>= 3 characters) in a file's code (its core regions, if core and it has any)."""
    core_text, all_text = core_code(path)
    return set(re.findall(r"[A-Za-z_][A-Za-z0-9_]{2,}", core_text if core and core_text is not None else all_text))


def source_metrics(files):
    """Summed metrics of the code tiers (METRICS.md "Code tiers"): whole files ("total"), their core regions ("core"),
    component regions ("component"), stitching regions ("stitch") and library regions ("library"; both part of the
    core; each None if no file marks one); and "stray": core lines outside component regions, in files that mark components."""
    zero = lambda: {"lines": 0, "chars": 0, "tokens": 0}
    sums, found, stray = {"total": zero(), "core": zero(), "component": zero(), "stitch": zero(), "library": zero()}, {"total"}, 0
    for f in files:
        r = regions(f)
        stray += r["stray"]
        for tier in sums:
            if r[tier] is not None:
                found.add(tier)
                for k, v in measure(r[tier]).items():
                    sums[tier][k] += v
    return {tier: sums[tier] if tier in found else None for tier in sums} | ({"stray": stray} if stray else {})


def generated_metrics(files, roots=()):
    """Metrics of generated Verilog: its modules reachable from roots (all, if none are given), plus code outside
    modules, without comments or source-mapping metadata (`` `line `` directives and `(* ... *)` attributes such as
    `src` locations), so that size measures logic, not what a compiler emits for unused modules or debugging."""
    text = "\n".join(strip_comments(f.read_text(errors="replace"), *LANGS[f.suffix]) for f in files)
    text = re.sub(r"\(\*(?!\))[^\n]*?\*\)", " ", text)  # (Not "@(*)".)
    text = re.sub(r"^[ \t]*`line\b.*$", "", text, flags=re.M)
    # Modules by name (plain, or escaped: "\\name "), and whether a module's text instantiates another.
    mods = {m.group(1): m.group(0) for m in re.finditer(r"^[ \t]*module\s+(\\\S+|\w+).*?^[ \t]*endmodule\b[^\n]*", text,
                                                         re.M | re.S)}
    uses = lambda name, body: re.search((re.escape(name) + r"(?=\s)") if name.startswith("\\") else
                                        rf"\b{re.escape(name)}\b", body)
    keep, todo = set(), [r for r in roots if r in mods]
    while todo:
        name = todo.pop()
        if name not in keep:
            keep.add(name)
            todo += [m for m in mods if m not in keep and uses(m, mods[name])]
    if keep:
        for name, body in mods.items():
            if name not in keep:
                text = text.replace(body, "")
    return measure(text)


def source_mapping(files, sources):
    """The mechanisms in generated Verilog that locate code in the implementation's own source files."""
    text = "\n".join(f.read_text(errors="replace") for f in files)
    names = "|".join(re.escape(Path(s).name) for s in sources) or "(?!)"
    patterns = [("line directives", rf"`line\s+\d+\s+\"[^\"]*\b({names})\""),
                ("src attributes", rf"\(\*[^\n]*\bsrc\s*=\s*\"[^\"]*\b({names})"),
                ("comment locators", rf"//[^\n]*\b({names})\b[^\n]*?(:\d+|\bl\d+|\bline \d+)"),
                ("source maps", r"sourceMappingURL")]
    return [kind for kind, pattern in patterns if re.search(pattern, text)]

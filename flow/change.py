"""Change studies (METRICS.md "Change studies"): an implementation of a base design changed, a step at a time, into
the study's design. `bin/change-step <design> <hdl> <step>` records a step: step 0 copies the base implementation into
designs/<design>/<hdl>/; each later step must pass its testbench (the design's change.toml names each step's), and is
then recorded: its diff from the previous step as a patch, and its size, in designs/<design>/changes/<hdl>/.
"""
import argparse
import datetime
import difflib
import json
import shutil
import subprocess
import sys
import tomllib
from pathlib import Path

from metrics import ENCODING, LANGS, SETTINGS, regions

ROOT = Path(__file__).resolve().parent.parent


def files(d):
    """An implementation directory's files (those Git would see: tracked, or untracked and not ignored)."""
    out = subprocess.run(["git", "ls-files", "-co", "--exclude-standard", "."], cwd=d, capture_output=True, text=True)
    return sorted(f for f in out.stdout.split("\n") if f)


def measured(path):
    return path.suffix in LANGS or path.name in SETTINGS or path.suffix in SETTINGS


def lines(path, tier):
    """A file's code in a tier (comments and blank lines dropped, whitespace normalized), as lines."""
    text = regions(path)[tier] if path.exists() and measured(path) else None
    return [" ".join(l.split()) for l in (text or "").splitlines() if l.strip()]


def snapshot_files(d):
    """A snapshot's files (all of them: it holds only an implementation's files)."""
    return {str(f.relative_to(d)) for f in d.rglob("*") if f.is_file()} if d.exists() else set()


def diff_metrics(old, new):
    """Size of the change from snapshot old to new, per tier ("total": whole files; "core"): files touched, hunks
    (contiguous changed runs), lines and LLM tokens added and removed, comments and formatting excluded."""
    names = sorted(snapshot_files(old) | snapshot_files(new))
    out = {}
    for tier in ("total", "core"):
        m = {"files": 0, "hunks": 0, "lines_added": 0, "lines_removed": 0, "tokens_added": 0, "tokens_removed": 0}
        for name in names:
            a, b = lines(old / name, tier), lines(new / name, tier)
            ops = [op for op in difflib.SequenceMatcher(None, a, b, autojunk=False).get_opcodes() if op[0] != "equal"]
            if not ops:
                continue
            m["files"] += 1
            m["hunks"] += len(ops)
            removed = [l for _, i1, i2, _, _ in ops for l in a[i1:i2]]
            added = [l for _, _, _, j1, j2 in ops for l in b[j1:j2]]
            m["lines_added"] += len(added)
            m["lines_removed"] += len(removed)
            m["tokens_added"] += len(ENCODING.encode("\n".join(added))) if added else 0
            m["tokens_removed"] += len(ENCODING.encode("\n".join(removed))) if removed else 0
        out[tier] = m
    return out


def main():
    ap = argparse.ArgumentParser(description="Record a step of a change study (flow/change.py).")
    ap.add_argument("design")
    ap.add_argument("hdl")
    ap.add_argument("step", type=int, nargs="?",
                    help="0 starts the study (copies the base implementation); then 1, 2, ...")
    ap.add_argument("--remeasure", action="store_true", help="Recompute the recorded steps' measures from their "
                    "snapshots (build/<design>/<hdl>/steps/), e.g. after a change to the measures.")
    args = ap.parse_args()
    ddir = ROOT / "designs" / args.design
    cfg = tomllib.loads((ddir / "change.toml").read_text())
    steps = cfg["step"]
    impl, snaps = ddir / args.hdl, ROOT / "build" / args.design / args.hdl / "steps"
    log_dir = ddir / "changes" / args.hdl
    log_path = log_dir / "log.json"
    log = json.loads(log_path.read_text()) if log_path.exists() else []
    done = max((e["step"] for e in log), default=-1)
    if args.remeasure:
        for e in log:
            if e["step"]:
                e["change"] = diff_metrics(snaps / str(e["step"] - 1), snaps / str(e["step"]))
        log_path.write_text(json.dumps(log, indent=1) + "\n")
        return
    if not 0 <= args.step <= min(done + 1, len(steps)):
        sys.exit(f"Step {args.step}: record the steps in order (last recorded: {done}; steps: 1-{len(steps)}).")
    if args.step < done:
        sys.exit(f"Step {args.step} is already followed by step {done}: changes are recorded in order.")
    if args.step == 0:
        if impl.exists():
            sys.exit(f"{impl.relative_to(ROOT)} exists: step 0 starts from the base implementation.")
        base = ROOT / "designs" / cfg["base"] / args.hdl
        for name in files(base):
            (impl / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(base / name, impl / name)
    else:
        step = steps[args.step - 1]
        cmd = [ROOT / "bin" / "compare", args.design, args.hdl, "--sim-only"] + (["--tb", step["tb"]] if "tb" in step else [])
        print(f"Step {args.step} ({step['name']}): simulating with {'tb@' + step['tb'] if 'tb' in step else 'tb'} ...", flush=True)
        if subprocess.run(list(map(str, cmd))).returncode != 0:
            sys.exit(f"Step {args.step} not recorded: its simulation didn't pass.")
    shutil.rmtree(snaps / str(args.step), ignore_errors=True)
    for name in files(impl):
        (snaps / str(args.step) / name).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(impl / name, snaps / str(args.step) / name)
    entry = {"step": args.step, "time": datetime.datetime.now().isoformat(timespec="seconds"),
             "records": 1 + sum(e["records"] for e in log if e["step"] == args.step)}
    if args.step:
        prev = snaps / str(args.step - 1)
        entry["change"] = diff_metrics(prev, snaps / str(args.step))
        patch = subprocess.run(["diff", "-ruN", str(args.step - 1), str(args.step)], cwd=snaps,
                               capture_output=True, text=True).stdout
        log_dir.mkdir(parents=True, exist_ok=True)
        (log_dir / f"step{args.step}.patch").write_text(patch)
        c = entry["change"]["core"]
        print(f"Recorded step {args.step}: core +{c['tokens_added']}/-{c['tokens_removed']} tokens in {c['hunks']} "
              f"hunks across {c['files']} files.")
    log_dir.mkdir(parents=True, exist_ok=True)
    log_path.write_text(json.dumps([e for e in log if e["step"] != args.step] + [entry], indent=1) + "\n")


if __name__ == "__main__":
    main()

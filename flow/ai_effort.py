"""AI-effort data from Claude Code session transcripts (JSONL): per agent and implementation, the tool calls,
compile/simulate attempts (and failed ones), source edits, output tokens and elapsed time spent on it. Writes
designs/<design>/ai-effort.json; see METRICS.md ("Working with an AI").

Usage: python flow/ai_effort.py [--design <design>] <session.jsonl> [<subagent.jsonl> ...]
(--design: write just that design's data, e.g. from agents that also read other designs' implementations.)

Attribution is heuristic: each tool call is charged to the implementation it (or, failing that, the agent's most
recent call) names, so the counts are approximate, and comparable only between agents given the same task.
"""
import collections
import datetime
import functools
import json
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
HDLS = sorted((d.name for d in (ROOT / "toolchains").iterdir() if (d / "build.sh").exists()), key=len, reverse=True)
EXT = {".spade": "spade", ".si": "silice", ".prp": "pyrope", ".bsv": "bluespec", ".bs": "bluespec", ".vhd": "vhdl",
       ".veryl": "veryl", ".k": "kanagawa", ".x": "xls", ".fil": "filament", ".hs": "clash", ".ml": "hardcaml",
       ".dart": "rohd", ".tlv": "tl-verilog"}
NAME = re.compile(r"(?<![\w-])(" + "|".join(map(re.escape, HDLS)) + r")(@[\w-]+)?(?![\w-])")
DESIGN = re.compile(r"(?<![\w-])(" + "|".join(d.name for d in (ROOT / "designs").iterdir() if d.is_dir()) + r")(?![\w-])")
# A compile/simulate attempt: a command segment (split at ;, &&, ||, |) that runs the flow, a shell script (build
# scripts, the agents' own), or a compiler, generator or simulator, after wrappers (cd, source, time, timeout, nohup,
# env settings); commands that only read or edit files don't count, nor do heredoc bodies (shell keywords, subshells
# and `bash` prefixes are skipped). Tools named for one HDL charge the attempt to it when the command names no
# implementation.
TOOLS = {"swim": "spade", "lhd": "pyrope", "silice": "silice", "bsc": "bluespec", "ghdl": "vhdl", "veryl": "veryl",
         "clash": "clash", "ghc": "clash", "cabal": "clash", "dune": "hardcaml", "dart": "rohd",
         "sandpiper-saas": "tl-verilog", "kanagawa": "kanagawa", "pipelinec": "pipelinec", "filament": "filament",
         "fud": "filament", "interpreter_main": "xls", "ir_converter_main": "xls", "codegen_main": "xls",
         "opt_main": "xls", "scala-cli": None, "sbt": None, "verilator": None, "iverilog": None, "vvp": None,
         "yosys": None}
WRAPPER = re.compile(r"^([({!]|(time|nohup|nice|ionice|env|exec|bash|sh|do|then|else|if|while|until)\b|"
                     r"timeout(\s+-\S+)*\s+\S+|-n\s*\d+|-c\s*\d+|\w+=\S*)\s*")
HEREDOC = re.compile(r"<<-?\s*['\"]?(\w+)['\"]?.*?\n.*?^\s*\1\s*$", re.S | re.M)
EDIT = re.compile(r"sed -i|cat >|>\s*\S*designs/|open\([^)]*['\"]w['\"]|\.write_text|tee ")
# A failed attempt: its output reports a failing simulation, a compiler or tool error, a crash, or a testbench
# mismatch (not merely the word "error", which passing results print, e.g. `"error": null`).
FAILED = re.compile(r"Sim=FAIL|Gate sim=FAIL|^\s*(FAIL|error|fatal)\b|%Error|\berror(\[[\w-]+\])?:|\bError:|\bERROR\b|"
                    r"Traceback \(most recent|panicked|\bpanic:|Exception in thread|\[error\]|MISMATCH|"
                    r"[Cc]ompilation failed|[Bb]uild failed|BUILD FAILED|Segmentation fault|command not found|"
                    r"\"status\":\s*\"fail", re.M)


def attempt_tool(cmd):
    """If cmd runs a compile/simulate step, its first such segment's program (basename); else None."""
    for seg in re.split(r"&&|\|\||;|\||\n", HEREDOC.sub("", cmd)):
        seg = seg.strip()
        while (m := WRAPPER.match(seg)):
            seg = seg[m.end():]
        word = seg.split()[0] if seg.split() else ""
        if word in ("cd", "source", "."):
            continue
        base = os.path.basename(word)
        if base in ("compare", "change-step") or base.endswith(".sh") or word.endswith("compare.py") or base in TOOLS:
            return base
        if base.startswith("python") and len(seg.split()) > 1 and seg.split()[1].endswith(".py"):
            return "python"
        if "/" in word and re.fullmatch(r"V\w+|sim\w*", base):  # (A compiled simulator.)
            return "sim"
    return None


@functools.cache
def step_times(design, impl):
    """A change study's (METRICS.md "Change studies") recording time of each step of impl, ascending: [(time, step)]."""
    log = ROOT / "designs" / design / "changes" / impl / "log.json"
    return sorted((datetime.datetime.fromisoformat(e["time"]).timestamp(), e["step"])
                  for e in json.loads(log.read_text())) if log.exists() else []


def step_at(design, impl, t):
    """In a change study, the step impl's agent was working on at time t (the first recorded at or after it; step 0
    is getting started); else None."""
    times = step_times(design, impl)
    return next((k for tk, k in times if t <= tk), times[-1][1] + 1 if times else None)


def scan(path, stats, tasks):
    agent = Path(path).stem.removeprefix("agent-")
    current = design = None
    pending = {}
    for line in open(path):
        try:
            entry = json.loads(line)
        except json.JSONDecodeError:
            continue
        message = entry.get("message") or {}
        content = message.get("content")
        if agent not in tasks and entry.get("type") == "user":  # The task: the start of the agent's prompt.
            text = content if isinstance(content, str) else " ".join(
                c.get("text", "") for c in content or [] if isinstance(c, dict))
            tasks[agent] = " ".join(text.split())[:160]
        if not isinstance(content, list):
            continue
        charged = set()
        for item in content:
            if not isinstance(item, dict):
                continue
            if item.get("type") == "tool_use":
                inp = item.get("input") or {}
                text = json.dumps(inp)
                design = (DESIGN.findall(text) or [design])[-1]
                names = [n + (v or "") for n, v in NAME.findall(text)]
                path_ = inp.get("file_path", "")
                if os.path.splitext(path_)[1] in EXT:
                    names.append(EXT[os.path.splitext(path_)[1]])
                if names:  # (The most-named implementation becomes the current one.)
                    current = collections.Counter(names).most_common(1)[0][0]
                if not (current and design and entry.get("timestamp")):
                    continue
                t = datetime.datetime.fromisoformat(entry["timestamp"].replace("Z", "+00:00")).timestamp()
                key = (agent, design, current, step_at(design, current, t))
                st = stats[key]
                charged.add(key)
                st["calls"] += 1
                st["t0"] = min(st["t0"] or t, t)
                st["t1"] = max(st["t1"], t)
                cmd = inp.get("command", "") if item["name"] == "Bash" else ""
                if (item["name"] in ("Write", "Edit") and "/designs/" in path_) or (
                        "designs/" in cmd and EDIT.search(cmd)):
                    st["source_edits"] += 1
                tool = attempt_tool(cmd) if cmd else None
                if tool and not NAME.search(HEREDOC.sub("", cmd)) and TOOLS.get(tool):  # (A tool naming its HDL.)
                    key = (agent, design, TOOLS[tool], step_at(design, TOOLS[tool], t))
                    st = stats[key]
                    st["t0"] = min(st["t0"] or t, t)
                    st["t1"] = max(st["t1"], t)
                attempt = tool is not None
                st["attempts"] += attempt
                pending[item["id"]] = (key, attempt)
            elif item.get("type") == "tool_result" and item.get("tool_use_id") in pending:
                key, attempt = pending.pop(item["tool_use_id"])
                out = item.get("content")
                out = out if isinstance(out, str) else json.dumps(out)
                if item.get("is_error") or FAILED.search(out[-6000:]):
                    stats[key]["error_results"] += 1
                    stats[key]["failed_attempts"] += attempt
        if charged and entry.get("type") == "assistant":
            for key in charged:
                stats[key]["output_tokens"] += (message.get("usage") or {}).get("output_tokens", 0) / len(charged)


def main():
    stats = collections.defaultdict(lambda: collections.defaultdict(float))
    tasks = {}
    args = sys.argv[1:]
    only = args[1] if args[:1] == ["--design"] else None
    for path in args[2:] if only else args:
        scan(path, stats, tasks)
    by_design = collections.defaultdict(list)
    calls = collections.Counter()
    for key, st in stats.items():
        calls[key[:3]] += st["calls"]
    for (agent, design, impl, step), st in sorted(stats.items(), key=lambda kv: (*kv[0][:3], kv[0][3] or 0)):
        if calls[agent, design, impl] < 3 or only not in (None, design):  # (Incidental mentions.)
            continue
        by_design[design].append({
            "agent": agent, "task": tasks.get(agent, ""), "impl": impl, **({"step": step} if step is not None else {}),
            "started": datetime.datetime.fromtimestamp(st["t0"]).isoformat(timespec="minutes"),
            **{k: int(st[k]) for k in ("calls", "attempts", "failed_attempts", "source_edits", "error_results",
                                       "output_tokens")},
            "elapsed_min": round((st["t1"] - st["t0"]) / 60, 1)})
    for design, rows in by_design.items():
        (ROOT / "designs" / design / "ai-effort.json").write_text(json.dumps(rows, indent=1) + "\n")
        print(f"designs/{design}/ai-effort.json: {len(rows)} rows")


if __name__ == "__main__":
    main()

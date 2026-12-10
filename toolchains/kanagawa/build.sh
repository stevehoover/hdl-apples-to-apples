# Usage: build.sh <src_dir> <out_dir>. Compiles each <src_dir>/*.k file that exports a class to SystemVerilog with
# the kanagawa compiler, then adds the runtime library modules and packages the generated code (transitively) uses,
# from the release's runtime/rtl (with the "mock" HAL: vendor-neutral behavioral primitives), as gen/kanagawa_rt.sv.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
K=$A2A_TOOLS/kanagawa
# An implementation may define its own target device, <src_dir>/device/<name>/hardware/config.k; the mock device's
# library modules (behavioral DSPs and floating point) supply the hardware.* modules it doesn't define.
device=()
for d in "$1"/device/*/; do
   [ -d "$d" ] && device=(--target-device="$(basename "$d")" --import-dir="$K/library/device/mock")
done
for f in $(grep -l '^\s*\(\[\[.*\]\]\s*\)\?export\b' "$1"/*.k); do
   kanagawa --backend=sv --base-library="$K/library/base.k" --import-dir="$K/library" --import-dir="$1" \
      "${device[@]}" --no-verilog-header -o "$2/work/" "$f"
done
# Work around a codegen bug (1.4.0): with a single reset replica it declares `logic reg_rst_delayed;` but indexes it.
for f in "$2"/work/*.sv; do
   sed -E 's/^(\s*)logic(\s+)reg_rst_delayed;/\1logic [0:0]\2reg_rst_delayed;/' "$f" > "$2/gen/$(basename "$f")"
done
python3 -I - "$K/runtime/rtl" "$2/gen" <<'EOF'
import re, sys, pathlib
rt, gen = map(pathlib.Path, sys.argv[1:])
files = [rt / l.strip() for l in (rt / "files.f").read_text().splitlines() if l.strip() and not l.startswith("#")]
files += sorted((rt / "hal" / "mock").glob("*.sv")) + [rt / "sim" / "string_table.sv"]
defs = {n: f for f in files for n in re.findall(r"^\s*(?:module|package)\s+(\w+)", f.read_text(), re.M)}
uses = lambda text: {w for w in re.findall(r"\w+", text) if w in defs}
need, todo = set(), set().union(*(uses(f.read_text()) for f in gen.glob("*.sv")))
while todo:
    need |= todo
    todo = set().union(*(uses(defs[n].read_text()) for n in todo)) - need
keep = [f for f in files if any(defs[n] == f for n in need)]  # (files.f order: packages first)
# The mock HAL's behavioral models refuse to compile without SIMULATION, but are fine for synthesis once their
# parameter-checking initial blocks (some lacking translate_off) are hidden from it.
def fix(text):
    text = re.sub(r"`ifndef SIMULATION\s*`error[^\n]*\s*`endif", "", text)
    return re.sub(r"(initial begin\s*assert[^;]*;\s*end)", r"`ifndef SYNTHESIS\n\1\n`endif", text)
(gen / "kanagawa_rt.sv").write_text("".join(f"// {f.relative_to(rt)}\n{fix(f.read_text())}\n" for f in keep))
EOF
kanagawa --numeric-version | sed 's/^/Kanagawa /' > "$2/version.txt"

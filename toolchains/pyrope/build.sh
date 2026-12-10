# Usage: build.sh <src_dir> <out_dir>. Compiles each <src_dir>/*.prp (all its modules) with LiveHD's lhd, plus the
# memory wrappers lhd's output `include`s. Verilog files in <src_dir> are copied alongside; if one defines a
# `clock_gate` module (CLK, EN -> GCLK, e.g. binding a library clock-gate cell), it replaces the latch-and-AND gates
# lhd emits inline for `Clock(clock_pin=..., enable=...)` (which synthesis would otherwise map to discrete cells).
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
shopt -s nullglob
gen=()
for f in "$1"/*.prp; do
   b=$(basename "$f" .prp)
   lhd compile "$f" --emit "verilog:$2/gen/$b.v" --workdir "$2/work"
   gen+=("$2/gen/$b.v")
done
# lhd `include`s the memory wrappers LiveHD ships (ware/rtl/cgen_memory_*.v, in the checkout install.sh builds from).
for inc in $(grep -ho '^`include "[^"]*"' "${gen[@]}" | sed 's/.*"\(.*\)"/\1/' | sort -u); do
   mkdir -p "$2/gen/include"
   cp "$A2A_TOOLS/src/livehd/ware/rtl/$inc" "$2/gen/include/"
done
vfiles=("$1"/*.v)
for f in "${vfiles[@]}"; do cp "$f" "$2/gen/"; done
if [[ ${#vfiles[@]} -gt 0 ]] && grep -qs '^\s*module\s\+clock_gate\b' "${vfiles[@]}"; then
   python3 -I - "${gen[@]}" <<'PY'
import re, sys, pathlib
for p in map(pathlib.Path, sys.argv[1:]):
    text, gates = p.read_text(), []
    def icg(m):
        gates.append(m[2])
        return f"clock_gate {m[2]}__icg (.CLK({m[1]}), .EN({m[3]}), .GCLK({m[2]}));\n"
    text = re.sub(r"always_latch begin\n\s*if \(!(\w+)\) (\w+)__en_latched <= (.+?);\nend\n"
                  r"assign \2 = \1 & \2__en_latched;\n", icg, text)
    for g in gates:
        text = text.replace(f"reg {g}__en_latched;\n", "")
    p.write_text(text)
PY
fi
cp "$A2A_TOOLS/livehd/version.txt" "$2/version.txt"

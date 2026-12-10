# Usage: build.sh <src_dir> <out_dir>. Compiles each <src_dir>/<top>.si to <out_dir>/gen/<top>.sv, exporting the
# unit named <top> (Verilog module M_<top>) with the "bare" framework (no board glue). If <src_dir> has a
# <name>.framework.v, it's the host framework instead (as for a board): Silice compiles the source's `main` unit and
# appends the framework, whose module is named <name> (`--top`, its `%TOP_NAME%`), to <out_dir>/gen/<name>.sv.
# With several frameworks (several modules from one source), the source is compiled once for each, and each output's
# own modules (M_main, M_<unit>...) are prefixed with <name>_ so that the outputs don't clash.
# Silice writes logs and preprocessor dumps next to its input and output, so it runs in a copy under <out_dir>/work.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
shopt -s nullglob
fw=$A2A_TOOLS/silice/share/silice/frameworks
out=$(realpath "$2")
cp -r "$1/." "$out/work/"
cd "$out/work"
hosts=(*.framework.v)
for f in *.si; do
   if [[ ${#hosts[@]} -eq 0 ]]; then
      top=${f%.si}
      silice --frameworks_dir "$fw" -f "$fw/boards/bare/bare.v" --export "$top" -o "$top.v" "$f"
      cp "$top.v" "$out/gen/$top.sv"  # (It's SystemVerilog: Silice emits casts like 2'(x).)
   fi
   for host in "${hosts[@]}"; do
      top=${host%.framework.v}
      silice --frameworks_dir "$fw" -f "$host" --top "$top" -o "$top.v" "$f"
      if [[ ${#hosts[@]} -gt 1 ]]; then
         for m in $(grep -oP '^module\s+\KM_\w+' "$top.v"); do sed -i "s/\b$m\b/${top}_$m/g" "$top.v"; done
      fi
      cp "$top.v" "$out/gen/$top.sv"
   done
done
silice --version | sed 's/.*version: */Silice /' > "$out/version.txt"

# Usage: build.sh <src_dir> <out_dir>. Compiles <src_dir>/<top>.x, whose top proc or function is named <top> too,
# through the XLS flow: DSLX -> IR (ir_converter_main) -> optimized IR (opt_main) -> Verilog (codegen_main, with the
# design's scheduling/interface options, one per line, from <src_dir>/codegen.flags, which may override the module
# name, <top> by default; `{top}` there stands for <top>). <top> is the design (<src_dir>'s parent directory name;
# for a change study, its change.toml's `base`), or for a drop-in design (its design.toml's `dropin`), the name of
# the module it replaces; with several, each is built in turn, from <top>.x or else the .x file that defines it.
# Other .x files in <src_dir> can be imported by name.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
xls=$A2A_TOOLS/xls
src=$(cd "$1" && pwd)
tops=$( (sed -n 's/^dropin *= *//p' "$src/../design.toml" 2>/dev/null | grep -o '"[^"]*"' | tr -d '"' |
         xargs -rn1 basename | sed 's/\.[^.]*$//') || true)
[ -n "$tops" ] || tops=$(sed -n 's/^base *= *"\(.*\)"/\1/p' "$src/../change.toml" 2>/dev/null || true)
[ -n "$tops" ] || tops=$(basename "$(dirname "$src")")
w=$2/work
for top in $tops; do
   f=$src/$top.x
   [ -f "$f" ] || f=$(grep -lE "^\s*(pub\s+)?(proc|fn)\s+$top\b" "$src"/*.x | head -1)
   "$xls/ir_converter_main" --dslx_stdlib_path="$xls/xls/dslx/stdlib" --dslx_path="$src" --top="$top" \
      "$f" > "$w/$top.ir"
   "$xls/opt_main" "$w/$top.ir" > "$w/$top.opt.ir"
   mapfile -t flags < <(grep -v '^\s*\(#\|$\)' "$src/codegen.flags" | sed "s/{top}/$top/g")
   # (`line directives locate the generated code in the .x source, for simulator and lint messages.)
   "$xls/codegen_main" --module_name="$top" "${flags[@]}" --source_annotation_strategy=directive \
      --output_verilog_path="$2/gen/$top.sv" --output_schedule_path="$w/$top.schedule.textproto" \
      --output_signature_path="$w/$top.signature.textproto" "$w/$top.opt.ir"
done
echo "XLS $(cat "$xls/.version")" > "$2/version.txt"

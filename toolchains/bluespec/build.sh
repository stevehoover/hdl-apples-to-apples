# Usage: build.sh <src_dir> <out_dir>. Compiles <src_dir>/*.bsv and *.bs (BSV and Bluespec Haskell/Classic) to
# Verilog with bsc; every (* synthesize *) module becomes a Verilog module. Verilog modules the design imports with
# import "BVI" (<src_dir>/*.v), and the bsc library's Verilog primitives the output instantiates (e.g. RegFile, FIFO2),
# are copied alongside.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
shopt -s nullglob
for f in "$1"/*.bsv "$1"/*.bs; do
   bsc -verilog -u -bdir "$2/work" -info-dir "$2/work" -vdir "$2/gen" -p "$1:+" "$f"
done
for f in "$1"/*.v; do cp "$f" "$2/gen/"; done
for m in $(sed -nE 's/^\s*([A-Z][A-Za-z0-9_]*)\s*(#|[a-z_][A-Za-z0-9_$]*\s*\().*/\1/p' "$2"/gen/*.v | sort -u); do
   if [[ -f "$A2A_TOOLS/bsc/lib/Verilog/$m.v" && ! -f "$2/gen/$m.v" ]]; then cp "$A2A_TOOLS/bsc/lib/Verilog/$m.v" "$2/gen/"; fi
done
bsc -v 2>&1 | head -1 | sed 's/^/bsc /; s/^bsc Bluespec Compiler, version/bsc/' > "$2/version.txt"

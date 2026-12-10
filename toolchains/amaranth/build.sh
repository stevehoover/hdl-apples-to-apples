# Usage: build.sh <src_dir> <out_dir>. Runs <src_dir>/ring.py-style generators (each *.py with a __main__ taking
# the output directory).
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
for f in "$1"/*.py; do PYTHONDONTWRITEBYTECODE=1 python "$f" "$2/gen"; done
# Amaranth names anonymous nets \$1, \$2, ... (write_verilog -norename), which collide with yosys-slang's own
# internal names when the module is the top (Yosys asserts "count_id(id) == 0"): rename them _n1_, _n2_, ...
# (not _1_, _2_, ..., which write_verilog itself gives a memory's read registers). (See README.md.)
sed -i -E 's/\\\$([0-9]+) /_n\1_ /g' "$2"/gen/*.v
echo "Amaranth $(pip show amaranth | sed -n 's/^Version: //p')" > "$2/version.txt"

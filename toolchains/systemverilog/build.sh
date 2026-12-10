# Usage: build.sh <src_dir> <out_dir>. SystemVerilog needs no generation step: copy the sources.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
find "$1" -maxdepth 1 -name '*.sv' ! -name adapter.sv -exec cp {} "$2/gen/" \;
echo "SystemVerilog (IEEE 1800-2017)" > "$2/version.txt"

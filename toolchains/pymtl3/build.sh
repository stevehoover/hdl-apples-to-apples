# Usage: build.sh <src_dir> <out_dir>. Runs <src_dir>/*.py generators (each with a __main__ taking the output
# directory, where PyMTL3's translation pass writes the SystemVerilog).
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
for f in "$1"/*.py; do PYTHONDONTWRITEBYTECODE=1 python "$f" "$2/gen"; done
echo "PyMTL3 $(python -c 'from pymtl3.version import __version__; print(__version__)')" > "$2/version.txt"

# Usage: build.sh <src_dir> <out_dir>. Runs <src_dir>/*.py generators (each with a __main__ taking the output
# directory).
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
for f in "$1"/*.py; do PYTHONDONTWRITEBYTECODE=1 python "$f" "$2/gen"; done
echo "MyHDL $(python -c 'import myhdl; print(myhdl.__version__)')" > "$2/version.txt"

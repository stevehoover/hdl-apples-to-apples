# MyHDL (Python): pure-Python package; its converter writes Verilog/VHDL itself (no external tools).
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
a2a_pip "myhdl==0.11.52"

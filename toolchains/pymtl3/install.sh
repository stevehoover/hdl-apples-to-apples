# PyMTL3 (Python): pure-Python package (plus pytest, hypothesis, cffi, greenlet and py); its Verilog
# translation pass needs no external tools (only its Verilator import pass, unused here, does).
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
a2a_pip "pymtl3==3.1.17"

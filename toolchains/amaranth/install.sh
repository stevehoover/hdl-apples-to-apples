# Amaranth HDL (Python). Its Verilog backend uses the bundled amaranth-yosys (WebAssembly) package.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
a2a_pip "amaranth[builtin-yosys]==0.5.10"

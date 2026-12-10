#!/usr/bin/env bash
# Writes build/jpeg-idct/tl-verilog@author/viz.vcd, every signal of the IDCT testbench's jpeg_idct_pair over its power
# workload (the standalone phase's last 10,000 cycles), for idct_viz.tlv.
set -euo pipefail
cd "$(dirname "$0")/../../../.."
bin/compare jpeg-idct tl-verilog@author --sim-only --no-record
b=build/jpeg-idct/tl-verilog@author
"$b/obj/sim" +vcd="$b/viz.vcd" +vcdall +tbdir=designs/jpeg-idct/tb > /dev/null
echo "Wrote $b/viz.vcd"

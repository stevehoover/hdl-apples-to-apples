# SkyWater sky130 high-density standard-cell library (typical corner), for synthesis area/timing/power.
# Just the Liberty file, from OpenROAD-flow-scripts (pinned), rather than a full PDK install.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
ORFS_SHA=8ba54e723175036fbe1a3541c7a1141cfc4f83b9
LIB=sky130_fd_sc_hd__tt_025C_1v80.lib
mkdir -p "$A2A_TOOLS/sky130"
if [[ ! -f $A2A_TOOLS/sky130/$LIB ]]; then
   a2a_fetch "https://raw.githubusercontent.com/The-OpenROAD-Project/OpenROAD-flow-scripts/$ORFS_SHA/flow/platforms/sky130hd/lib/$LIB" \
      "$A2A_TOOLS/sky130/$LIB.part"
   mv "$A2A_TOOLS/sky130/$LIB.part" "$A2A_TOOLS/sky130/$LIB"
fi
# Simulation models of the cells, for gate-level simulation (so power analysis sees every net's activity):
# Yosys derives them from the Liberty's functions; the clock gate (a state table Yosys skips) is written by hand.
if [[ ! -f $A2A_TOOLS/sky130/cells_sim.v ]]; then
   bash "$(dirname "$0")/../oss-cad-suite/install.sh"
   yosys -q -p "read_liberty -ignore_miss_func $A2A_TOOLS/sky130/$LIB; write_verilog -noattr $A2A_TOOLS/sky130/cells_sim.v.part"
   cat >> "$A2A_TOOLS/sky130/cells_sim.v.part" <<'EOV'
// Integrated clock gate: latch GATE while CLK is low.
module sky130_fd_sc_hd__dlclkp_1(CLK, GATE, GCLK);
  input CLK, GATE;
  output GCLK;
  reg en;
  always @(CLK or GATE) if (!CLK) en <= GATE;
  assign GCLK = CLK & en;
endmodule
EOV
   mv "$A2A_TOOLS/sky130/cells_sim.v.part" "$A2A_TOOLS/sky130/cells_sim.v"
fi

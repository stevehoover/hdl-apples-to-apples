# SkyWater sky130 standard cells (infrastructure)

The `sky130_fd_sc_hd` typical-corner (25°C, 1.80 V) Liberty file, used to map synthesized designs to real cells
for area, timing and power. `install.sh` fetches just this file (13 MB) from OpenROAD-flow-scripts at a pinned
commit, rather than a full PDK install (volare/ciel, GBs). The `google/skywater-pdk-libs-sky130_fd_sc_hd` repo
stores Liberty as JSON fragments, not ready-to-use `.lib` files.

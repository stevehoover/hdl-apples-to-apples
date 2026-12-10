# OSS CAD Suite (infrastructure)

[YosysHQ's OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build): nightly binary bundles of Yosys (with
the yosys-slang SystemVerilog frontend and the GHDL plugin), Verilator, Icarus Verilog, GHDL, SBY/EQY formal
tools, nextpnr and more. Used for simulation and synthesis of every HDL.

`install.sh` downloads a pinned dated release (~230 MB, 2.5 GB unpacked; ~40 s). Its `bin/` entries are wrapper
scripts that set up bundled libraries, so `bin/env` adds `tools/oss-cad-suite/bin` to PATH rather than linking
them.

## Makerchip integration notes

A convenient, self-contained way to get recent Yosys/Verilator/GHDL builds without root. yosys-slang makes Yosys
read full SystemVerilog, including every HDL's generated output.

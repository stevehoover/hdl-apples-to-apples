# SystemVerilog

The baseline: IEEE 1800 SystemVerilog, read directly by every tool in the flow (Verilator for simulation,
Yosys via the [yosys-slang](https://github.com/povik/yosys-slang) frontend for synthesis). No generation step.

## Install

`install.sh` just installs the [OSS CAD Suite](../oss-cad-suite/README.md).

## Use

`build.sh` copies the sources. Packed multi-dimensional ports (`logic [N-1:0][W-1:0]`) match the testbench's flat
buses bit-for-bit, so the ring's `ring_dut` wrapper only binds parameters (`.*`).

A drop-in module for a Verilog-2001 host (`designs/jpeg-input`) needs nothing special: an ANSI port list of
`logic` ports with the original's names, registered outputs driven straight from `always_ff`.

Two drop-in modules from one definition (`designs/jpeg-idct`): a parameterized module and two thin wrappers that
declare the host's ports and instantiate it with `.*`. Implicit (`.*`) connections need *equivalent* types, so a
`signed` port connected to the wrapper's plain `logic [31:0]` is an error in yosys-slang
(`-Wimplicit-port-type-mismatch`); an assignment pattern (`'{a, b, c, d}`) is a valid actual for an unpacked-array
port.

Yosys's native SV parser (`read_verilog -sv`) lacks parts of SV (e.g. some struct/assignment-pattern forms); the
flow uses `read_slang` everywhere, which handles full SV and so also every HDL's generated output.

## Makerchip integration notes

Native already (Makerchip's flow is SV + Verilator).

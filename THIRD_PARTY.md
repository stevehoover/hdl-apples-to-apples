# Third-party content

What this repository contains that others wrote, and under what terms. Everything else is this project's own,
dedicated to the public domain under CC0 1.0 ([LICENSE](LICENSE)). The toolchains themselves aren't included
(`bin/install` fetches them into the ignored `tools/`).

| Content | Where | Source | License |
|---|---|---|---|
| core_jpeg, a JPEG decoder in Verilog (the JPEG designs' host), unmodified | `hosts/core_jpeg/src_v/` | [ultraembedded/core_jpeg](https://github.com/ultraembedded/core_jpeg) `bb03cce` | Apache-2.0 ([LICENSE](hosts/core_jpeg/LICENSE)) |
| core_jpeg modules renamed as testbench references (their license headers kept, the change stated in each) | `designs/jpeg-*/tb/*_ref.v` | as above | Apache-2.0 |
| riscv-tests rv32ui, rv32uzba and rv32uzbb tests, compiled into program images | `designs/riscv*/tb*/programs/*.hex` | [riscv-software-src/riscv-tests](https://github.com/riscv-software-src/riscv-tests) `1b3f8bd` | BSD-3-Clause ([text](licenses/riscv-tests.txt)) |
| Generated-Verilog snapshots (`designs/*/generated/*.v.gz`, shown in the report) include compiler library code: | | | |
| - Bluespec's `BRAM2`, `ResetInverter` | `generated/bluespec*.v.gz` | [B-Lang-org/bsc](https://github.com/B-Lang-org/bsc) 2026.07.1 | BSD-3-Clause ([text](licenses/bsc.txt)) |
| - LiveHD's `cgen_memory_*` (Pyrope) | `generated/pyrope*.v.gz` | [masc-ucsc/livehd](https://github.com/masc-ucsc/livehd) `c28a3f533` | BSD-3-Clause ([text](licenses/livehd.txt)) |
| - Kanagawa's runtime modules | `generated/kanagawa*.v.gz` | [microsoft/kanagawa](https://github.com/microsoft/kanagawa) 1.4.0 | MIT ([text](licenses/kanagawa.txt)) |
| - Silice's glue code | `generated/silice*.v.gz` | [sylefeb/Silice](https://github.com/sylefeb/Silice) `620487d` | MIT ([text](licenses/silice-mit.txt)) |
| - DFHDL's library code | `generated/dfhdl*.v.gz` | [DFiantHDL/DFHDL](https://github.com/DFiantHDL/DFHDL) | Unlicense (public domain; its header is kept) |

Other generated Verilog is compiler output of this project's sources; SandPiper's (TL-Verilog) states that Redwood
EDA claims no rights in it. The real-bug study (`bugs/`) records issue links, titles and dates from the
[lowRISC/ibex](https://github.com/lowRISC/ibex) and [openhwgroup/cv32e40p](https://github.com/openhwgroup/cv32e40p)
trackers, with this project's own summaries and classifications. The JPEG test images were generated for this
project.

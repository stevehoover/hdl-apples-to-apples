# HDL apples-to-apples

Comparisons of hardware description languages on identical designs: each design has one precise spec, one
self-checking testbench, and one implementation per HDL, written idiomatically. Every implementation is compiled,
verified cycle-for-cycle, synthesized and measured by the same automated flow, and the comparisons cover both
analytical data (code size, build time, area, timing, power) and qualitative observations.

Designs so far (findings across them: [ANALYSIS.md](ANALYSIS.md)):

- **ring**: the interconnect from the DAC 2020 invited session *Transcending RTL* (TL-Verilog, Clash and Pyrope):
  [spec](designs/ring/SPEC.md), [measured results](designs/ring/RESULTS.md).
- **riscv**: a five-stage pipelined RV32I core with forwarding, a load-use stall and branch squashes, cycle-exact
  and verified with `riscv-tests`: [spec](designs/riscv/SPEC.md), [measured results](designs/riscv/RESULTS.md).
- **uart**: a full-duplex UART with FIFOs, runtime-configurable framing and a 16x-oversampling receiver; state
  machines and sequential control: [spec](designs/uart/SPEC.md), [measured results](designs/uart/RESULTS.md).
- **jpeg-input**: a drop-in replacement for a module of an existing Verilog design (the JPEG decoder in `hosts/`):
  integration with existing Verilog: [spec](designs/jpeg-input/SPEC.md),
  [measured results](designs/jpeg-input/RESULTS.md).
- **jpeg-idct**: the same decoder's two near-identical 1-D IDCT modules, written once and specialized into both:
  reuse and parameterization: [spec](designs/jpeg-idct/SPEC.md), [measured results](designs/jpeg-idct/RESULTS.md).
- **jpeg-idct2d** and **jpeg-output**: two larger stages of the same decoder, each a module and its whole subtree
  replaced as one synthesis unit, with internal hierarchy free: the 2-D IDCT (block buffers, the 1-D IDCTs reused
  from jpeg-idct, transpose, id FIFO) and the output stage (Y and chroma RAM buffers, color conversion). They
  measure composition: modularity and the code spent stitching sub-blocks together ([spec](designs/jpeg-idct2d/SPEC.md),
  [results](designs/jpeg-idct2d/RESULTS.md); [spec](designs/jpeg-output/SPEC.md),
  [results](designs/jpeg-output/RESULTS.md)).
- **riscv-change**: each language's RISC-V core changed in five steps (a size parameter, added and removed logic, a
  deeper pipeline, a pipeline-wide hold): how hard a language makes changing existing code
  ([spec](designs/riscv-change/SPEC.md)).
- **jpeg-decoder**: the whole decoder, replacing its top module, each language reusing its own jpeg-input,
  jpeg-idct2d and jpeg-output and adding the entropy decoding, with Huffman tables generated from the JPEG
  standard's definitions: composition at scale ([spec](designs/jpeg-decoder/SPEC.md),
  [results](designs/jpeg-decoder/RESULTS.md)). Implementations are in `designs/<design>/<hdl>/`.

## HDLs

| HDL | Kind | Ring | RISC-V | UART | JPEG input | JPEG IDCT | Toolchain notes |
|---|---|---|---|---|---|---|---|
| SystemVerilog | RTL (baseline) | [ring.sv](designs/ring/systemverilog/ring.sv) | [riscv.sv](designs/riscv/systemverilog/riscv.sv) | [uart.sv](designs/uart/systemverilog/uart.sv) | [jpeg_input.sv](designs/jpeg-input/systemverilog/jpeg_input.sv) | [jpeg_idct_xy.sv](designs/jpeg-idct/systemverilog/jpeg_idct_xy.sv) | [README](toolchains/systemverilog/README.md) |
| VHDL-2008 | RTL | [ring.vhd](designs/ring/vhdl/ring.vhd) | [riscv.vhd](designs/riscv/vhdl/riscv.vhd) | [uart.vhd](designs/uart/vhdl/uart.vhd) | [jpeg_input.vhd](designs/jpeg-input/vhdl/jpeg_input.vhd) | [jpeg_idct_xy.vhd](designs/jpeg-idct/vhdl/jpeg_idct_xy.vhd) | [README](toolchains/vhdl/README.md) |
| Veryl | Modern SV-like RTL | [ring.veryl](designs/ring/veryl/src/ring.veryl) | [riscv.veryl](designs/riscv/veryl/src/riscv.veryl) | [uart.veryl](designs/uart/veryl/src/uart.veryl) | [jpeg_input.veryl](designs/jpeg-input/veryl/src/jpeg_input.veryl) | [jpeg_idct_xy.veryl](designs/jpeg-idct/veryl/src/jpeg_idct_xy.veryl) | [README](toolchains/veryl/README.md) |
| TL-Verilog | Transaction-level extension of SV | [ring.tlv](designs/ring/tl-verilog/ring.tlv) | [riscv.tlv](designs/riscv/tl-verilog/riscv.tlv) | [uart.tlv](designs/uart/tl-verilog/uart.tlv) | [jpeg_input.tlv](designs/jpeg-input/tl-verilog/jpeg_input.tlv) | [jpeg_idct.tlv](designs/jpeg-idct/tl-verilog/jpeg_idct.tlv) | [README](toolchains/tl-verilog/README.md) |
| Bluespec (BSV) | Guarded atomic rules | [Ring.bsv](designs/ring/bluespec/Ring.bsv) | [Riscv.bsv](designs/riscv/bluespec/Riscv.bsv) | [Uart.bsv](designs/uart/bluespec/Uart.bsv) | [JpegInput.bsv](designs/jpeg-input/bluespec/JpegInput.bsv) | [JpegIdct.bsv](designs/jpeg-idct/bluespec/JpegIdct.bsv) | [README](toolchains/bluespec/README.md) |
| Spade | Rust-inspired, standalone | [main.spade](designs/ring/spade/src/main.spade) | [main.spade](designs/riscv/spade/src/main.spade) | [main.spade](designs/uart/spade/src/main.spade) | [main.spade](designs/jpeg-input/spade/src/main.spade) | [main.spade](designs/jpeg-idct/spade/src/main.spade) | [README](toolchains/spade/README.md) |
| Pyrope | Modern standalone (LiveHD) | [ring.prp](designs/ring/pyrope/ring.prp) | [riscv.prp](designs/riscv/pyrope/riscv.prp) | [uart.prp](designs/uart/pyrope/uart.prp) | [jpeg_input.prp](designs/jpeg-input/pyrope/jpeg_input.prp) | [jpeg_idct.prp](designs/jpeg-idct/pyrope/jpeg_idct.prp) | [README](toolchains/pyrope/README.md) |
| Silice | Standalone; always blocks, algorithms (FSMs), pipelines | [ring.si](designs/ring/silice/ring.si) | [rv32i.si](designs/riscv/silice/rv32i.si) | [uart.si](designs/uart/silice/uart.si) | [jpeg_input.si](designs/jpeg-input/silice/jpeg_input.si) | [jpeg_idct.si](designs/jpeg-idct/silice/jpeg_idct.si) | [README](toolchains/silice/README.md) |
| Filament | Timeline-typed | [ring.fil](designs/ring/filament/ring.fil) | [riscv.fil](designs/riscv/filament/riscv.fil) | [uart.fil](designs/uart/filament/uart.fil) | [jpeg_input.fil](designs/jpeg-input/filament/jpeg_input.fil) | [jpeg_idct.fil](designs/jpeg-idct/filament/jpeg_idct.fil) | [README](toolchains/filament/README.md) |
| XLS (DSLX) | HLS: dataflow procs, compiler-scheduled | [ring.x](designs/ring/xls/ring.x) | [riscv.x](designs/riscv/xls/riscv.x) | [uart.x](designs/uart/xls/uart.x) | [jpeg_input.x](designs/jpeg-input/xls/jpeg_input.x) | [jpeg_idct.x](designs/jpeg-idct/xls/jpeg_idct.x) | [README](toolchains/xls/README.md) |
| Kanagawa | HLS: C++-like threads, compiler-scheduled | [ring.k](designs/ring/kanagawa/ring.k) | [riscv.k](designs/riscv/kanagawa/riscv.k) | [uart.k](designs/uart/kanagawa/uart.k) | [jpeg_input.k](designs/jpeg-input/kanagawa/jpeg_input.k) | [jpeg_idct.k](designs/jpeg-idct/kanagawa/jpeg_idct.k) | [README](toolchains/kanagawa/README.md) |
| PipelineC | C subset, automatic pipelining | [ring.c](designs/ring/pipelinec/ring.c) | [riscv.c](designs/riscv/pipelinec/riscv.c) | [uart.c](designs/uart/pipelinec/uart.c) | [jpeg_input.c](designs/jpeg-input/pipelinec/jpeg_input.c) | [jpeg_idct_x.c](designs/jpeg-idct/pipelinec/jpeg_idct_x.c) | [README](toolchains/pipelinec/README.md) |
| Clash | Haskell subset (functional) | [Ring.hs](designs/ring/clash/Ring.hs) | [Riscv.hs](designs/riscv/clash/Riscv.hs) | [Uart.hs](designs/uart/clash/Uart.hs) | [JpegInput.hs](designs/jpeg-input/clash/JpegInput.hs) | [JpegIdct.hs](designs/jpeg-idct/clash/JpegIdct.hs) | [README](toolchains/clash/README.md) |
| Chisel | Scala-embedded | [Ring.scala](designs/ring/chisel/Ring.scala) | [Riscv.scala](designs/riscv/chisel/Riscv.scala) | [Uart.scala](designs/uart/chisel/Uart.scala) | [JpegInput.scala](designs/jpeg-input/chisel/JpegInput.scala) | [JpegIdct.scala](designs/jpeg-idct/chisel/JpegIdct.scala) | [README](toolchains/chisel/README.md) |
| SpinalHDL | Scala-embedded | [Ring.scala](designs/ring/spinalhdl/Ring.scala) | [Riscv.scala](designs/riscv/spinalhdl/Riscv.scala) | [Uart.scala](designs/uart/spinalhdl/Uart.scala) | [JpegInput.scala](designs/jpeg-input/spinalhdl/JpegInput.scala) | [JpegIdct.scala](designs/jpeg-idct/spinalhdl/JpegIdct.scala) | [README](toolchains/spinalhdl/README.md) |
| DFHDL (DFiant) | Scala 3-embedded, multi-abstraction | [Ring.scala](designs/ring/dfhdl/Ring.scala) | [Riscv.scala](designs/riscv/dfhdl/Riscv.scala) | [Uart.scala](designs/uart/dfhdl/Uart.scala) | [JpegInput.scala](designs/jpeg-input/dfhdl/JpegInput.scala) | [JpegIdct.scala](designs/jpeg-idct/dfhdl/JpegIdct.scala) | [README](toolchains/dfhdl/README.md) |
| Amaranth | Python-embedded | [ring.py](designs/ring/amaranth/ring.py) | [riscv.py](designs/riscv/amaranth/riscv.py) | [uart.py](designs/uart/amaranth/uart.py) | [jpeg_input.py](designs/jpeg-input/amaranth/jpeg_input.py) | [jpeg_idct.py](designs/jpeg-idct/amaranth/jpeg_idct.py) | [README](toolchains/amaranth/README.md) |
| MyHDL | Python-embedded | [ring.py](designs/ring/myhdl/ring.py) | [riscv.py](designs/riscv/myhdl/riscv.py) | [uart.py](designs/uart/myhdl/uart.py) | [jpeg_input.py](designs/jpeg-input/myhdl/jpeg_input.py) | [jpeg_idct.py](designs/jpeg-idct/myhdl/jpeg_idct.py) | [README](toolchains/myhdl/README.md) |
| PyMTL3 | Python-embedded | [ring.py](designs/ring/pymtl3/ring.py) | [riscv.py](designs/riscv/pymtl3/riscv.py) | [uart.py](designs/uart/pymtl3/uart.py) | [jpeg_input.py](designs/jpeg-input/pymtl3/jpeg_input.py) | [jpeg_idct.py](designs/jpeg-idct/pymtl3/jpeg_idct.py) | [README](toolchains/pymtl3/README.md) |
| Hardcaml | OCaml-embedded | [ring.ml](designs/ring/hardcaml/ring.ml) | [riscv.ml](designs/riscv/hardcaml/riscv.ml) | [uart.ml](designs/uart/hardcaml/uart.ml) | [jpeg_input.ml](designs/jpeg-input/hardcaml/jpeg_input.ml) | [jpeg_idct.ml](designs/jpeg-idct/hardcaml/jpeg_idct.ml) | [README](toolchains/hardcaml/README.md) |
| ROHD | Dart-embedded (Intel) | [ring.dart](designs/ring/rohd/ring.dart) | [riscv.dart](designs/riscv/rohd/riscv.dart) | [uart.dart](designs/uart/rohd/uart.dart) | [jpeg_input.dart](designs/jpeg-input/rohd/jpeg_input.dart) | [jpeg_idct.dart](designs/jpeg-idct/rohd/jpeg_idct.dart) | [README](toolchains/rohd/README.md) |

Infrastructure: [OSS CAD Suite](toolchains/oss-cad-suite/README.md) (Yosys + yosys-slang, Verilator, GHDL),
[OpenSTA](toolchains/opensta/README.md), [sky130 cells](toolchains/sky130/README.md).

## Usage

Linux x86-64; no root needed. Needs `bash`, `curl`, `git`, `python3` (with `venv`), `unzip`, and a C/C++
toolchain for the Verilator testbench builds.

```bash
bin/install                    # Install all toolchains into tools/ (or: bin/install chisel clash ...)
bin/compare ring               # Build, simulate, synthesize and measure all ring implementations
bin/compare ring veryl --no-record   # One HDL, without updating designs/ring/RESULTS.md (outputs in build/)
bin/report                     # Charts, CSVs and the web page, from recorded results (needs `bin/install report`)
source bin/env                 # Put the installed tools on your PATH, for interactive use
```

## Report

`bin/report` builds `build/report/` from the committed results and feature assessments: `data/*.csv`,
`charts/*.svg` (with their Vega-Lite specs, `*.vl.json`), and `site/index.html`, a self-contained page with the
feature matrix and learning curve, a tab per design (interactive charts, the implementations' core code side by
side, the results table), and the analysis. `.github/workflows/report.yml` publishes the page to GitHub Pages on each push to `main`.

Languages are characterized on the dimensions defined in [features.toml](features.toml) (generic transport, timing
abstraction, validity/flow control, declaration burden, elaboration power, type safety, implicit clocking, clock
gating, native simulation; plus paradigm and replication style), with each HDL's ratings, mechanisms and evidence in
`toolchains/<hdl>/features.toml`, along with a learning-curve assessment (days to become productive from scratch and from the
HDL's base language; vocabulary, grammar and concepts, base-language vs new). Where a design can demonstrate a
feature, a variant implementation does (e.g. `designs/ring/<hdl>@generic/`, the ring as a payload-generic
component, and `@low-power`, with clock gating).

Installing everything takes ~2 hours (mostly building LiveHD for Pyrope, Clash, and the Spade compiler) and
~18 GB in `tools/`
(gitignored: `rm -rf tools` uninstalls). Each toolchain's README gives its own size, time and gotchas.

## Layout

```
designs/<design>/
   SPEC.md                 Behavior and the testbench interface (<design>_dut)
   tb/                     Shared self-checking testbench
   <hdl>/                  Implementation (+ adapter.sv, where the language can't make <design>_dut itself)
   <hdl>@<variant>/        Variant implementations (see SPEC.md "Variants")
   design.toml             (Drop-in designs) the host module the implementations replace, and the clock
   RESULTS.md, results.json   Generated by bin/compare
   ai-reports/, ai-effort.json   The AI agents' reports and effort data (METRICS.md "Working with an AI")
toolchains/<hdl>/
   install.sh, build.sh    Pinned install into tools/; compile an implementation to Verilog
   README.md               What we learned: install, use, gotchas, notes for Makerchip
   features.toml           The HDL's ratings against features.toml (the taxonomy)
hosts/                     Existing Verilog designs that drop-in designs plug into (vendored, unmodified)
flow/                      bin/compare and bin/report implementations; metric definitions in METRICS.md
ANALYSIS.md                What the comparisons show, across designs
DISTINCTIVE.md             What each HDL uniquely contributes: properties held by one or a few languages
diagnostics/               The same seeded bugs in each HDL: what each toolchain reports, and where
bugs/                      Real bugs from an open-source SystemVerilog core, judged for each HDL (bugs/SPEC.md)
THIRD_PARTY.md, licenses/  Third-party content (core_jpeg, riscv-tests, compiler library code) and its licenses
```

[MAKERCHIP.md](MAKERCHIP.md) collects lessons for supporting these HDLs in [Makerchip](https://makerchip.com).
Agent skills (for Claude Code and GitHub Copilot) are in `.agents/skills/`: `hdl-comparison-dev` (working on this
repo: adding HDLs, implementations and designs) and `hdl-toolchains` (installing and using these HDL compilers
elsewhere).

## License

This project's own content is dedicated to the public domain under [CC0 1.0](LICENSE). Third-party content (the
core_jpeg decoder, riscv-tests program images, compiler library code in the generated-Verilog snapshots) keeps its
own licenses: [THIRD_PARTY.md](THIRD_PARTY.md).

## Possible next steps

[ROADMAP.md](ROADMAP.md) proposes the next designs (targeted ones for pipelining, state machines, memories, encoding
and parameterization; larger ones such as an RV32I core) and methodology (latency-insensitive specs, parameter
sweeps, power scenarios). Also:

- More HDLs: e.g. Kôika (rule-based, Coq), Blarney (Haskell, BSV-like), Anvil (timing-safe), Calyx (IR),
  PipelineC's Python front end (Pypeline), and commercial HLS (Catapult, Vitis) for contrast.
- `@valid-bit`-style variants exploring where idiomatic code costs area (XLS, Kanagawa, DFHDL's dataflow domain).

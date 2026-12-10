---
name: hdl-toolchains
description: 'Installing and using compilers for HDLs other than (System)Verilog: TL-Verilog, VHDL, Veryl, Bluespec, Chisel, SpinalHDL, DFHDL, Amaranth, MyHDL, PyMTL3, Clash, Spade, Hardcaml, ROHD, Pyrope, Silice, PipelineC, XLS, Kanagawa, Filament, to get Verilog for simulation (e.g. Verilator, Makerchip) or synthesis (Yosys). Use when setting up or invoking one of these toolchains, here or in another project, or diagnosing its install/compile problems.'
---

# HDL toolchains

Working, pinned, root-free recipes live in this repo (hdl-apples-to-apples), one directory per HDL:

- `toolchains/<hdl>/install.sh`: install into a prefix (here `tools/`, via `bin/env`'s variables: `CARGO_HOME`,
  `CABAL_DIR`, `COURSIER_CACHE`, ...). Read it as the recipe; adapt the prefix elsewhere.
- `toolchains/<hdl>/build.sh <src_dir> <out_dir>`: the compile command(s), source to Verilog.
- `toolchains/<hdl>/README.md`: install gotchas, output conventions (port naming, reset polarity, struct
  packing), quirks, and integration notes. **Read it before debugging a toolchain problem**: most problems hit so
  far are recorded there.
- `designs/ring/<hdl>/`: a small, verified, idiomatic example per HDL, including how it makes its component a
  plain Verilog module with given port names (its module tier; an `adapter.sv` only where the language can't).

## Quick reference

| HDL | Install (what install.sh does) | Compile to Verilog |
|---|---|---|
| TL-Verilog | `pip install sandpiper-saas` (cloud compile) | `sandpiper-saas -i x.tlv -o x.sv --outdir out` |
| VHDL | OSS CAD Suite (GHDL) | `ghdl --synth --std=08 --out=verilog x.vhd -e top > x.v` |
| Veryl | release binary | `veryl build` (project with `Veryl.toml`) |
| Bluespec | release tarball (`bsc`; put its own `bin/` on PATH, don't symlink) | `bsc -verilog -u -vdir out X.bsv` |
| Chisel | scala-cli binary (fetches JDK, Chisel, firtool) | `scala-cli run dir -- out` (Main calls `ChiselStage.emitSystemVerilogFile`) |
| SpinalHDL | scala-cli binary | `scala-cli run dir -- out` (Main calls `SpinalConfig(...).generateVerilog`) |
| Amaranth | `pip install 'amaranth[builtin-yosys]'` | `python x.py` (calls `amaranth.back.verilog.convert`) |
| Clash | ghcup → GHC + cabal → build `clash-ghc` in a cabal project (~12 min) | `clash --verilog X.hs` with the project's GHC environment |
| Spade | rustup → cargo install swim; build the compiler once | `swim build` (or `swim --override-compiler <checkout> build`) |
| Hardcaml | static opam → OCaml switch → `hardcaml`, `ppx_hardcaml` | dune executable calling `Rtl.print Verilog` |
| Pyrope | Bazel source build of LiveHD's `lhd` (~1 h, GCC 15 from conda) | `lhd compile x.prp --top x --emit verilog:x.v` |
| DFHDL | scala-cli (Scala 3) | `scala-cli run dir` (top named by `//> using mainClass`; output under `sandbox/<Top>/hdl/`) |
| MyHDL, PyMTL3 | `pip install myhdl` / `pymtl3` | Python script calling `convert()` / the translation pass |
| ROHD | Dart SDK zip; `dart pub get` | `dart compile kernel` + `dart run x.dill` (much faster than `dart run x.dart`) |
| Silice | CMake source build (needs a JDK for ANTLR) | `silice --export Top x.si` with the bare framework |
| PipelineC | git checkout (Python) + GHDL | `pipelinec x.c --comb --no_synth`, then `ghdl --synth` to Verilog (its own `--verilog` takes ~30 s) |
| XLS | release tarball | `ir_converter_main` → `opt_main` → `codegen_main` (pipeline options belong to the design) |
| Kanagawa | release tarball | `kanagawa --base-library ... --import-dir ...`; output needs its SV runtime |
| Filament | `cargo install` from source (pinned commit) | `filament x.fil` (z3 from the OSS CAD Suite) |

## Common pitfalls

- Default resets differ: SpinalHDL and Clash's `System` domain default to **asynchronous** reset; Bluespec uses
  active-low `RST_N`; Amaranth (and MyHDL's `@always_seq`) reset every register unless told otherwise; DFHDL
  registers without `init` hold during reset (an enable per flop) unless in a no-reset domain; XLS resets all state;
  Kanagawa runs its own multi-cycle reset sequence.
- Sequential per-cycle semantics (Pyrope, PipelineC, Kanagawa, Silice): reading a register after writing it in the
  same cycle gives the new value; snapshot old values before updating a structure whose elements feed each other.
- Generated port names flatten bundles/vectors (`io_in_0_bits_dest`, `inp__0__payload`, `in_0_put`); struct
  packing order varies (Bluespec/Clash: first field in MSBs; Amaranth: LSBs).
- Generated SV may exceed Yosys's native parser; read it with yosys-slang (`yosys -m slang`, `read_slang`).
- Embedded DSLs (Chisel, SpinalHDL, Amaranth, Clash, Hardcaml) run user code to compile: sandbox untrusted
  sources.
- Option/Maybe-typed values compile to `'x` payloads that open-source synthesis doesn't exploit (see
  `METRICS.md`).

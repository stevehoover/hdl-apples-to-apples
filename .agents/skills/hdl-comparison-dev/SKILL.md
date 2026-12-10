---
name: hdl-comparison-dev
description: 'Working in the hdl-apples-to-apples repo: adding an HDL (toolchain install/build scripts and notes), adding an implementation of a design, adding a new design, running bin/compare, and the conventions that keep comparisons apples-to-apples. Use for any change to this repo''s designs, toolchains or flow.'
---

# Developing hdl-apples-to-apples

The repo compares HDLs by implementing the same designs in each, verifying them with one shared testbench, and
measuring them with one flow. `README.md` describes the layout and usage; `METRICS.md` defines the metrics. This
skill is the primary home of the conventions below.

## Adding an HDL

1. **`toolchains/<hdl>/install.sh`**: installs into `tools/` (gitignored), sourcing `bin/env` (which provides
   `a2a_fetch` and `a2a_pip`, and points toolchain homes like `CARGO_HOME`, `CABAL_DIR` and `COURSIER_CACHE`
   into `tools/`; add any new ones there). Rules: no sudo; pin versions (or commits) in variables at the top;
   idempotent (exit early if installed); put executables in `tools/bin` or a directory `bin/env` adds to PATH.
   Prefer prebuilt release binaries, then language package managers, then source builds. Run it via
   `bin/install <hdl>` (logs to `tools/logs/<hdl>.log`).
2. **`toolchains/<hdl>/build.sh <src_dir> <out_dir>`**: compiles an implementation directory to Verilog/SV in
   `<out_dir>/gen/` (files that are only `` `include``d go in `<out_dir>/gen/include/`), keeps any intermediates
   in `<out_dir>/work/`, and writes a one-line tool version to `<out_dir>/version.txt`. Both directories are
   fresh for each build, so builds can't reuse each other's work (the timed build must compile from scratch;
   dependency caches in `tools/` may be warm). Keep it generic across designs: conventions (e.g. "the generator
   takes the output directory as its argument") go in the implementation, not per-design logic in the script.
3. **`toolchains/<hdl>/README.md`**: the primary record of what was learned, in these sections:
   - Header: one paragraph on the language (paradigm, host language, license, maturity) with links.
   - **Install**: what `install.sh` does, prerequisites, download size/install time, disk use, and every gotcha
     hit getting it working (they're the valuable part).
   - **Use**: compile commands, output characteristics (port naming/flattening, readability, extra files), and
     quirks.
   - **Makerchip integration notes**: what native compile support in Makerchip (server-side compile, and in the
     VS Code extension) would need: runtime dependencies and size, compile latency (cold/warm), whether
     compiling runs arbitrary user code (embedded DSLs do: sandboxing needed), network needs, error-message
     quality and source mapping (can errors/waveforms point back to the source?), and multi-file/library story.
4. Add the HDL to the README's HDL table.

5. **`toolchains/<hdl>/features.toml`**: the HDL's assessment against the taxonomy in `features.toml` (read its
   level definitions). Format:

   ```toml
   name = "Chisel"              # Display name
   kind = "embedded"            # A value of [[categorical]] kind
   host = "Scala"               # Host language (embedded DSLs only)
   paradigms = ["generator"]    # Values of [[categorical]] paradigms (and replication, likewise)
   replication = ["host-loop"]
   links = { home = "https://www.chisel-lang.org", repo = "https://github.com/chipsalliance/chisel" }

   [features.payload-generic]   # One table per [[feature]] id
   level = 1
   how = "class Ring[T <: Data](gen: T)"   # The mechanism, briefly (code-ish)
   note = "..."                 # One or two sentences: why this level, caveats
   evidence = "designs/ring/chisel@generic/Ring.scala"   # Repo path or URL (docs) supporting the rating
   ```

   Add a `[learning]` table too, with the fields defined in `features.toml` `[learning.fields]` (vocabulary,
   grammar and concepts, base-language and new, counted from grammars/APIs as the field definitions say; the new
   grammar rules and concepts listed; and days for both scenarios, anchored on SystemVerilog at 10 days from
   scratch), and an `[ecosystem]` table rating each `[[ecosystem]]` dimension, with the compiler's codegen options.

   Rate from documentation and experience implementing the ring; when unsure between two levels, take the lower
   and explain in `note`.

## Adding an implementation of a design

`designs/<design>/<hdl>/` (directory named after the toolchain) holds:

- The design source, written as a fluent user of the language would (its idioms, standard library and naming
  conventions), not transliterated from another implementation. Read the design's `SPEC.md` first: behavior must
  match cycle for cycle. Include generator boilerplate the language needs (e.g. a `main` that emits Verilog);
  it counts toward "total" metrics.
- `BEGIN-CORE` / `END-CORE` comment lines around the design's logic, and `BEGIN-COMPONENT` / `END-COMPONENT`
  around the component containing it (`METRICS.md` "Code tiers").
- The module the testbench instantiates (`<design>_dut`, or a drop-in design's host module) with the spec's ports,
  made by the language's own means (naming, clock/reset settings, a wrapper in the language), so its cost is
  measured. An `adapter.sv` only for what the language can't do; it's counted.
- Build settings the toolchain needs (e.g. `swim.toml`, `Veryl.toml`), kept minimal (counted).

Follow the SystemVerilog implementation's microarchitectural choices wherever they're the designer's, not the
language's, and document language-forced differences (`METRICS.md` "Interpreting synthesis differences"). Pitfalls
for implementers and reviewers: write updates with a hold path (`if (c) x <= x + 1`, not `x <= x + c`, and read a
register file's old value plus a bypass, not its write mux), or synthesis infers no enable to clock-gate; hold
registers whose value won't be used rather than loading don't-cares; reset control state only, not data.

Variants (`designs/<design>/<hdl>@<variant>/`, built with the same `toolchains/<hdl>/build.sh`) are described in
the design's `SPEC.md`.

Iterate with `bin/compare <design> <hdl> --sim-only` (build and RTL simulation only), then validate with
`bin/compare <design> <hdl> --no-record` (it writes `build/<design>/<hdl>/result.json`; logs and outputs are in
`build/<design>/<hdl>/`, `verilate.log`/`sim.log` for testbench failures), then record with
`bin/compare <design> <hdl>` (or `--from-build`, to record the last `--no-record` result without rerunning).
Running several `bin/compare` processes concurrently is safe only with `--no-record` or `--sim-only`, and skews
build times, so record final results from a serial run.

When AI agents write implementations, keep their final reports in `designs/<design>/ai-reports/` and regenerate
`ai-effort.json` with `flow/ai_effort.py` from the session transcripts; for comparable effort data, give every agent
the same prompt and materials (`METRICS.md` "Working with an AI").

Metrics count source files by extension (`flow/metrics.py` `LANGS`; add new languages' comment syntax there).

## Adding a design

`designs/<design>/` needs `SPEC.md` (behavior precise enough for cycle-equivalence, plus the flat
`<design>_dut` interface) and `tb/*.sv`: a self-checking testbench whose top module is named after its file,
instantiates the DUT as `dut`, uses `` `timescale 1ns/1ps`` with a 10 ns clock, dumps the DUT's ports to the
VCD named by `+vcd=<file>` (all its nets with `+vcdall`, which gate-level power uses; for a long test, only during
the power workload), and prints a line starting `PASS` or `FAIL` (a `PASS` line may add `key=value` measurements,
recorded as `tb_metrics`). Test data files go in `tb/`, located with the `+tbdir=<dir>` the flow passes. `RESULTS.md`/`results.json` are
generated. A drop-in design (replacing a module of existing Verilog under `hosts/`) also has a `design.toml`
(`dropin`, `clock`; see `flow/compare.py` `config()`); its testbench's top is the `tb/` file named `*_tb`, and the
flow compiles the host's other files with it. One replacing several modules names a measurement top (`top`, in
`<top>.sv` in the design's directory) that instantiates them all. A variant with a `tb@<variant>/` uses that
testbench instead. Qualitative findings go in the root `ANALYSIS.md` (one analysis across all designs, citing each design's
evidence), and the design's report tab takes its title and summary from `SPEC.md`'s heading and first paragraph.

## Report

`bin/report` (`flow/report.py`) regenerates `build/report/` (CSVs, SVG charts, `site/index.html`) from the
recorded `results.json` files and the `features.toml` files; run it after recording. Charts follow the dataviz
conventions noted in `flow/report.py` (palette validated for light and dark; one hue per measure; categorical
color only for implementation kind). New charts go in `charts()` there.

## Gotchas

- Synthesis reads all generated files with yosys-slang (`read_slang`), so generated SV needs no conversion.
- Verilator lint warnings are disabled for generated code; real errors are in `verilate.log`.
- Power uses every net's switching activity from gate-level simulation of the netlist (`METRICS.md`), so a design
  whose netlist fails gate sim has no power figure.

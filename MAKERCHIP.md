# Notes for Makerchip support of other HDLs

Cross-HDL lessons for adding non-TL-Verilog HDLs to Makerchip, both native compilation (server-side, like
SandPiper) and local use from the Makerchip VS Code extension. Per-HDL details are in each
`toolchains/<hdl>/README.md` ("Makerchip integration notes"); this file draws the common threads.

## The common path: HDL → (System)Verilog → Verilator

Every HDL here has a compiler that emits Verilog or SystemVerilog, which Verilator then simulates as Makerchip
already does for SandPiper's output. So "supporting an HDL" is mostly: run its compiler, feed the output (plus
any runtime library files) into the existing Verilator flow, and map errors and signal names back to the source.
VHDL is the exception that loses the most (GHDL synthesizes to a netlist-like Verilog; see
`toolchains/vhdl/README.md`).

## Kinds of compilers

| Kind | HDLs | Compile runs user code? | Footprint | Typical build |
|---|---|---|---|---|
| Standalone compiler | Veryl, Bluespec, VHDL (GHDL), Spade, Pyrope (LiveHD), Filament, XLS, Kanagawa, TL-Verilog (SandPiper) | No, except Silice (Lua preprocessor) and Filament `generate` blocks | 1 binary or a few, 4 MB (Silice) to 250 MB (LiveHD); Spade's and LiveHD's source builds take GBs | 0.03-2 s |
| Host-language subset | Clash (Haskell), PipelineC (C) | Clash: yes (Template Haskell, plugins); PipelineC: no (only `cpp`) | 4.6 GB (GHC + packages); 40 MB + GHDL | 3-10 s |
| Embedded DSL, JVM | Chisel, SpinalHDL, DFHDL | Yes (Scala) | ~1 GB (JDK, Scala, libs, firtool) | 3-12 s cold |
| Embedded DSL, other | Amaranth, MyHDL, PyMTL3 (Python), Hardcaml (OCaml), ROHD (Dart) | Yes | 1-21 MB (Python), 1.7 GB (Hardcaml), 0.8 GB (ROHD) | 0.2-4 s |

- **Security**: embedded DSLs are programs that print hardware; compiling one runs arbitrary user code with file
  and network access. Server-side, they need real sandboxing (containers with no network, resource limits,
  gVisor/Firecracker), not just a subprocess. Some standalone compilers also execute code: Silice's Lua
  preprocessor has `os`/`io`; Filament's `generate` blocks run external tools; DFHDL can pull a tools container;
  `cpp` (PipelineC) includes any readable file. Locally (the VS Code extension), the user's machine runs it, as
  with any build.
- **Latency**: JVM-, GHC- and Dart-based builds are dominated by startup and compiling the generator (3-12 s).
  Persistent compilers cut rebuilds to ~1 s (scala-cli's Bloop, GHCi, Dart's resident front end `dart run -r`).
  Python DSLs and most standalone compilers are already interactive-speed; Kanagawa (~2 s) and TL-Verilog (cloud
  round trip) are in between.
- **Install**: all install per-user without root (see `toolchains/*/install.sh`), from 1 MB (MyHDL) to several GB
  (Clash; Spade's Rust toolchain; LiveHD's ~1 hour Bazel build). For a hosted service, prebuilt container images
  per HDL are the practical unit; for the extension, on-demand install scripts like these, or a dev container.
- **In-browser**: the Python DSLs (Amaranth with its WebAssembly Yosys; MyHDL; possibly PyMTL3) could run under
  Pyodide; Silice has a WebAssembly build (YoWASP); Spade builds to wasm32.
- **Timing outside the source**: XLS's pipelining lives in codegen options (here `codegen.flags`), and
  PipelineC's automatic pipelining needs synthesis-in-the-loop timing feedback (minutes, a batch job). An
  integration needs a per-design place for such options and a way to show the resulting schedule.
- **Runtime libraries**: some outputs need the compiler's Verilog libraries on the simulator's file list
  (Bluespec's `lib/Verilog`, Kanagawa's SV runtime, DFHDL's `dfhdl_defs.svh`).

## Mapping back to source (errors, waveforms, VIZ)

| HDL | Mechanism in generated code |
|---|---|
| TL-Verilog | `` `line `` directives; SandPiper's signal naming |
| Veryl | Source maps (`*.sv.map`), names preserved |
| Chisel | `// @[File.scala line:col]` locators (unless `-strip-debug-info`), Scala `val` names |
| Amaranth | `src` attributes (file:line) in the Verilog |
| Spade | `src` attributes (file:line,col) on every expression's wire; type info for a type-aware waveform plugin |
| Clash | Some Haskell binder names, many generic (`c$app_arg_2`, `result_0`); no line info |
| Bluespec | Rule/method names; `-keep-fires` keeps `CAN_FIRE_`/`WILL_FIRE_` scheduling signals |
| SpinalHDL, VHDL (GHDL) | Names only (partially, for GHDL) |
| Pyrope (LiveHD) | Operator-derived names (`mux_60`); JSON diagnostics with source spans |
| Hardcaml | Port names from interface records; internal nets numbered (`_68`) unless named with `--` |
| Kanagawa | `// file.k:line:col` comment per statement and `RtlMap.json`; signals per basic block and pipeline stage |
| XLS | `--output_verilog_line_map_path` maps generated lines to DSLX lines |
| PipelineC | Signal names embed the C line and column |
| PyMTL3 | Source names kept; each update block's Python source quoted with file:line |
| Silice, MyHDL, ROHD, DFHDL, Filament | Names (systematically derived, for Silice); no line mapping |

Makerchip's TL-Verilog-specific features (VIZ, `$ANY`-aware waveform hierarchy, pipeline views) depend on
SandPiper's naming conventions. For other HDLs, waveforms would be organized by the generated module/signal
hierarchy, which, apart from Veryl and SV, rarely mirrors the source's structure (bundles and vectors are
flattened to `io_in_0_bits_dest`-style names).

## Ports and conventions to normalize

Each compiler names and shapes ports differently (`clock`/`clk`/`CLK`, active-low `RST_N`, packed structs with the
first field in MSBs or LSBs, BSV `EN`/`RDY` handshakes). Each implementation's module tier (outside its
`BEGIN-COMPONENT` region, plus the few remaining `adapter.sv` files) shows how its language produces given ports. A
Makerchip integration would want a per-HDL top-level convention matching Makerchip's `top` module interface
(`clk`, `reset`, `cyc_cnt`, `passed`, `failed`).

## TL-Verilog/SandPiper findings from the comparisons

Not about other HDLs, but surfaced by comparing with them (details in `ANALYSIS.md`):

- **Retained state defeats synthesis enable inference.** SandPiper emits `$RETAIN` state as a recirculating mux
  (`value_a4 = wr ? data : value_a5`) whose output also feeds same-cycle consumers, so Yosys doesn't infer enable
  flops; on the RISC-V core's register file, synthesis then inserted 1 clock gate instead of ~35, and power with
  tool clock gating was 8.7 mW instead of ~4.5. Writing the register file as when-conditioned state (`?$wr`,
  `<<1$Value`) with an explicit bypass fixed it (4.99 mW), at +41 tokens; emitting `$RETAIN` state in enable form
  (`if (wr) q <= d`, with the mux only on the consumer side) would let any synthesis tool gate it as written.
- **Clock gating is on by default** (`--clkGate`) when a design has when-conditions, which instantiates a
  `clk_gate` module the user must supply; the base RISC-V implementation uses `--clkAlways` so its results are
  comparable with ungated designs.
- **Sigils cost LLM tokens**: TL-Verilog's RISC-V core is second-smallest of 21 HDLs in non-whitespace characters
  (1% behind Silice) but third in LLM tokens, as notation like `|cpu>>1$rd` tokenizes into many pieces (the ring: smallest in both).
  This is a cost an AI pays reading and writing TL-Verilog, alongside its scarcity in training data.

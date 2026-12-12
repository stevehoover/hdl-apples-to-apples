# Metrics

How `bin/compare` (`flow/compare.py`) measures each implementation. All numbers are for the design as
specified (e.g. the ring at N=4, W=16).

## Code

Counted over all of the implementation's source files (`flow/metrics.py` `LANGS`), adapters included, and its
build settings files (`SETTINGS`: `Veryl.toml`, `swim.toml`, `dune`, `pubspec.yaml`, XLS's `codegen.flags`,
PipelineC's `pipelinec.args`; not lock files or formatter settings), after removing comments:

- **Lines**: non-blank lines.
- **Chars**: non-whitespace characters: how much is written, independent of formatting.
- **Tokens**: LLM tokens (OpenAI's open `o200k_base` tokenizer via `tiktoken`, as a proxy; Claude's isn't public)
  of the code with each line's whitespace normalized: what reading or writing the code costs an AI. Familiar
  notation tokenizes compactly and novel notation (sigils, unusual operators) into more pieces, so tokens reflect
  a language's exposure in training data as well as its size; compare with chars to separate the two.
- Each is measured for three nested tiers ("Code tiers", below): **core** (the logic), **component** (the logic as
  an instantiable component of its own language) and **total** (the module the testbench instantiates).

Code size is a proxy for effort and clarity, not a measure of either. Read the code (and `ANALYSIS.md`).

### Code tiers

Every design delivers a Verilog module with a given name and ports (`<design>_dut` unless its `design.toml` names
another, or for a drop-in design the module it replaces). Implementations measure three tiers, each containing the one before:

- **Core** (`BEGIN-CORE`/`END-CORE` regions): the design's logic ("Core regions", below). The primary measure of a
  language's compactness.
- **Component** (`BEGIN-COMPONENT`/`END-COMPONENT` regions, which must contain every core region): the design as
  a fluent user would make it instantiable from the same language, with the language's natural interface
  (bundles, records, streams, vectors, parameters; for TL-Verilog, a macro), whatever the testbench's port
  conventions: its definition and interface declarations, the types, helpers and imports it uses, and its core.
- **Total** (whole files): the module. Beyond the component, whatever makes it the required Verilog module: a
  wrapper that names and flattens ports or adapts clocks and resets (in the language where it can, else an
  `adapter.sv`), naming and clock/reset settings, generator code (e.g. a `main` emitting Verilog), build settings
  files, and in a `@generic` variant, the instantiation at the spec's parameters.

An `adapter.sv` is only for what the language can't do itself (e.g. fixed clock or port names). Where the
component already is the module a fluent user would write (e.g. a SystemVerilog module with the spec's ports), the
component tier is nearly the whole file.

Designs composed of sub-blocks (the JPEG designs' stages, RAMs and FIFOs) also mark **stitching**
(`BEGIN-STITCH`/`END-STITCH` regions, within the core): code that only composes sub-blocks, not logic. That's an
internal sub-block's interface (its module header and port declarations, or the language's equivalent: a bundle, a
record of ports, a macro's parameter list), the declarations of signals that only connect sub-blocks, and
instantiations with their connections. It's reported as part of the core, and separately: what a language's
modularity costs in code.

They also mark **library** code (`BEGIN-LIBRARY`/`END-LIBRARY` regions, within the core, apart from stitching):
the implementation of a generic, design-independent building block that a standard library could provide, such as a
RAM built from registers or a FIFO, inline or as its own module (interface included). Where the language has a
primitive for it (e.g. an array that infers a memory) or its standard library provides it, there is none; only the
use remains (its instantiation is stitching). It's reported as part of the core, and separately: what a language
and its libraries spare a designer.

### Core regions

Each implementation marks its core between `BEGIN-CORE` and `END-CORE` comment lines (several regions are fine; the
report's code cards show them together, `⋮` marking elided code). So that cores compare like for like, they include:

- The design's own type definitions (e.g. a packet struct, bundle or record) and constants derived for its logic,
  including tables computed at elaboration and the code computing them (e.g. the decoder's Huffman tables).
- Its state (register and memory declarations) and logic, including replication constructs (loops, generate blocks,
  replicated scopes) with their headers and closers.
- Logic that drives the top's ports (e.g. `in_ready = !up`).
- In a design composed of sub-blocks, everything inside the top: each internal sub-block's definition with its
  interface, and its instantiations and connections, marked as stitching where they only compose and as library
  code where they're a generic building block ("Code tiers"). A sub-block reused from another design (e.g. the
  decoder's stages) keeps its logic as core; its interface, once the design's top, becomes stitching.

They exclude:

- The top's module/component/entity header and port declarations (including interface bundles declared for its
  ports), imports and package boilerplate, and generator code that only emits Verilog (e.g. a `main`).
- Pure wiring between the top's ports and internal signals: connections, slicing or packing without logic (e.g.
  `out_valid = exit`).
- In a `@generic` variant, the instantiation of the generic component at the spec's parameters (module tier).

## Toolchain

- **Build (s)**: wall time of `toolchains/<hdl>/build.sh`, source to Verilog, with warm dependency caches but no
  reuse of a previous build's intermediates (the build runs twice and the second is timed). Includes process
  startup (JVM, GHC, Python) and, for TL-Verilog, a network round trip to the compile service. Noisy (±30%):
  compare orders of magnitude, and record results with nothing else running (`bin/compare` defaults to `-j 1`).
- **Generated lines / chars / tokens**: the size of the generated Verilog/SV, measured like source code, counting
  only modules reachable from the top (some compilers emit unused library modules) and excluding source-mapping
  metadata (`` `line `` directives and `(* ... *)` attributes such as `src` locations), so that size measures the
  logic as written out, not debug annotations. Builds use each compiler's defaults, plus options that only add
  source locations (they cost nothing here) and minus simulation-only debug output; each HDL's choices and other
  options are in its `features.toml` `[ecosystem] codegen`.

## Generated (intermediate) Verilog

Every HDL here compiles to Verilog/SystemVerilog, which is what simulators, synthesis and debuggers see:

- **Dialect**: SystemVerilog if the output uses SV-only constructs (`logic`, `always_ff`, structs, ...), else Verilog.
- **Modules**: module definitions in the output (some compilers emit helper or library modules).
- **Source mapping**: mechanisms in the output that point back to the implementation's own source files:
  `` `line`` directives, `src` attributes, comment locators (e.g. `@[Ring.scala 12:3]`), or source maps. (Locations
  in an intermediate language, such as PipelineC's VHDL, don't count.)
- **Lint warnings**: Verilator `-Wall` warnings located in the generated files.
- **Gen. cells, as generated / optimized**: Yosys word-level cells (`$mux`, `$eq`, `$dff`, ...) after elaborating
  the generated Verilog (`proc; flatten; opt_clean`), and after generic optimization (`opt -full`): the structural
  size of the output, and how much of it is redundancy that synthesis must clean up. These describe the generated
  code, not the hardware: implementations with different counts here typically synthesize to identical netlists
  (compare the sky130 columns). **Named wires**: public (non-generated-name) wires after elaboration.
- **Flop bits: reset / enable** (Reset flops, Enable flops in the report): of the flip-flop bits Yosys infers from
  the generated RTL, those with a reset it recognizes (a constant loaded when reset is asserted) and those with a
  load enable. Resets cost logic in an ASIC (sky130 has no synchronous-reset flip-flops) but are often unneeded for
  data registers; FPGAs initialize every flip-flop at configuration, so their flows often omit resets altogether.
  Enable flops are larger than plain ones, but they're what clock gating converts.
- **Names preserved (%)**: of the core's signal-like identifiers (lowercase-initial, excluding keywords and library
  names), the share appearing within identifiers of the generated code. A heuristic for how recognizable the
  source's names are in waveforms and netlists.
- **Verilate (s)**: Verilator build time of the testbench with the generated code (a full build each time).

## Simulation

- **Sim**: `PASS` if the design's shared testbench (Verilator 5, `designs/<design>/tb/`) finds the generated
  Verilog cycle-equivalent to the spec's behavioral model (the ring), or runs every program correctly in the spec's
  cycle counts (the RISC-V core).
- **Bench cycles**: measurements a testbench reports as `key=value` on its `PASS` line (recorded as `tb_metrics`):
  here, the RISC-V benchmark program's cycle count, which the pinned microarchitecture makes equal for all.

## Synthesis (Yosys, via yosys-slang)

Generated code is read with `read_slang --no-implicit-memories` (arrays become registers; designs whose RAMs need
memory inference set `memories = true` in `design.toml`, and the flow has no SRAM macros, so RAMs are flip-flops) and with `SYNTHESIS` defined, so code may instantiate sky130
cells, such as a clock gate, under `` `ifdef SYNTHESIS``.

- **sky130 cells / area (µm²) / flops**: `synth -flatten -nofsm`, `dfflibmap` and `abc` to the SkyWater sky130
  `sky130_fd_sc_hd` library (typical corner), then fanout buffering: every net with more than 16 cell inputs, except
  clocks, gets a tree of `buf_4` cells driving at most 16 each (`flow/fanout.py`, the stand-in for a physical flow's
  design repair; counted in cells and area). No placement or routing. Without FSM extraction (`-nofsm`): Yosys
  recodes only the state registers it happens to recognize, depending on incidental code shape, and the recoded
  registers lose their enables, so clock gating can't use them; state encodings are each implementation's own.
- **iCE40 LUTs**: `synth_ice40` 4-input LUT count (without `SYNTHESIS` defined, so behavioral models are used).
  Blank for designs with explicit (latch-based) clock gates, which iCE40 can't implement; FPGA flows use clock
  enables instead.
- **Clock gates**: clock-gate cells (`sky130_fd_sc_hd__dlclkp`) the design itself creates.
- **Tool-gated area / power**: the same synthesis plus Yosys `clockgate`, which turns groups of enable flops into
  clock-gate cells (the flow's stand-in for a commercial tool's automatic clock gating). It shows what a design's
  enables are worth as clock gates, independent of how the language expresses them.

## Timing and power (OpenSTA, sky130 netlist)

- **Crit. path (ns)**: 10 ns clock minus worst setup slack, with zero input/output delays and ideal clocks, so it
  includes register clock-to-Q and setup. All register-to-register, input-to-register, register-to-output and
  input-to-output paths are considered. High-fanout nets are buffered (above), but there's no placement, wiring or
  sizing, and Yosys's `abc` maps for area, so paths vary with incidental netlist structure: compare coarsely, or
  compare logic depth.
- **Logic depth**: the most sky130 cells on any path between flip-flops, latches and ports (Yosys `ltp`), before
  fanout buffering: independent of fanout and sizing, so a steadier comparison of timing structure than the critical path.
- **Gate sim**: the shared testbench run on the synthesized sky130 netlist (cell models generated from the Liberty;
  `toolchains/sky130/install.sh`), verifying synthesis and recording every net's switching activity.
- **Power (mW)**: OpenSTA `report_power` at 100 MHz with every net's activity annotated from the gate-level
  simulation's VCD. (Annotating only the ports, and letting OpenSTA propagate probabilities internally, misestimates
  structure-dependent signals such as clock-gate enables by tens of percent.) Unrouted, ideal clock (no clock
  tree), so clock-gating savings are understated: comparable across implementations, not an absolute estimate.
  Fanout buffering matters here too: unbuffered, a RAM read's select nets (about 2,000 pins each in the JPEG
  designs) got slews far past the Liberty tables, whose extrapolated internal power moved tool-gated power by up to
  about 25% between equivalent implementations, depending only on how ABC happened to map them.

## Language features

Feature ratings aren't measurements: they're assessments against the level definitions in
[features.toml](features.toml), with mechanisms and evidence recorded per HDL (`toolchains/<hdl>/features.toml`).

Learning-curve assessments (`[learning]` in each HDL's `features.toml`) follow the definitions in
`features.toml` `[learning]`: days to become productive from scratch and from the base language, and vocabulary
(tokens whose meaning must be learned), grammar (rules for combining them, counted by rule) and concepts, counted as
base-language + new, with the counting method in each `counting` field.

## Working with an AI

How well an AI agent (here Claude Opus 5.5, in Claude Code) can implement a design in each HDL. The data:

- `designs/<design>/ai-reports/`: each agent's final report, verbatim: what it built, what was hard, what it got
  wrong, which references it used.
- `designs/<design>/ai-effort.json`, from the session transcripts by `flow/ai_effort.py`: per agent and
  implementation, compile/simulate attempts (commands running the flow, a build or other shell script, or a
  compiler or simulator) and failed ones (whose output shows a compile error, a crash or a failing simulation, or
  that exited with an error), source edits, the agent's output tokens (its reasoning and writing) and elapsed time.
  Attribution to an HDL is heuristic (calls are charged to the implementation they name, or a tool's HDL), so the
  counts are approximate; audited by hand on samples, single failures are within their noise. (An earlier, looser
  heuristic, counting any output containing words like "error", overcounted several-fold: passing runs print
  `"error": null`.)

Comparisons are fair only under controlled conditions. The RISC-V, UART and JPEG input rounds are the controlled
ones: every agent got the same prompt (plus a line of pointers per HDL), the same spec and testbench, toolchains
already installed with earlier designs' gotchas in their READMEs, and 2-4 HDLs to do in sequence. For the RISC-V
core they also had a passing SystemVerilog reference, whose SystemVerilog and TL-Verilog (written by the
coordinating session, with the whole project in context) were redone by agents under the same conditions; for the
UART there was no reference implementation, and SystemVerilog and TL-Verilog were done by agents like the rest, as
for the JPEG input module (whose agents first wrote a logic-free shell of it, since retired; its rows are merged
into the module's). (`flow/ai_effort.py --design` keeps a round's rows separate from its agents' reading of other
designs.) The ring's implementations were written along with installing each toolchain, so their effort data mixes
the two; only their reports are used.

TL-Verilog's agents, in every round, were told not to use the Makerchip extension's skill or tools
(`mcp__client__*`) or read Makerchip's local repositories (from jpeg-idct on, nor the rweda/Makerchip-public
documentation; before, public documentation was allowed). Their transcripts show none did; the UART's agent read
TL-X.org's public `tlv_flow_lib` source, as others read their languages' libraries. The ring's implementations, and
the recorded RISC-V SystemVerilog and TL-Verilog, are the coordinating session's, which had Makerchip's tools;
the RISC-V effort data and the fairness comparison come from the re-runs.

The later JPEG rounds (jpeg-idct; jpeg-idct2d and jpeg-output, one agent per HDL for both; jpeg-decoder) are less
controlled, and their data is approximate. Usage limits cut agents off: jpeg-idct's were continued by fresh agents
given the earlier work, some of the stage round's were restarted with revised notes, and five decoder agents were
restarted from scratch; each HDL's rows are summed over its agents. Their agents reused their own earlier
implementations, and from jpeg-idct2d on followed a SystemVerilog reference written with the spec (not counted),
and their briefs asked for verification beyond the testbench (exhaustive table checks, flop comparisons with
Yosys), whose runs count as attempts. In these rounds a task naming one HDL counts only that HDL, and SystemVerilog
counts only for the agent implementing it (`flow/report.py` `ai_rounds`).

What the numbers don't separate (reported alongside, not corrected for): a language's exposure in the model's
training data (proxy: GitHub repositories and stars), toolchain maturity (compiler bugs are a toolchain's, not a
language's), whether the language's own examples were available (a reference CPU in the language), and an HDL's
position in its agent's sequence. Elapsed time is affected by machine load from concurrent agents and isn't
compared. None of this measures a language's quality for human designers.

## Change studies

A change study (e.g. `designs/riscv-change`) changes each language's implementation of a base design, a step at a
time, into a new design (its `change.toml` lists the steps and their testbenches); `bin/change-step` records each
step once its testbench passes (`flow/change.py`). Per step, in `designs/<design>/changes/<hdl>/` (`log.json`, and a
`step<k>.patch` for reading):

- **Change size**: LLM tokens and lines added and removed, comments and formatting excluded, over whole files
  ("total") and core regions ("core"): what the change cost to write and to review. A modified line counts as
  removed and added. Normalized by the base implementation's core tokens it's **churn**.
- **Scatter**: files touched and hunks (contiguous runs of changed lines): how localized the change was; a parameter
  change in one place is one hunk, a signal threaded through every stage is many.
- **Effort**: compile/simulate attempts, failed attempts, output tokens and elapsed time of the agent, per step
  (its transcript split at each step's recording time; "Working with an AI").
- **Review cost**: minutes a fluent reviewer would need to approve each step, judged by one reviewer agent reading
  the steps' whitespace-insensitive diffs and the code around them (calibrated on SystemVerilog): what a reviewer must
  verify, which change size alone doesn't capture.
- **Result**: the finished design's code tiers and hardware, measured as for any design, against the base
  implementation's and against each other.

The steps are in the same order for every language, and each agent changes only its language's own code, under
the same instructions as the implementation rounds; so a step's measures compare how languages absorb the same
change, from comparable starting points (each language's aligned base implementation).

## Interpreting synthesis differences

Implementations follow the SystemVerilog design's microarchitectural choices wherever the choice is the designer's
rather than the language's (what a register loads when its value won't be used, which registers reset, how
write-through and bypasses are built, how state is encoded), so that hardware differences measure languages, not
designers. Differences the language or its compiler forces or strongly encourages (an option type's payload, an HLS
runtime, a library component's timing, an array model) stay, documented in the code or the toolchain's README.
[ANALYSIS.md](ANALYSIS.md) "Aligning designer choices" lists the choices found and what they cost.
An `@author` variant is written, or directed, by the language's author (or a recognized expert), outside the
AI-written implementations (and their effort data): what an expert makes of the language. It follows the same rule:
its hardware differs from SystemVerilog's only where the language makes the difference natural (e.g. the IDCT's
validity-derived enables, `ANALYSIS.md` "Reuse and parameterization"). Files under an implementation's `dev/` (e.g. a
visualization or scratch testbench) are development aids, neither built nor counted.

The netlists are from the same open-source flow, so differences come from the generated Verilog's structure. For
example, generated code that assigns `'x` to "don't care" values (common when compiling option/maybe types),
including `'x` reset values, is not exploited as don't-care by Yosys/ABC and can cost area that a commercial
synthesis tool might recover.

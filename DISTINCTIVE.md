# Distinctive properties

What sets each HDL apart: properties that one or a few of the 21 languages have, and what each language uniquely
contributes. Features most of them share (generics, records, host-language elaboration, strict widths, a native
simulator) aren't listed. Ratings, mechanisms and evidence are in each `toolchains/<hdl>/features.toml` (taxonomy:
[features.toml](features.toml)); measurements and findings are in [ANALYSIS.md](ANALYSIS.md), cited here by section.
Features the study didn't use are marked "not exercised", and properties of a toolchain version, an agent's choice
or the study's setup, rather than of the language, are said to be.

## Distinctive properties

### Timing and pipelines

#### Pipeline stages with inferred staging

Logic is assigned to stages, and the compiler inserts the flip-flops that carry values from stage to stage, so
retiming means moving logic between stages rather than rewriting registers. On the RISC-V core, pipeline
constructs that also let a stage refer to other stages' values gave the smallest cores ([Code][code]).

- **TL-Verilog**: `|pipe` pipelines with `@N` stages; `>>N$sig` refers to a value N transactions (cycles) earlier, and
  staging flip-flops are inferred. `>>1$ANY` is the ring's whole register logic (120 core tokens, the smallest base
  ring); the RISC-V core ties Silice's for fewest characters (0.77x SystemVerilog's; 0.94x in tokens, as sigils split).
  A use before its stage is an error, but a wrong `>>N` offset shows only in simulation.
- **Silice**: `->` separates the stages of an `always` or algorithm pipeline; assigned variables trickle down to
  later stages, and `^=` publishes a value to earlier stages in the same cycle (hazards, redirects, bypasses), `v=`
  to later ones and `vv=` to all, a cycle later. The smallest RISC-V core in tokens and characters (1,470 / 3,023).
- **SpinalHDL**: the standard library's Pipeline API (`Node`, `StageLink`, `Payload`) registers each `Payload`
  into every later stage that reads it (RISC-V core 0.86x SystemVerilog's). A library, not syntax.
- **Spade**: `pipeline(N)` units with `reg;` separating stages; the compiler delays every value so references
  stay aligned, and `stage(-1).x` or `stage(ex).x` names a value in another stage, so forwarding needs no plumbing.
- **ROHD**: `Pipeline(clk, stages: [...])` places logic in stage closures, inserts flops for signals read across
  stages, and `p.get(x, -1)` reads another stage; its stage values are single-use SSA proxies, and other stages see
  a stage's rewritten value rather than its input, which cost its agent effort.
- **Pyrope**: `stage[N]` delays one value or a `pipe` call's result; the compiler tracks each value's cycle and
  rejects mixes rather than aligning them. `retime` is documented but not implemented in LiveHD, and no design here
  used `stage` or `pipe` (they have no stall).

Whether a statement can move to any stage between its inputs and its consumers with behavior unchanged and nothing else
edited was tested on a small pipeline with feedback, each move simulated against the original: only TL-Verilog
guarantees it for every pipeline signal, feedback included, as its references name a transaction (`>>1`, the previous
one) rather than a cycle or a stage, and every illegal move is an `EARLY-USE` error (values under a when-condition are
kept for valid transactions only). Clash's `DSignal` style does the same in types for feed-forward code. Spade,
SpinalHDL, ROHD and Silice keep moved feed-forward values, but labeled or absolute stage references and cycle-read
feedback change silently, and ROHD and Silice don't reject illegal moves; Pyrope and Filament reject a misaligned move
but leave re-alignment to the designer; XLS, Kanagawa and PipelineC reschedule on their own, changing latency.

Moving branch resolution a stage later needed no new pipeline registers where stages refer to each other's values, but
its cost tracked the squash logic (Clash 77 tokens, Spade 119, Silice 124, SpinalHDL 152, SystemVerilog 199, TL-Verilog
202) ([Changing a design][change]). Stage references didn't shrink every core (Spade's is 1.28x SystemVerilog's, mostly
typed decode), and with no flush outside SpinalHDL, every other core hand-writes a valid bit for squashes
([Code][code]).

#### Holding and flushing a pipeline

A pipeline-wide hold (a memory wait state) touches every stage; how cheaply a language expresses it separated the
languages most in the change study ([Changing a design][change]). It is one condition where registers take an
enable or all updates sit in one block (SystemVerilog, Chisel, VHDL, Veryl, DFHDL, PipelineC: 26-40 tokens;
Kanagawa 97, with its memory response retyped). Language or library constructs that do it as one condition:

- **SpinalHDL**: `haltWhen` holds a stage and backpressures earlier ones, and `throwWhen`/`terminateWhen` flush
  one: the only first-class flush among the 21 ([What this suggests][research]). Links collapse bubbles, so the
  hold put `haltWhen` on every stage (92 tokens), which its agent confirmed in the library's source.
- **Spade**: dynamic pipelines (`reg[cond];`) hold that boundary and every earlier one, and compose: the hold was
  one `reg[!wait];` (47 tokens) that overrode the load-use stall with no code. It freezes every register at and
  before the stalled stage, so the enable fans out to ~250 flops where other designs hold ~100 ([Hardware][hardware]).
- **Bluespec**: a rule that doesn't fire writes nothing, so the hold was guards on three rules (83 tokens);
  **XLS**: a blocking channel receive holds the all-or-nothing activation with no hold logic at all (59).
- **Amaranth**: `EnableInserter(hold)` on the core's module (39); **Hardcaml** (v0.17.1): `Reg_spec.override
  ~global_enable` on its register specs ([Domain enables][domains]); **ROHD**: `Pipeline`'s per-stage stall list;
  **Silice**: `stall;` in an algorithm pipeline (not exercised: the core's `always`-block pipeline can't stall).

Where a pipeline construct has no hold, or the agent didn't use one, it was rebuilt: TL-Verilog (832 tokens: a
when-condition makes values don't-care rather than held, so each stage became a scope recirculating `$ANY`, and every
cross-stage reference was re-pathed; TL-Verilog CPUs such as WARP-V replay instead), Silice (649: `always`-block
pipelines can't stall) and Filament (1,800, mechanical: enables come from static invocation events, so 33 register
instances became holding ones). Clash's 476 were its agent's choice of an enable per register; `andEnable` around a
stage function passed in 129. Step 3 had exposed a stall/squash hazard in six cores (ROHD's and Spade's built-in stalls
ran a squashed instruction; four hand-written stalls lost the jump), each fixed in one line.

#### Compiler scheduling

The compiler, not the designer, decides which cycle each operation lands in, to meet a clock period or stage count.
This suits datapaths whose latency the tool may choose; the study's cycle-exact specs left no such freedom, so XLS
and Kanagawa were written as RTL in their own syntax, and PipelineC's designs used only its clock-by-clock style
([At a glance][glance], [Semantics that needed care][semantics]).

- **XLS**: untimed DSLX functions and procs; `codegen_main` schedules them for `--clock_period_ps` with a delay
  model (sky130, ASAP7) or `--pipeline_stages`, so cycle timing lives in codegen options outside the source. Its
  own scheduling of an instruction-at-a-time processor takes 2.2-2.9x the cycles (no forwarding or speculation).
- **Kanagawa**: wavefront threading; each call is a thread through compiler-built pipelines, basic blocks are
  scheduled into stages with FIFOs at branches and call sites (`--frequency`, `[[schedule]]`, `[[latency(N)]]`),
  threads stay in order, and a function called from several sites is shared through a compiler-built arbiter
  unless `inline`. Cycle-exact designs need `[[latency(0)]]` methods.
- **PipelineC**: a stateless `MAIN` (or a call marked `#pragma AUTOPIPELINE`) is pipelined to its `MAIN_MHZ`
  target, timed by real synthesis and place-and-route runs, with registers placed even inside operators. Stateful
  code is written clock by clock. Not exercised: every design is clock by clock.

The execution models cost hardware the designs couldn't use: Kanagawa +3% to +53% area (the ring's +53% is +11%
once synthesis turns its enables into clock gates), XLS +5% to +16% ([Hardware][hardware]): XLS resets all proc
state and keeps channel bookkeeping, and Kanagawa adds a reset sequencer and enables on every write. PipelineC's
clock-by-clock designs cost none (-3% to +5%).

#### Timing in the type system

The compiler knows when values are valid, so misaligned reads are compile errors.

- **Filament**: timeline types: each port's value is available in an interval relative to its component's event
  (`in: ['G, 'G+1] 32`), events have delays (initiation intervals), and an SMT solver proves every read in range ("if it
  type checks, it's correctly pipelined"); output parameters (`some L`) carry a child's latency, a generated core's
  included, to its callers' checked schedules, and `extern` gives existing Verilog a trusted timeline signature (not
  exercised beyond state primitives). The types describe one invocation, so every design needed a trusted state
  primitive; only the IDCT's product stages kept typed latencies.
- **Spade**: unit kinds as latency contracts (`fn` combinational, `entity` stateful, `pipeline(N)` with its depth
  checked at every `inst(N)`); reading a sub-pipeline's result before its latency has elapsed is a compile error
  (only the depth checks were exercised).
- **Pyrope**: function kinds as latency contracts (`comb`, `pipe[N]`, `mod`), with output cycles (`@[N]`) checked by
  the compiler.
- **Clash**: delay-indexed signals (`DSignal dom n a`) put a value's cycle in its type, and `delayI` infers the
  registers that align operands (not exercised).

### Validity and flow control

#### Validity as semantics

The language knows whether a value is valid, so invalid values can be don't-cares, checked, or used to save power.
This is where power intent naturally lives ([Power: clock gating][power]); the real-bug study found validity tied
to data among the few properties that make pipeline hazards less likely ([Real bugs][bugs]).

- **TL-Verilog**: when-conditions (`?$valid`) give a scope's signals don't-care semantics when invalid, and
  SandPiper derives gating from them ([Gating][gating]); its X-injection (`--xinj`) makes invalid values X, so in a
  four-state simulator a consumed one propagates X toward checked outputs (not exercised: Verilator is two-state).
  `$StateSig` state holds across invalid transactions. Conditions are opt-in, and misuse outside them isn't flagged.
- **Clash** (`Maybe`), **Spade** (`Option<T>`) and **Bluespec** (`Maybe`, and implicit conditions that make a method's
  value unreadable unless valid): the payload is unreadable without a match or an explicit unwrap (`fromJustX`,
  `unwrap_or_undef`, `validValue`), the bug study's only full typed validity. Their `'x` payloads cost gating logic
  Yosys doesn't optimize (ring area +14% Clash, +17% Spade; `@valid-bit` variants recover the baseline,
  [Hardware][hardware]).
- **Hardcaml** (`With_valid`), **Chisel** (`Valid`, with `Pipe`), **SpinalHDL** (`Flow`, `Stream`), **Kanagawa**
  (`optional<T>`) and **PipelineC** (`stream(T)`) pair data with a valid bit in the library, without compiler
  semantics.
- **Pyrope** (in LiveHD only since after the study's pin; not exercised): every value carries an inferred
  `.[valid]`, its assignment's path condition; committing an invalid one is a compile error where provable and a
  simulation error otherwise, and synthesis treats it as don't-care.

The `tl-verilog@author` IDCT (by TL-Verilog's author, outside the AI rounds) computes multiplier operands under
when-conditions naming the indexes whose products are used; with `--clkEnable` the product registers hold on unused
cycles: -13% tool-gated power against SystemVerilog, +0.7% area. SystemVerilog could match it only by staging each
condition beside its data by hand ([Reuse and parameterization][idct]).

#### Compiler-derived handshakes

Valid/ready (or ready/enable) signals are generated from the code's structure rather than written. Elsewhere
handshakes are library bundles (Chisel `Decoupled`, SpinalHDL `Stream`, Amaranth `lib.stream`, ROHD-HCL and PyMTL3
interfaces) whose logic is ordinary code.

- **Bluespec**: implicit conditions on methods and rules compile into `RDY`/`EN` handshakes and firing logic; the
  ring's `in_ready` comes from a guard. EN/RDY (enable implies ready) isn't valid/ready, so a Verilog boundary
  takes a bridging rule (the ring, the UART) or plain methods (jpeg-input's streams) ([Verilog integration][dropin]).
- **XLS**: channels become valid/ready ports, and codegen derives each stage's stall logic from them; a receive
  can't depend on the data it receives (no peek), and DSLX channels are always valid/ready at this release.
- **Kanagawa**: method calls and returns get derived valid/rdy and FIFOs, reflecting FIFO occupancy rather than
  design state.
- **Silice**: algorithm calls and joins get generated run/done handshakes (`inst <- (args)`, `(outs) <- inst`), and
  algorithm pipelines track stage validity (bubbles on `stall`; not exercised).
- **Spade**: dynamic pipelines derive each stage's `stage.valid` and `stage.ready` from its `reg[cond];` enables;
  handshakes between units are hand-written.
- **Filament**: an `interface['G]` port is a valid-only go signal; the compiler builds the FSM that triggers each
  sub-invocation at its offset (not exercised: every design runs every cycle).
- **Pyrope** (post-pin, not exercised): `fluid` blocks infer valid/retry handshakes from a stage's reads and writes.

**ROHD-HCL**'s ready/valid interfaces declare handshake-dependency contracts (whether valid may wait on ready or
ready on valid), and components that check them reject, at elaboration, compositions that could form a
combinational loop (not exercised). Whether a library FIFO fit depended on cycle-level timing its documentation
rarely stated ([State machines and FIFOs][uart]).

### Types and payloads

#### Payloads without payload types

A transport component (the ring) carries whatever its producers send, without naming the payload's type
([Generic transport][generic]). Genericity is nearly free in every language that has it; these go further:

- **TL-Verilog** (the only level 3): `$ANY` stands for whichever signals downstream logic consumes, so no payload
  type exists anywhere and adding a field touches only the producer and consumer. The base ring is generic as is.
- **Clash** (the only level 2): with no signatures, GHC infers the ring polymorphic in payload and size; its generic
  ring is shorter than its base (109 vs 157 core tokens), the fewest of any ring.
- **ROHD**: rated explicit, since the idiom declares `T`, but modules clone the shapes of the signals they're given,
  so the ring's `T` is instantiated as `Logic`, and a payload with added fields flows through unedited.

#### Sum types and exhaustive matching

Enums whose variants carry data make some states unrepresentable, and a `case` that must cover every value flags
each decode a new opcode or state touches; elsewhere a missing arm compiles, as a latch or a don't-care.

- **Clash**, **Spade** (`enum` variants with fields) and **Bluespec** (tagged unions): a payload per variant, used
  for decode (`Kind::Load{width, signed}`) and for states that carry their data. They read clearly but aren't
  shorter than `case` tables, and inactive variants' `'x` payloads cost gating as option types do ([Code][code]).
  SystemVerilog's tagged unions aren't supported by Verilator or yosys-slang.
- **VHDL** (a `case` must cover its type, or `others`), **Spade** and **XLS** (`match`) check exhaustiveness; Clash
  only warns (silent in a plain build); Bluespec, Pyrope, Veryl, DFHDL and Kanagawa compile a missing arm.

Of the 161 real bugs, sum types would have prevented one (an instruction flagged both breakpoint and illegal), and
exhaustiveness none ([Real bugs][bugs]).

#### Encodings chosen apart from values

A type's bit encoding is chosen separately from the values code uses, so re-encoding (one-hot or Gray state, a
different field placement) changes the hardware but not the behavior; only explicit casts, raw bits and ports see it.
Checked by re-encoding a small state machine in each: the Verilog changed and the simulation didn't.

- **Selectable enum encodings**: **SpinalHDL** (`SpinalEnum` `binarySequential`, `binaryOneHot`, `graySequential` or
  custom, per type or per signal), **DFHDL** (`Encoded.OneHot`, `.Gray`, `.Manual`), **MyHDL** (`enum(...,
  encoding=...)`), **Hardcaml** (state machines' `~encoding`, `Enum`'s `Binary`/`One_hot`), **Veryl**
  (`#[enum_encoding(onehot)]`), **Pyrope** (one-hot by default; its UART kept one-hot on measured power) and **ROHD**
  (`LogicEnum.withMapping`, per signal); **Silice**'s `<onehot>` re-encodes only an algorithm's implicit states.
- **Any type**: **Clash** (`BitRepresentation` annotations: per-constructor masks for sum types with payloads, one-hot
  derivable), **Bluespec** (a user `Bits` instance's pack and unpack) and **Amaranth** (`ShapeCastable`,
  `FlexibleLayout` offsets); the designer keeps encoding and decoding consistent, unchecked (Clash's
  `deriveBitPack` derives both).
- **Abstract but not selectable**: **VHDL** enums have no visible encoding at all (synthesis attributes choose it,
  but GHDL ignores them; PipelineC inherits VHDL's), and **Spade**'s sum types have a fixed, hidden tag.
- Elsewhere (SystemVerilog and so TL-Verilog, Chisel, Kanagawa, XLS) the encoding is the declared values;
  SystemVerilog's enums also convert implicitly in arithmetic and comparisons. The study pinned encodings (host
  codes, ISA opcodes) rather than varying them, and its flow turns off synthesis's own FSM re-encoding.

#### Sizes in types

Widths and counts in types make mismatches type errors, but a size parameter must then reach every type carrying
it. In the change study, making the register count a parameter cost 168-360 tokens where a parameter sizes
declarations in place, and 364-1,388 where register indices are types defined outside the parameter's scope:
Filament 1,388, XLS 1,247 (no module-level parameter scope), Pyrope 816 and Hardcaml 466 (widths are values, but
file-scope tuple types and ppx interface records needed a type generic and a functor), Bluespec 713 (numeric types
with provisos), Kanagawa 634 (templates), Clash 510 (a type-level `n` in every signature), DFHDL 488 and Spade 364
(one annotation, then inference) ([Changing a design][change]). Bluespec, Clash and Hardcaml can't give it a
default. **Clash**, **Spade**, **XLS** and **Filament** go furthest, with arithmetic on sizes in types (`KnownNat`,
`uint<{N+1}>`, `uN[N + 1]`, `log2(N)`): Clash's solved by typechecker plugins, XLS's defaults derived by constant
functions, and Filament's constraints proved by an SMT solver for every parameter value.

#### Arithmetic as value ranges

Most languages either truncate silently (Verilog semantics) or demand equal widths. A few reason about values:

- **Pyrope**: integers have unbounded precision with range types; value-preserving widening is implicit, and a
  result that may not fit its destination is an error unless truncated explicitly (`wrap`, `sat`, bit selection).
- **MyHDL** (`intbv`) and **VHDL** (integer subtypes): widths from value ranges, checked only in simulation (overflow
  raises), which the study's Verilog flow didn't run. MyHDL has no signed type (signedness follows from the range,
  and the converter casts mixed-sign expressions), and `modbv` declares wrap-around.
- **Clash**: `Index n` is a range type for any n, checked in Haskell simulation; `add`/`mul` grow result types
  while `+` wraps, and overflow modes are types (`Saturating`, `Erroring`).
- **Kanagawa**, **Spade** and **Amaranth**: arithmetic results grow (`uint8 + uint8` is `uint9`; Amaranth keeps
  mixed-sign values, where Verilog doesn't). Spade requires explicit narrowing; Kanagawa and Amaranth (`.eq()`)
  narrow silently, though Kanagawa's `--check-narrowing-assignment` asserts in simulation that no value is lost.
- Not exercised: VHDL's `fixed_pkg` and SpinalHDL's `AFix` grow fixed-point results and narrow only through an
  explicit saturate, wrap or rounding.

Widening arithmetic has a cost when matching existing Verilog: the IDCT's 32-bit datapath wraps, so Amaranth,
Chisel, SpinalHDL (products only), Pyrope and MyHDL (with `modbv`) needed explicit truncation or wrapping types
([Reuse and parameterization][idct]).

### Elaboration and generation

#### Text-generating elaboration

Most languages generate hardware with a typed compile-time language or a host language that builds a netlist.
Three generate source text instead, with different reach:

- **Silice**: a Lua preprocessor (full Lua with `io`/`os`), rerun at each instantiation with its parameters and
  port widths (`widthof`), so a unit can adapt to how it's instantiated. Rated level 2 for elaboration power, but
  generic code takes a second language.
- **TL-Verilog**: M5 macros (loops, recursion, scoped variables) package components (`\TLV ring(...)`), with
  parameters that can name scopes, pipelines and stages; untyped, and macros share one namespace (two FIFOs named
  `fifo` clashed in the decoder, [The whole decoder][decoder]).
- **PipelineC**: C preprocessor macros taking types as arguments (`DECL_STREAM_TYPE`, `DECL_RING(...)`), textual
  and unchecked, plus functions the compiler generates from their names (`uint8_mux4`); compile-time computation is
  constant folding, which ignores C's widths.

### Composition and interfaces

#### Replicated and reentrant scopes

- **TL-Verilog** alone replicates lexical scopes (`/port[3:0]`), nestable, with references matching indexes
  implicitly, so per-instance logic is written once without loops or instance arrays. Its scopes are also reentrant:
  any code can reopen a pipeline, stage or replicated scope (all of a replication with `[*]`) and add logic to it. So a
  library macro can establish a design's flow (pipelines, replication, routing, valid/ready, backpressure, as the flow
  library's pipelines, FIFOs and arbiters do), and the caller adds its transaction logic in the same scopes, each
  without naming the other's signals, the transaction's fields carried by `$ANY` ([Payloads][payloads]). The ring
  shows it: `m5+ring(4, *reset)` builds `/port[*]|ring@1`'s routing, and `ring_dut` reopens `/port[*]|ring@1/in` to
  supply `$dest` and `$data`, which the macro never declares. Elsewhere a component's interface names its payload's
  type or ports, and logic joins a component only inside its definition.
- Higher-order functions over vectors (`map`, `zipWith`, `fold`) are the replication idiom of **Clash**, **Spade**
  and **XLS** (whose loops are folds) and one of **Bluespec**'s; most others loop at elaboration.

#### Verilog within a module

- **TL-Verilog** mixes with SystemVerilog inside a module, down to a pipeline stage: `\SV` regions share the module's
  scope, a TL-Verilog expression is a SystemVerilog expression (its operators, functions and macros included),
  `*sig` reads or drives a SystemVerilog signal, and `\SV_plus` regions and blocks (and `\always_comb` blocks, within
  a stage) are SystemVerilog code that references TL-Verilog signals directly (`$sig`, and `$$sig` for those it
  drives), with no template or escape hatch. Its designs used it throughout (port wiring, `\SV_plus` declarations).
- Six others inline Verilog only through a per-call template whose sole link to the design is the call's own
  arguments and results (other names are mangled or pasted unchecked, and the compiler doesn't see inside the text):
  **ROHD** (`InlineSystemVerilog`), **XLS** (`#[extern_verilog]` on a function), **Clash** (inline black-box
  templates), **MyHDL** (`verilog_code` on a block), **Silice** (an undocumented `__verilog`); **Veryl**'s `embed
  (inline) sv` shares a module's signals by name but is emitted only outside synthesis (testbench code). None was
  used in the designs. The rest integrate Verilog only as whole modules (black boxes, `extern`s, `import "BVI"`,
  placeholders; PipelineC's raw-VHDL function bodies become their own entities), as the designs here did.

#### Backward signals and sub-blocks as values

Where a sub-block is a function call or value whose outputs the caller reads, there are no connecting signals to
declare: stitching was 10-24% of the core against a quarter to a third where interfaces are port lists
([Modularity and stitching][stitch]). The cost is same-cycle signals flowing backward, which separated composition
styles most in the whole decoder ([The whole decoder][decoder]):

- **SystemVerilog**, **VHDL** and **Veryl**: a backward signal is just another port, and module-scoped types let
  the decoder reuse their stages with no edits; the cost is the stitching itself.
- **Clash**: backward signals are lazy recursive bindings, undeclared and in any order: the smallest decoder top
  (305 tokens to SystemVerilog's 1,216) and the least stitching on the output stage (156 to 433).
- **TL-Verilog**: macros in scopes connect by naming each other's pipesignals, and logic is order-independent, so a
  backward signal is just a reference (at the cost of long paths and explicit alignment between pipelines).
- **SpinalHDL**: `Area`s, groups of logic without an interface, read by path; a backward signal is a wire one area
  declares and another drives (the smallest decoder core).
- **Spade**: `stage(ex).x` reads a later stage's value with no declaration; between units, `inv` ports carry values
  backward, checked to be set exactly once, and `decl` forward-declares feedback.
- **Hardcaml** (`wire`, with functions of labelled arguments and record results), **Pyrope** (`wire`) and
  **PipelineC** (`#pragma FEEDBACK`): forward declarations.
- **Kanagawa**: the fewest stitching tokens on the 2-D IDCT (336 to SystemVerilog's 691), but sub-blocks must be
  called in dataflow order, which the language doesn't check: accessors called late silently read next-cycle
  values.
- **Bluespec**: stages took the interfaces they use as module arguments and wired themselves; bsc derives the order
  of same-cycle wires from the rules, and an unsatisfiable order is a compile error, not a silent late read.
- **XLS**: procs joined by channels compose as a pipeline (the 2-D IDCT), but procs coupled both ways in a cycle
  form a combinational loop of readies, so its decoder is one proc.
- **ROHD** shows the limit: sub-modules are constructor calls returning outputs, but each restates its ports three
  times, so stitching stayed at port-list levels (35% of the decoder core).

### Clocking, reset and gating

#### Enables and resets applied to whole domains

A transformation or scope adds an enable (or reset) to every register of a module or region without editing each
one, which made the pipeline-wide hold one condition ([Changing a design][change]) and the JPEG stages' image-start
flush no logic at all (Amaranth, Chisel and SpinalHDL alike):

- **Amaranth**: `EnableInserter(en)`, `ResetInserter(rst)` and `DomainRenamer` transform an already-elaborated
  module's clock domains, so they apply to library components and to a module's own body (the hold:
  `return EnableInserter(advance)(m)`); the domain's reset still overrides the enable, and an inserted reset
  doesn't stop memory writes.
- **Clash**: the enable is part of the domain, hidden alongside clock and reset (`HiddenClockResetEnable`);
  `andEnable` narrows it for any expression: a component or a group of registers.
- **SpinalHDL**: `ClockEnableArea(en)` (or a domain's `clockEnable`), and `ResetArea(clear, cumulative = true)`,
  which adds a clear to every register with an `init` in a region.
- **Chisel**: `withReset` and `withClock` put a child's or region's registers on another reset or clock (no enable
  counterpart; a `when` held the pipeline in 26 tokens).
- **DFHDL**: related domains drop a region's reset (`includeReset = false`, which most designs used for payload
  registers) or derive its clock, and `RTRegion` blocks place logic in a domain where it's written.
- **Hardcaml** (v0.17.1): `Reg_spec.override ~global_enable` adds an enable to every register made from a spec;
  documented only by its signature, and gone from the v0.18 preview.
- **PipelineC**: a function called under `if (cond)` is clock-enabled by `cond` (verified, not used by the
  designs); **Pyrope**: a stateful child called under a runtime `if`, or bound to a `Clock` with an enable, gets a
  gated clock (its documented stall, unused here).

#### Clock gating derived from validity

Clock gates save the same power however they're made: explicit gates, derived gates and synthesis-converted enables
all reached ~0.308 mW on the ring (-37%) ([Power: clock gating][power]). What a language contributes is saying
*when* registers needn't load, cheaply. Derivation from validity is rare and narrow:

- **TL-Verilog**: the only compiler here that derives clock gates from validity: `--clkGate` emits an ICG per scope
  and condition (through a `clk_gate` module the design supplies), and `--clkEnable` register enables from the same
  when-conditions. One `?$valid` line gates idle stops at no code cost (-14%); finer gating took a `/continue`
  scope (+60 tokens, -38%). (Pyrope's lhd also emits gates itself, explicit or from a child's conditional call.)
- **Clash** (`autoReg`) and **Spade** (the opt-in `enum_clock_gating` pass, documented only in a changelog):
  register enables derived from option types (+7 and +13 tokens), for synthesis to gate; their option-type logic
  leaves the gated rings ~11-15% above the others.
- **XLS** (pipeline stages, and proc state written under a condition: its `@low-power` ring -30%), **Silice**
  (algorithm pipelines only) and **Kanagawa** (members written only by a valid thread) derive enables; the ring's
  state with feedback can't use stage validity. Kanagawa's documented automatic gating (`--clock-gating`) is
  rejected by 1.4.0, and SpinalHDL's Pipeline API derives payload enables only `withPayloadHold()` (off by default).

Explicit gated clocks (Chisel, SpinalHDL, ROHD-HCL, Bluespec, Pyrope, Silice; DFHDL's derived-clock domains, not
exercised) cost +12 to +117 tokens, mostly to bind a clock-gate cell the language doesn't know (Chisel's `ClockGate`
intrinsic instantiates a cell the flow must supply; Bluespec's gated clock applies its condition a cycle late), or,
in Silice and Pyrope, a module per stop to give each register its own clock.

#### Clocks and resets as typed values

- **Veryl**: `clock` and `reset` are port types bound implicitly in `always_ff`; their polarity and synchronicity
  come from `Veryl.toml` (one line retargets a design and its library components) unless a port fixes them.
- **Bluespec**: clocks are first-class values (an oscillator and a gate); gated clocks in the same family share
  registers with rules without synchronizers, and rules on a gated clock fire only while it's on.
- **Clash**: a domain's configuration (period, reset kind and polarity) is a type (`createDomain`).
- **Chisel**: `Clock` values scope registers (`withClock`), and resets are typed by kind (`Bool`, `AsyncReset`): a
  module's abstract `Reset` takes its kind from its driver, so one module serves either.
- **SpinalHDL** (`ClockDomain` values), **Pyrope** (`Clock`/`Reset` port types bound by type, whatever their names)
  and **DFHDL** (`Clk`/`Rst` per domain, configured by annotation and inherited by related domains).

Reset defaults differ more than these mechanisms, and matching a spec's reset needed documentation in most
languages ([Semantics that needed care][semantics]).

#### Checked clock-domain crossings

Not exercised (every design has one clock): four languages reject an unsynchronized crossing when compiling or
elaborating, and one builds the crossing.

- **Bluespec**: a rule may use only one clock domain's methods (`Reference across clock domain`); crossings take
  the Clocks library's synchronizers (`mkSyncFIFO`, `mkSyncReg`).
- **Clash**: every `Signal dom a` names its domain, so mixing domains is a type error; crossing takes a synchronizer
  function (`dualFlipFlopSynchronizer`, `asyncFIFOSynchronizer`) or `unsafeSynchronizer`.
- **SpinalHDL**: a path between unrelated domains is a `CLOCK CROSSING VIOLATION` unless declared synchronous or
  tagged (`BufferCC`); the `@low-power` ring's gated domain needed `setSynchronousWith`.
- **Veryl**: in a multi-clock module, signals carry domain annotations, and a crossing outside `unsafe (cdc)` is a
  compile error.
- **PipelineC**: a global shared between `MAIN`s of different clocks must be a crossing variable, which the compiler
  builds as an async FIFO.

### Scheduling and execution models

#### Guarded atomic rules

- **Bluespec**: hardware is rules that fire atomically when their guards hold, at most once a cycle, scheduled by the
  compiler (conflicts, urgency, and attributes such as `(* fire_when_enabled *)` that it checks), with methods whose
  implicit conditions become handshakes. A killed instruction can't take one effect without the rest, and the real-bug
  study ranked Bluespec highest (4 bugs unlikely, 49 less likely; a soft ranking) ([Real bugs][bugs]). The cost is
  intra-cycle communication through wires the scheduler must order (WB < MEM < EX < ID < IF on the RISC-V core; the
  change study's first hold formed a cycle bsc rejected) ([Semantics that needed care][semantics]).
- **Kanagawa**: `atomic` blocks (`[[schedule(N)]]`) make a thread's read-modify-write of shared state indivisible
  among concurrent threads: opt-in and unguarded, unlike rules. With state written only by a passing thread, the
  bug study ranked Kanagawa second (3 unlikely, 47 less likely).

#### Sequential per-cycle semantics

Code runs top to bottom each cycle, and reading a register (or variable) after writing it yields the new value:
**PipelineC**, **Kanagawa**, **Silice**, and **Pyrope**'s register arrays (memories). This was the most common
semantic pitfall: a ring updating each stop from its neighbor silently chains combinationally unless old values are
snapshotted, and it caused the only design bugs that reached a full decoder simulation (Silice, PipelineC). It also
gives register-file write-through for free (PipelineC, Kanagawa; Pyrope's `ordering="fwd"`), though reading the
write mux's output cost synthesis its enables (PipelineC's first RISC-V core drew about 1.8x the tool-gated power)
([Semantics that needed care][semantics], [The whole decoder][decoder]). **Pyrope** lets each memory choose
(`ordering="program"`, `"old"`, `"fwd"` or `"none"`), and **Silice**'s `<::` bindings read a cycle-start value.

#### Sequential code compiled to state machines

Steps, loops and waits become an FSM. With the UART's timing relaxed, every style still kept its timebase in
per-cycle RTL and sequenced only frames ([State machines and FIFOs][uart]):

- **Bluespec** `StmtFSM` (`seq`, `while`, `await`): each action takes a cycle, and `if`, `while` and `await` add
  none (a `for`'s initializer and increment are actions), so it stayed cycle-exact (core -17%, area +9%).
- **Silice** algorithms: documented cycle costs per construct (`++:` steps, loop entry, `goto`, calls); control
  flow costs cycles, so ticks were counted in RTL (core -16%, area +14%, frames 3.3 cycles apart).
- **DFHDL** RT `process`: steps with `onEntry`/`fallThrough` express back-to-back frames directly in cycle-exact
  RTL; its cycle, timed and condition waits and loops are documented to cost nothing for control flow, as
  `StmtFSM`'s do (not tried as a sequential UART).
- **PipelineC** `__clk()` FSMs (area +52%, no reset of their own) and **Kanagawa** threads (3.8x area, RTL
  simulation only); **XLS**, which has no multi-cycle sequential code, used a network of blocking procs (+15%).

#### Several abstraction levels in one language

- **DFHDL**: three design domains in one syntax, all compiled to HDL: dataflow (`DFDesign`, timing-agnostic, state
  as a value's previous token `.prev`), register-transfer (`RTDesign`) and event-driven (`EDDesign`), lowered DF to
  RT to ED. The dataflow lowering is young (bubbles as stalls and valid/ready not yet implemented); its ring's +41%
  area is DFHDL's rule that unreset registers hold during reset, which RT designs avoid with a no-reset domain.
- **PyMTL3**: function-, cycle- and register-transfer-level models of a component in one framework; cycle-level
  method ports connect to RTL interfaces through automatically inserted adapters, so levels mix in one simulation
  and share tests (not exercised). Only RTL translates to Verilog.

### Tooling and ecosystem

#### Verilog output as a deliverable

Every language compiles through Verilog, and the output's character varies more than the hardware
([The generated Verilog][genv]):

- **Veryl**: the only generated output rated hand-written quality, and with SystemVerilog the only one that kept
  the IDCT's shared logic as one parameterized module under two thin wrappers; every other language emitted a copy
  per specialization ([Reuse and parameterization][idct]). **DFHDL** keeps constant parameters as SystemVerilog
  parameters (in two full modules) and emits structs and enums as SV types.
- **TL-Verilog**: with SystemVerilog, the only output keeping every core signal name on both the ring and the RISC-V
  core, each `.tlv` line one `.sv` line.
- **VHDL**, **SystemVerilog**, **DFHDL**, **Veryl** and (on the JPEG drop-in) **Pyrope** needed nearly no code to
  deliver a fixed Verilog module; **XLS** and **Kanagawa** can't fix their port names (XLS's come from channels,
  with global suffixes and an unrenameable `clk`) and need a SystemVerilog adapter everywhere ([Code][code]).
- What a drop-in adds to the host's namespace ranged from one module to dozens of global helpers (PipelineC 47,
  Filament 50) ([Verilog integration][dropin]).

#### Debugging in source terms

- **Tool-consumed source locations**: `` `line `` directives (TL-Verilog, XLS), which simulators and linters cite,
  and source maps (Veryl), which its `sourcemap-resolver` applies to any tool's log (raw messages cite the `.sv`);
  seven languages emit no locations at all ([Tools and ecosystem][tools]). Not exercised: Chisel's HGLDD maps, read
  by Verdi. (PyMTL3's output quotes each update block's Python source, for review rather than tools.)
- **Source-level views**: TL-Verilog in Makerchip (waveforms by scope and stage, and `\viz_js` visualizations
  written in the source), Bluespec's BDW (schedules, types; barely maintained), Spade values in Surfer and cocotb,
  Amaranth's typed VCDs, and ROHD's new DevTools and ROHD Tools pack (schematic and waveform views linked to Dart;
  untried here); for SystemVerilog and VHDL themselves, commercial debuggers (Verdi, SimVision, Questa).
- **Waveforms as test output**: Hardcaml's waveterm renders waveforms as text that expect tests compare, so a
  behavior change shows as a diff in review (not exercised).

#### Verification in the language

Assertions are common (SVA, VHDL's PSL, `assert`/`cover` in Chisel, Amaranth and SpinalHDL, Clash's rendered to
SVA/PSL). Beyond them, the study's shared testbenches exercised none of these but Pyrope's formal check:

- **SystemVerilog** alone defines functional coverage and constrained-random stimulus in the language (UVM on top;
  partial open-source support), and `bind` attaches checkers to any module, another language's output included;
  VHDL gets both from libraries (OSVVM, UVVM). **Chisel**'s verification layers emit its assertions as separate
  modules bound in by `bind` files, beside the design without touching it.
- Property-based tests: **XLS** (`#[quickcheck]`, random, exhaustive or proved with Z3, and `#[fuzz_test]`),
  **PyMTL3** (hypothesis strategies) and **Clash** (QuickCheck).
- Formal and equivalence checking from the language: **Pyrope** (`lhd formal`, which produced a counterexample test
  here; `lhd lec`), **Hardcaml** (`hardcaml_verify`: SAT equivalence, NuSMV) and **SpinalHDL** (SpinalFormal).
- **Kanagawa**'s `--stall=N` randomly stalls basic blocks in simulation, to test that a design tolerates latency.

## By language

### SystemVerilog

- The baseline and common target: every tool reads it directly, and, with Veryl, its reuse alone survives as a
  parameterized Verilog module ([Verilog output][output]); port lists make a backward signal just a port, and
  module-scoped types let the decoder reuse its stages unedited, at the cost of stitching (32% of the decoder core)
  ([Backward signals][backward]).
- An IEEE standard with several independent implementations and the largest ecosystem: coverage, constrained random and
  `bind` beside SVA ([Verification][verification]), the most editor support, commercial source-level debuggers, and the
  form hardware IP is delivered in.
- Costs: the pitfalls other languages remove (silent truncation, context-determined signedness, blocking vs nonblocking,
  separate declarations). Of the 7 real bugs other languages prevent outright, 5 are its own pitfalls, one is illegal
  SystemVerilog that its open-source tools accepted, and one needs the tagged unions they don't support ([Real
  bugs][bugs]).

### VHDL-2008

- Strong typing with explicit conversions: type mismatches are compile errors, length mismatches elaboration errors, and
  a `case` must cover its type ([Sum types][sumtypes]); with Bluespec, the best seeded-bug reporting after SpinalHDL (15
  vs 17 of 18). Integer subtypes are sized by their range ([Ranges][ranges]).
- An entity is the delivered Verilog module (module tier 0 on all four measured designs); the two-process record style
  held the pipeline with `v := r` (35 tokens), with the lowest change-study churn (0.68, with PipelineC); PSL is part of
  the language.
- Costs: verbose on every design (1.24-1.5x SystemVerilog's core tokens), with no conditional expressions in VHDL-2008;
  case-insensitive names (alone among the 21) that collided with other names and keywords; a generic payload port needs
  a generic package (1.7x the base's total; VHDL-2019 drops it, but GHDL doesn't support that); GHDL's Verilog, needed
  only by this study's flow, is netlist-like (19% of the RISC-V core's names).

### Veryl

- SystemVerilog semantics in modern syntax (`let`/`var`, no blocking/nonblocking choice), a day to learn from
  SystemVerilog; typed clocks and resets with project-wide polarity ([Clocks][clocks]) and checked crossings
  ([Crossings][cdc]); an analyzer that rejects multiple drivers and combinational loops in source terms (with SpinalHDL,
  full marks on both seeded bugs).
- The only hand-written-quality generated output, with source maps and shared parameterized modules ([Verilog
  output][output]); `$std` components; `veryl synth` area, timing and power estimates (not exercised).
- Costs: SystemVerilog's expression semantics (silent truncation; signedness through `? :`, its agent's main stumble),
  arrays declared by size without `[lo:hi]` ranges, and pre-1.0 releases, mostly by one developer.

### TL-Verilog

- The only structural payload transport, `$ANY` ([Payloads][payloads]); timing-abstract pipelines with inferred staging
  ([Pipeline stages][stages]): the smallest base ring and, with Silice, the fewest RISC-V characters; validity as
  when-conditions, from which SandPiper derives the only validity-derived clock gates or enables here
  ([Validity][validity], [Gating][gating]).
- Replicated, reentrant scopes, which let library macros own a design's flow while callers add transaction logic in the
  same scopes ([Replicated scopes][scopes]); free mixing with SystemVerilog inside a module, sharing signals by name
  ([Verilog within a module][sv-within]); and sub-blocks connected by naming each other's signals ([Backward
  signals][backward]); the smallest vocabulary (53 tokens, 23 new) and leanest component tier; output that keeps every
  name, line for line, with `` `line `` directives, and Makerchip's source-level debug and `\viz_js` visualization
  ([Verilog output][output], [Debugging][debug]).
- Costs: no stall (the change study's hold took 832 tokens; its CPUs replay), `>>N` offsets checked only in simulation,
  untyped M5 macros, SystemVerilog's permissive widths, sigils that tokenize into more pieces, no memory construct, and
  a proprietary compiler, used here as a cloud service whose build (October 2026) trails development.

### Bluespec (BSV)

- Guarded atomic rules whose same-cycle order the compiler derives and checks ([Rules][rules]), implicit conditions that
  become `RDY`/`EN` handshakes and guard values ([Handshakes][handshakes], [Validity][validity]), a hold of three rule
  guards ([Hold][hold]), the only exercised sequential style that stayed cycle-exact ([FSMs][fsms]), and clock families
  with checked crossings ([Clocks][clocks], [Crossings][cdc]).
- The smallest Zba/Zbb change (551 tokens); seeded-bug reporting with VHDL's, after SpinalHDL's (15 of 18); Bluesim, the
  BDW IDE ([Debugging][debug]) and a second, Haskell-like syntax (Bluespec Classic, same compiler).
- Costs: 20 days from scratch (rules, provisos, numeric types), a ring core 1.7x SystemVerilog's (methods and wires;
  RISC-V and UART near or below it), a wrapper turning methods into ports (module tier 80-522 tokens), numeric types for
  a size parameter (713 tokens, [Sizes][sizes]), and few names surviving into the Verilog (31% on the RISC-V core).

### Spade

- First-class pipelines: stage references and dynamic pipelines whose stalls compose (the hold: one condition)
  ([Pipeline stages][stages], [Hold][hold]); latency-checked unit kinds ([Timing in types][timing-types]); type-level
  sizes with defaults ([Sizes][sizes]); `Option<T>` and enums with payloads, matched exhaustively ([Sum
  types][sumtypes]); `inv` ports set exactly once ([Backward signals][backward]).
- An opt-in pass deriving register enables from `Option` ([Gating][gating]), Spade values in Surfer and cocotb, and
  Rust-style errors with suggested fixes, which stood out in the study.
- Costs: option-type payload overhead (ring +17% area), a stall that fans out to every earlier register and no flush, no
  compile-time evaluation beyond type-level integers (its first Huffman tables made 22.5 million wire bits), and, in
  v0.20.0, a compiler panic and a codegen bug, each with a workaround.

### Pyrope

- Function kinds and checked `@[N]` output cycles as latency contracts, and tracked `stage[N]` delays ([Timing in
  types][timing-types]); range-checked unbounded integers ([Ranges][ranges]); a per-memory read ordering (`"fwd"` gave
  write-through, the only register file Yosys mapped to iCE40 block RAM) ([Sequential semantics][sequential]).
- Clock gates emitted by lhd ([Gating][gating]); `Clock`/`Reset` port types that made its JPEG drop-in wrapper-free;
  `test` blocks, and formal checking that produced a counterexample test. Inferred validity and `fluid` handshakes
  landed in LiveHD after the study's pin ([Validity][validity]).
- Costs: at the pinned commit, no `fluid` or `retime`, explicit template binding, no tuple payloads in registers, and a
  simulator that crashed here; no releases (an hour-long source build), netlist-like output, no component library, and
  the most failed attempts in the later rounds.

### Silice

- Language-level pipelines whose variables trickle down, with `^=` for hazards: the smallest RISC-V core in tokens
  ([Pipeline stages][stages]); algorithms compiled to FSMs by documented per-construct cycle rules, with generated
  run/done handshakes ([FSMs][fsms], [Handshakes][handshakes]); `<::` bindings that read a cycle-start value
  ([Sequential semantics][sequential]).
- A Lua preprocessor rerun per instantiation with its port widths ([Text generation][textgen]), and a `riscv` block
  embedding a soft core with its C firmware (not exercised).
- Costs: sequential semantics caused a decoder bug, `always`-block pipelines can't stall (hold: 649 tokens), and a cycle
  check that assumes every output depends on every input needs `output(!)` on two-way handshakes.

### Filament

- Timeline types: pipelining correctness, including that no instance is reused too early, and parameterized widths
  proved by an SMT solver ([Timing in types][timing-types], [Sizes][sizes]); output parameters that carry a child's
  latency, a generated core's included, to its callers (not exercised).
- Costs: the types describe one invocation, so every design needs a trusted state primitive; structural code with no
  operators, `case` or `if` on signals (cores 1.8-3.5x SystemVerilog's; a run-time hold touched all 33 register
  instances, 1,800 tokens); netlist-like output with 50 global modules in a drop-in; and a research prototype quiet
  since August 2025 (its latest paper, ASPLOS 2026, calls it Lilac).

### XLS (DSLX)

- Untimed functions and procs scheduled to a clock period with technology delay models ([Scheduling][scheduling]);
  channels with derived valid/ready ([Handshakes][handshakes]); an all-or-nothing activation, so the hold was one
  blocking receive ([Hold][hold]); arithmetic on sizes in types ([Sizes][sizes]), exhaustive `match` and immutable
  values (with SpinalHDL, third in the real-bug ranking); `#[quickcheck]` properties tested or proved
  ([Verification][verification]).
- Costs: the scheduler can't build a feedback pipeline (2.2-2.9x the cycles), all proc state resets, with no opt-out
  (RISC-V +16% tool-gated power; the decoder's RAMs +57%), procs coupled both ways in a cycle can't be composed, typed
  literals lengthen code, the optimizer hid RAM write enables (+77% area until rephrased), and an adapter is always
  needed.

### Kanagawa

- Wavefront threading: C++-like classes whose methods become compiler-scheduled pipelines with derived valid/rdy, FIFOs
  and arbiters ([Scheduling][scheduling]); production use at Microsoft, with a multi-hart RISC-V core in its standard
  library. State written only by a passing valid thread (derived enables) and `atomic` blocks: second in the real-bug
  ranking ([Rules][rules], [Gating][gating]); sub-blocks as calls gave the least stitching on the 2-D IDCT ([Backward
  signals][backward]).
- Costs, mostly of pinning threads to `[[latency(0)]]` methods: +3% to +53% area and a ~20-cycle startup the specs'
  post-reset traffic can't wait for (its scheduled UART passes RTL simulation only). Its own: weak diagnostics (5 of 18;
  width, double-write and ordering bugs are legal), documented automatic clock gating not yet implemented, a miscompile,
  and an adapter everywhere.

### PipelineC

- Automatic pipelining of stateless functions to a frequency target using synthesis and place-and-route timing
  ([Scheduling][scheduling]; not exercised), beside clock-by-clock `MAIN` functions whose hardware matched
  SystemVerilog's (-3% to +5% area); conditional calls as clock enables ([Domain enables][domains]), globals as wires
  between `MAIN`s and clock domains ([Crossings][cdc]), and the third-smallest change-study total (1,527 tokens).
- Costs, of the C front end used here (upstream now calls it legacy; its Python front end, untried, adds generics,
  resets and native simulation): C macros as the only generics, sequential semantics (a decoder bug), derived FSMs
  without reset, 47 helper modules in a drop-in, builds of ~25 s (RISC-V) to ~6 minutes (decoder), and the weakest
  diagnostics with Kanagawa.

### Clash

- The only inferred generic transport, the fewest ring tokens (109) ([Payloads][payloads]); backward signals as lazy
  recursive bindings, giving the smallest decoder top ([Backward signals][backward]); hidden clock, reset and enable,
  with domains as types ([Crossings][cdc]), `andEnable` over any group of registers ([Domain enables][domains]), and
  `autoReg` enables from `Maybe` ([Gating][gating]).
- Designs are Haskell functions, simulated by running them (with `Index n` range checks, [Ranges][ranges]); `DSignal`
  puts cycles in types; Template Haskell computes tables at compile time; temporal assertions render to SVA/PSL.
- Costs: 20 days from scratch (Haskell), `Maybe` payload overhead (ring +14% area), a type-level size in every signature
  (510 tokens), and few names surviving (27% ring, 38% RISC-V), with no source locations.

### Chisel

- The largest open hardware-generator ecosystem (Rocket Chip, Chipyard; Diplomacy negotiates parameters across
  generators), and library valid/ready types (`Decoupled`, `Valid`, `Queue`, `Pipe`); resets typed by kind and inferred
  per module, and `withReset`/`withClock` for a region ([Clocks][clocks], [Domain enables][domains]); assertions as SVA
  in verification layers ([Verification][verification]).
- The fewest agent output tokens after SystemVerilog (3k on the RISC-V core, which passed on its first build), and a
  26-token pipeline hold.
- Costs: `:=`, the common connect, truncates silently (the checked `:#=` wasn't used), firtool's lowering hid an enable
  from synthesis on the IDCT (+8% tool-gated power), and `SyncReadMem` can't hold a read.

### SpinalHDL

- The Pipeline API: `haltWhen`, `bypass`, and `throwWhen`, the only first-class flush here, and the bug study's only
  full derived pipeline control ([Hold][hold]); in tokens, the smallest change-study total, UART core, IDCT total and
  decoder core (with `Area`s, [Backward signals][backward]).
- `Stream`/`Flow` with an operator library; clock domains with `ClockEnableArea`, `ResetArea` and checked crossings
  ([Domain enables][domains], [Crossings][cdc]); elaboration errors for latches, loops and width mismatches, the best
  seeded-bug reporting (17 of 18); SpinalFormal; VexRiscv and SoC generators on its Fiber elaboration.
- Costs: library semantics its agents read the source for (bubble-collapsing links, payloads loaded on bubbles,
  `StreamFifo`'s `latency = 2` default, documented under older flag names), and a glitchy `ClockGating` (no latch).

### DFHDL

- Dataflow, register-transfer and event-driven domains in one syntax ([Levels][levels]); `process` steps with
  `onEntry`/`fallThrough`, and documented zero-cost control flow in its waits and loops ([FSMs][fsms]); related domains
  that drop a region's reset ([Domain enables][domains]); widths as Scala types where known; readable output keeping
  parameters, structs and enums ([Verilog output][output]).
- Costs: registers without a reset value hold during reset unless placed in a no-reset domain (the dataflow ring's
  +41%), no component library, a struct that can't be sized by a `CONST` parameter, and 0.23.3's crashes and a silent
  miscompile: the most failed attempts in the controlled rounds (24; 6 in the later ones).

### Amaranth

- Domain transformations of finished modules, library components included (`EnableInserter`, `ResetInserter`,
  `DomainRenamer`, [Domain enables][domains]); arithmetic that never overflows, mixed-sign operands included
  ([Ranges][ranges]); signatures checked by `wiring.connect`, data layouts as views over bits, a built-in Python
  simulator with typed VCDs, and `Assert`/`Print` in the language.
- Costs: `.eq()` narrows and the last assignment wins, both silently, every `sync` signal resets unless marked
  `reset_less`, and a wrapper class for fixed port names (module tier 288-418 tokens).

### MyHDL

- The smallest API of the embedded DSLs (27 new vocabulary tokens, 3 days from Python; 7 from scratch, the fewest of all
  21), one of the oldest embedded HDLs (2003), with its own event-driven simulator and conversion to Verilog or VHDL;
  `intbv` ranges as integers ([Ranges][ranges]); ports with no types or directions, so every block is width-generic
  (decoder stitching 2,678 tokens to SystemVerilog's 3,873).
- Costs: a narrow convertible subset with converter bugs found by trial (some emit wrong Verilog with only a warning),
  no record values in process code or output (payloads packed by hand), flattened output, and little recent maintenance.

### PyMTL3

- Function-, cycle- and register-transfer-level models mixed in one simulation ([Levels][levels]); readable output that
  keeps names and structs, quoting each update block's Python source ([Debugging][debug]); translation errors with a
  caret, among the study's best; hypothesis strategies for property-based tests.
- Costs: its translatable subset (no signed operations, no `and`/`or`/`not`, no function calls in update blocks) made
  its RISC-V core the largest after Filament's (1.44x SystemVerilog's); fixed `clk`/`reset` names (an adapter
  otherwise); dated docs; and its stand-alone IDCT stalled the flow's synthesis (inside the 2-D IDCT and decoder, the
  same IDCT synthesized at SystemVerilog's area).

### Hardcaml

- Functors over interfaces (records of signals with derived plumbing) for generic components; sub-blocks as functions
  with labelled arguments and record results (output-stage stitching half SystemVerilog's, [Backward
  signals][backward]); in v0.17.1, a register spec that can carry a global enable ([Domain enables][domains]); Cyclesim
  with text waveforms in expect tests, and `hardcaml_verify` ([Verification][verification]).
- Costs: widths are values checked by elaboration exceptions, a size parameter that sizes interface records needs a
  functor (466 tokens, [Sizes][sizes]), flat output whose unnamed nets are `_N` (its designs didn't name them with
  `let%hw`), and its library `Fifo`'s registered head cost the UART +77% tool-gated power (hand-built FIFOs matched).

### ROHD

- A `Pipeline` with stage references and per-stage stalls ([Pipeline stages][stages], [Hold][hold]); modules that clone
  the shapes they're given, so payloads with added fields pass unedited ([Payloads][payloads]); ROHD-HCL
  handshake-dependency contracts ([Handshakes][handshakes]); a four-state event-driven simulator in Dart that
  cross-checks against the generated SystemVerilog, and new IDE tooling linked to the source ([Debugging][debug]); the
  fewest failed agent attempts (1, though 0-4 is a noise band).
- Costs: ports stated three times, a `Pipeline` with no flush (squashes are hand-written valid logic a stall can
  override) that carries every signal through every stage, and integer constants truncated with only a log warning,
  unseen unless logging is enabled.

[glance]: ANALYSIS.md#at-a-glance
[hardware]: ANALYSIS.md#hardware-the-language-mattered-only-through-idioms-and-execution-models
[power]: ANALYSIS.md#power-clock-gating
[generic]: ANALYSIS.md#generic-transport-who-can-carry-arbitrary-payloads-and-how
[code]: ANALYSIS.md#code-where-the-abstraction-comes-from
[uart]: ANALYSIS.md#state-machines-sequential-styles-and-library-fifos
[semantics]: ANALYSIS.md#semantics-that-needed-care
[genv]: ANALYSIS.md#the-generated-verilog
[tools]: ANALYSIS.md#tools-and-ecosystem
[bugs]: ANALYSIS.md#real-bugs
[dropin]: ANALYSIS.md#verilog-integration-drop-in-modules
[idct]: ANALYSIS.md#reuse-and-parameterization-one-idct-two-modules
[stitch]: ANALYSIS.md#modularity-and-stitching-the-2-d-idct-and-output-stages
[decoder]: ANALYSIS.md#the-whole-decoder
[change]: ANALYSIS.md#changing-a-design-the-risc-v-change-study
[research]: ANALYSIS.md#what-this-suggests-for-hdl-research
[stages]: #pipeline-stages-with-inferred-staging
[hold]: #holding-and-flushing-a-pipeline
[scheduling]: #compiler-scheduling
[timing-types]: #timing-in-the-type-system
[validity]: #validity-as-semantics
[handshakes]: #compiler-derived-handshakes
[payloads]: #payloads-without-payload-types
[sumtypes]: #sum-types-and-exhaustive-matching
[sizes]: #sizes-in-types
[ranges]: #arithmetic-as-value-ranges
[textgen]: #text-generating-elaboration
[scopes]: #replicated-and-reentrant-scopes
[sv-within]: #verilog-within-a-module
[backward]: #backward-signals-and-sub-blocks-as-values
[domains]: #enables-and-resets-applied-to-whole-domains
[gating]: #clock-gating-derived-from-validity
[clocks]: #clocks-and-resets-as-typed-values
[cdc]: #checked-clock-domain-crossings
[rules]: #guarded-atomic-rules
[sequential]: #sequential-per-cycle-semantics
[fsms]: #sequential-code-compiled-to-state-machines
[levels]: #several-abstraction-levels-in-one-language
[output]: #verilog-output-as-a-deliverable
[debug]: #debugging-in-source-terms
[verification]: #verification-in-the-language

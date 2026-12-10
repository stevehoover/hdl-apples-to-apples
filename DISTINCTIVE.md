# Distinctive properties

What sets each HDL apart: properties that one or a few of the 21 languages have, and what each language uniquely
contributes. Features most of them share (generics, records, host-language elaboration, strict widths, a native
simulator) aren't listed. Ratings, mechanisms and evidence are in each `toolchains/<hdl>/features.toml` (taxonomy:
[features.toml](features.toml)); measurements and findings are in [ANALYSIS.md](ANALYSIS.md), cited here by section.

## Distinctive properties

### Timing and pipelines

#### Pipeline stages with inferred staging

Logic is assigned to stages, and the compiler inserts the flip-flops that carry values from stage to stage, so
retiming means moving logic between stages rather than rewriting registers. On the RISC-V core, pipeline
constructs that also let a stage refer to other stages' values gave the smallest cores ([Code][code]).

- **TL-Verilog**: `|pipe` pipelines with `@N` stages; `>>N$sig` refers to a value from N transactions (cycles)
  earlier, and staging flip-flops are inferred. `>>1$ANY` is the ring's whole register logic (120 core tokens, the
  smallest ring). The RISC-V core has the fewest characters with Silice's (0.77x SystemVerilog's), though its
  sigils tokenize into more LLM tokens (0.94x).
- **Silice**: `->` separates stages of an `always` or algorithm pipeline; assigned variables trickle down to later
  stages automatically, and `^=`, `v=` and `vv=` send hazard and bypass values back. The smallest RISC-V core in
  tokens (1,470).
- **SpinalHDL**: the standard library's Pipeline API (`Node`, `StageLink`, `Payload`) registers each `Payload`
  into every later stage that reads it (RISC-V core 0.86x SystemVerilog's). A library, not syntax.
- **Spade**: `pipeline(N)` units with `reg;` separating stages; the compiler delays every value so references
  stay aligned, and `stage(-1).x` or `stage(ex).x` names a value in another stage.
- **ROHD**: `Pipeline(clk, stages: [...])` places logic in stage lambdas and inserts flops for signals used across
  stages; its single-use signal proxies fight cross-stage references, which cost its agent effort.
- **Pyrope**: `stage[N]` and `pipe[N]` insert flops at a call, and `@[N]` output annotations are checked; its
  `retime` is documented but not implemented in LiveHD.

Moving branch resolution a stage later was nearly free where stages refer to each other by position (TL-Verilog,
Spade, SpinalHDL) ([Changing a design][change]). Constructs that don't fit a CPU's feedback (Spade's stall without a
flush, ROHD's cross-stage references, Pyrope's feed-forward stages) didn't shorten code, and those designs carry a
hand-written valid bit for squashes ([Code][code]).

#### Holding and flushing a pipeline

A pipeline-wide hold (a memory wait state) touches every stage; how cheaply a language expresses it separated the
languages most in the change study ([Changing a design][change]). It is one condition where registers take an
enable or all updates sit in one block (SystemVerilog, Chisel, VHDL, Veryl, DFHDL, PipelineC: 26-40 tokens).
Language or library constructs that do it as one condition:

- **SpinalHDL**: `haltWhen` holds a stage and backpressures earlier ones, and `throwWhen`/`terminateWhen` flush
  one: the only first-class flush among the 21 ([What this suggests][research]).
- **Spade**: dynamic pipelines (`reg[!stall];`) propagate the stall; it freezes every register at and before the
  stalled stage, so the enable fans out to ~250 flops where other designs hold ~100 ([Hardware][hardware]).
- **ROHD**: `Pipeline`'s per-stage stall list.
- **Amaranth**: `EnableInserter(hold)` around the core; **Hardcaml**: `Reg_spec.override ~global_enable` on the
  register specs (see [Enables and resets applied to whole domains][domains]).
- **XLS**: a blocking channel receive holds the proc with no hold logic at all.

Where a pipeline construct has no hold, it was rebuilt: TL-Verilog (832 tokens: per-stage scopes recirculating
`$ANY`, as a when-condition makes values don't-care rather than held), Silice (649: `always` pipelines can't stall),
Clash (476: the hidden enable can't scope a group of bindings), Filament (1,800: no enable construct). The same
step exposed a latent hazard where a built-in stall didn't know about squashes: ROHD's and Spade's held a squashed
instruction, which then ran.

#### Compiler scheduling

The compiler, not the designer, decides which cycle each operation lands in, to meet a clock period or stage count.
This suits datapaths whose latency the tool may choose; the study's cycle-exact specs left no such freedom, so
both HLS languages were written as RTL in their own syntax ([At a glance][glance],
[Semantics that needed care][semantics]).

- **XLS**: untimed DSLX functions and procs; `codegen_main` schedules them for `--clock_period_ps` with a delay
  model (sky130, ASAP7) or `--pipeline_stages`, so cycle timing lives in codegen options outside the source. Its
  own scheduling of an instruction-at-a-time processor takes 2.9x the cycles.
- **Kanagawa**: wavefront threading; each call is a thread through compiler-built pipelines, basic blocks are
  scheduled into stages with FIFOs at branches and call sites (`--frequency`, `[[schedule]]`, `[[latency(N)]]`).
  Cycle-exact designs need `[[latency(0)]]` methods.
- **PipelineC**: pure functions in a `#pragma MAIN_MHZ` domain are pipelined automatically, iterating synthesis
  and timing runs until they meet the clock target; stateful code is written clock by clock.

The execution models cost hardware the designs couldn't use: Kanagawa +11% to +53% area, XLS +5% to +17%
([Hardware][hardware]): XLS resets all proc state and keeps channel bookkeeping, and Kanagawa adds a reset
sequencer and enables on every write.

#### Timing in the type system

The type checker knows when values are valid, so misaligned reads are compile errors.

- **Filament**: timeline types: each port's value is available in an interval relative to its component's event
  (`in: ['G, 'G+1] 32`), events have delays (how often a component may be re-invoked), and an SMT solver proves every
  read in range ("if it type checks, it's correctly pipelined"). The types check a schedule but don't create one,
  and data-dependent timing is outside them: no design here fit without a trusted state primitive, and its cores
  are about 3x SystemVerilog's, as every gate is an instance ([At a glance][glance], [Code][code]).
- **Clash**: delay-indexed signals (`DSignal dom n a`) put a value's cycle in its type, and `delayI` infers the
  registers that align operands. Available in the Prelude; not exercised by the designs.
- **Pyrope**: function kinds as latency contracts (`comb`, `pipe[N]`, `mod`), with output cycles (`@[N]`) checked by
  the compiler.

### Validity and flow control

#### Validity as semantics

The language knows whether a value is valid, so invalid values can be don't-cares, checked, or used to save power.
This is where power intent naturally lives ([Power: clock gating][power]); the real-bug study found validity tied
to data among the few properties that make pipeline hazards less likely ([Real bugs][bugs]).

- **TL-Verilog**: when-conditions (`?$valid`) give a scope's signals don't-care semantics when invalid; SandPiper's
  X-injection (`--xinj`) fails simulation if anything consumes an invalid value, and `--clkGate`/`--clkEnable`
  derive gating from the same conditions. `$StateSig` state holds its value across invalid transactions.
- **Clash** (`Maybe`) and **Spade** (`Option<T>`): option types make the payload unreadable without a match. Their
  `'x` payloads cost gating logic that Yosys doesn't optimize: ring +14% and +17% area; `@valid-bit` variants
  recover the baseline ([Hardware][hardware]).
- **Hardcaml** (`With_valid`), **Chisel** (`Valid`, with `Pipe`) and **PipelineC** (`stream(T)`) pair data with a
  valid bit in the library, without compiler semantics.

The `tl-verilog@author` IDCT (by TL-Verilog's author, outside the AI rounds) computes multiplier operands under
when-conditions naming the indexes whose products are used; with `--clkEnable` the product registers hold on unused
cycles: -13% tool-gated power against SystemVerilog, +0.2% area. SystemVerilog could match it only by staging each
condition beside its data by hand ([Reuse and parameterization][idct]).

#### Compiler-derived handshakes

Valid/ready (or ready/enable) signals are generated from the code's structure rather than written. Elsewhere
handshakes are library bundles (Chisel `Decoupled`, SpinalHDL `Stream`, Amaranth `lib.stream`, ROHD-HCL and PyMTL3
interfaces) whose logic is ordinary code.

- **Bluespec**: implicit conditions on methods and rules compile into `RDY`/`EN` handshakes and firing logic; the
  ring's `in_ready` comes from a guard. EN/RDY (enable implies ready) can't express AXI-Stream's handshake, so at a
  Verilog boundary such streams are plain methods ([Verilog integration][dropin]).
- **XLS**: channels become valid/ready ports with derived stall logic; always ready/valid (no valid-only), and a
  receive can't depend on its own data, so coupled procs couldn't be composed ([The whole decoder][decoder]).
- **Kanagawa**: method calls and returns get derived valid/rdy and FIFOs, reflecting FIFO occupancy rather than
  design state.
- **Silice**: algorithm calls and joins get generated run/done handshakes (`inst <- (args)`, `(outs) <- inst`), and
  algorithm pipelines track stage validity (bubbles on `stall`).
- **Filament**: validity is static; the compiler generates the go/enable signals of scheduled sub-invocations.

**ROHD-HCL**'s ready/valid interfaces also declare timing contracts, checked at composition (not exercised by the
designs). Whether a library FIFO fit depended on cycle-level timing its documentation rarely stated
([State machines and FIFOs][uart]).

### Types and payloads

#### Payloads without payload types

A transport component (the ring) carries whatever its producers send, without naming the payload's type
([Generic transport][generic]). Genericity is nearly free in every language that has it; these go further:

- **TL-Verilog** (the only level 3): `$ANY` stands for whichever signals downstream logic consumes, so no payload
  type exists anywhere and adding a field touches only the producer and consumer. The base ring is generic as is.
- **Clash** (the only level 2): with no signatures, GHC infers the ring polymorphic in payload and size; its generic
  ring is shorter than its base (109 vs 157 core tokens).
- **ROHD**: rated explicit, since the idiom declares `T`, but the ring clones whatever `LogicStructure` prototype
  its interfaces carry, so a payload with added fields flows through unedited.

#### Sizes as types

Widths and counts live in the type system, so mismatches are type errors, but a size parameter must be threaded
through every type that carries it. In the change study, making the register count a parameter cost 170-360 tokens
where widths are values and 466-1,388 where they are types: XLS 1,247, Filament 1,388, Pyrope 816, Bluespec 713
(numeric types with provisos), Kanagawa 634 (templates), Clash 510 (a type-level `n` in every signature), Hardcaml
466 (a functor) ([Changing a design][change]). Bluespec, Clash and Hardcaml can't give such a parameter a default.
**Clash** and **Spade** go furthest, with type-level naturals and arithmetic (`uint<{N+1}>`, `KnownNat`); Clash's
are solved by typechecker plugins.

#### Arithmetic as value ranges

Most languages either truncate silently (Verilog semantics) or demand equal widths. A few reason about values:

- **Pyrope**: integers have unbounded precision with range types; value-preserving widening is implicit, and a
  result that may not fit its destination is an error unless truncated explicitly (`wrap`, `sat`, bit selection).
- **MyHDL**: `intbv` widths are value ranges, range-checked in simulation (overflow raises), but not in conversion.
- **Kanagawa** and **Spade**: arithmetic results grow (`uint8 + uint8` is `uint9`); Spade requires explicit
  narrowing, while Kanagawa narrows silently on assignment.

Widening arithmetic has a cost when matching existing Verilog: the IDCT's 32-bit datapath wraps, so Amaranth, Chisel,
SpinalHDL, Pyrope and MyHDL needed explicit truncation ([Reuse and parameterization][idct]).

### Elaboration and generation

#### Text-generating elaboration

Most languages generate hardware with a typed compile-time language or a host language that builds a netlist.
Three generate source text instead, with different reach:

- **Silice**: a Lua preprocessor (full Lua with `io`/`os`), rerun at each instantiation with its parameters and
  port widths (`widthof`), so a unit can adapt to how it's instantiated. Rated level 2 for elaboration power, but
  generic code takes a second language.
- **TL-Verilog**: M5 macros (loops, recursion, scoped variables) package components (`\TLV ring(...)`); untyped,
  and macros share one namespace (two FIFOs named `fifo` clashed in the decoder, [The whole decoder][decoder]).
- **PipelineC**: C preprocessor macros taking types as arguments (`DECL_STREAM_TYPE`, `DECL_RING(...)`) are its
  only generics: textual and unchecked.

### Composition and interfaces

#### Replicated scopes

- **TL-Verilog** alone replicates lexical scopes (`/port[3:0]`), reentrant and nestable, with references matching
  indexes implicitly, so per-instance logic is written once without loops or instance arrays.
- Higher-order functions over vectors (`map`, `zipWith`, `fold`) are the replication idiom of **Clash**, **Spade**,
  **Bluespec** and **Kanagawa**; most others loop at elaboration.

#### Backward signals and sub-blocks as values

Where a sub-block is a function call or value whose outputs the caller reads, there are no connecting signals to
declare: stitching was 10-17% of the core against about a quarter where interfaces are port lists
([Modularity and stitching][stitch]). The cost is same-cycle signals flowing backward, which separated composition
styles most in the whole decoder ([The whole decoder][decoder]):

- **Spade**: `inv` ports carry values backward through a unit's interface, and `decl` forward-declares feedback.
- **Hardcaml** and **Pyrope** (`wire`), **PipelineC** (`#pragma FEEDBACK`): forward declarations.
- **Kanagawa**: the fewest stitching tokens on the 2-D IDCT (336 to SystemVerilog's 691), but sub-blocks must be
  called in dataflow order, which the language doesn't check: accessors called late silently read next-cycle
  values.
- **XLS**: procs connected by channels; coupled procs form a combinational loop, so its decoder is one proc.
- **Bluespec**: stages took the interfaces they use as module arguments and wired themselves.

### Clocking, reset and gating

#### Enables and resets applied to whole domains

A transformation adds an enable (or reset) to every register of a module or region without editing each one,
which made the pipeline-wide hold one condition ([Changing a design][change]):

- **Amaranth**: `EnableInserter(en)(module)`, `ResetInserter(flush)(module)` and `DomainRenamer` rewrite a module's
  clock domains (registers belong to named domains, `sync` by default).
- **Clash**: the enable is part of the domain, hidden alongside clock and reset (`HiddenClockResetEnable`);
  `andEnable` narrows it for a component, but not for a group of bindings within one.
- **Hardcaml**: `Reg_spec.override ~global_enable` adds an enable to every register made from a spec (documented
  only by its signature).
- **SpinalHDL**: clock domains with a `clockEnable`, and `ClockEnableArea(en)`.
- **PipelineC**: a function called under `if (cond)` is clock-enabled by `cond` (a `CLOCK_ENABLE` port threaded
  through the hierarchy); **Pyrope**: a stateful child called under a runtime `if` gets a gated clock.

#### Clock gating derived from validity

Clock gates save the same power however they're made: explicit gates, derived gates and synthesis-converted enables
all reached ~0.308 mW on the ring (-37%) ([Power: clock gating][power]). What a language contributes is saying
*when* registers needn't load, cheaply. Derivation from validity is rare and narrow:

- **TL-Verilog**: the only compiler here that derives and emits clock gates itself (`--clkGate`, an ICG per scope
  and condition), from when-conditions already used for validity. One `?$valid` line gates idle stops at no code
  cost (-14%); finer gating took a `/continue` scope (+60 tokens, -38%).
- **Clash** (`autoReg`) and **Spade** (the opt-in `enum_clock_gating` pass, documented only in a changelog):
  register enables derived from option types (+7 and +13 tokens), for synthesis to gate; their option-type logic
  leaves the gated rings ~11-15% above the others.
- **XLS** and **Silice**: pipeline registers load only in valid stages (enables), which state with feedback, like
  the ring's, can't use. **Kanagawa** documents automatic gating (`--clock-gating`), but 1.4.0 rejects it.

Explicit gated clocks (Chisel, SpinalHDL, ROHD-HCL, Bluespec, Pyrope, Silice) cost +12 to +117 tokens, mostly to
bind a clock-gate cell the language doesn't know.

#### Clocks and resets as typed values

- **Veryl**: `clock` and `reset` are port types, with polarity and synchronicity set project-wide (`Veryl.toml`),
  bound implicitly in `always_ff`, and optional clock-domain annotations checked by the analyzer.
- **Bluespec**: clocks are first-class values (an oscillator and a gate); gated clocks in the same family share
  registers with rules without synchronizers, and rules on a gated clock fire only while it's on.
- **Clash**: a domain's configuration (period, reset kind and polarity) is a type (`createDomain`).
- **SpinalHDL** (`ClockDomain`), **Chisel** (`Clock`, `withClock`) and **Pyrope** (`Clock(clock_pin=..., enable=...)`)
  treat clocks as values that scope registers.

Reset defaults differ more than these mechanisms, and matching a spec's reset needed documentation in most
languages ([Semantics that needed care][semantics]).

### Scheduling and execution models

#### Guarded atomic rules

- **Bluespec**: hardware is rules that fire atomically when their guards hold, at most once a cycle, scheduled by
  the compiler (conflicts, urgency), with methods whose implicit conditions become handshakes. Atomicity means a
  killed instruction can't take one effect without the rest, and the real-bug study ranked Bluespec highest (4
  bugs unlikely, 49 less likely, with that ranking called soft) ([Real bugs][bugs]). The costs: intra-cycle
  communication goes through wires the scheduler must order (WB < MEM < EX < ID < IF on the RISC-V core), the
  change study's hold hit rule-schedule conflicts, and turning methods into Verilog ports takes a wrapper (module
  tier 80-522 tokens) ([Semantics that needed care][semantics], [Code][code]).

#### Sequential per-cycle semantics

Code runs top to bottom each cycle, and reading a register (or variable) after writing it yields the new value:
**PipelineC**, **Kanagawa**, **Silice**, and **Pyrope**'s register arrays (memories). This was the most common
semantic pitfall: a ring updating each stop from its neighbor silently chains combinationally unless old values are
snapshotted, and it caused the only design bugs that reached a full decoder simulation (Silice, PipelineC). It also
gives register-file write-through for free (Kanagawa; Pyrope's `ordering="fwd"`), though reading the write mux's
output cost synthesis its enables ([Semantics that needed care][semantics], [The whole decoder][decoder]).
**Pyrope** lets each memory choose (`ordering="program"`, `"old"` or `"fwd"`).

#### Sequential code compiled to state machines

Steps, loops and waits become an FSM. With the UART's timing relaxed, every style still kept its timebase in
per-cycle RTL and sequenced only frames ([State machines and FIFOs][uart]):

- **Bluespec** `StmtFSM` (`seq`, `while`, `await`): the only style with a defined cycle cost per construct and none
  for control flow, so it stayed cycle-exact (core -17%, area +9%).
- **Silice** algorithms: documented cycle rules (`++:` steps, loops, subroutines); control flow costs cycles
  (area +14%, frames 3.3 cycles apart).
- **PipelineC** `__clk()` FSMs (area +52%, no reset of their own) and **Kanagawa** threads (3.8x area, RTL simulation
  only); **XLS** blocking procs (+15%, received bytes 246 cycles late).
- **DFHDL** `process` steps (`onEntry`, `fallThrough`) express transitions such as back-to-back frames directly in
  cycle-exact RTL.

#### Several abstraction levels in one language

- **DFHDL**: three design domains in one syntax: dataflow (`DFDesign`, timing-agnostic, state as a value's
  previous token `.prev`), register-transfer (`RTDesign`) and event-driven (`EDDesign`), compiled DF to RT to ED.
  The dataflow lowering is young (ring +41% area, valid/ready and stalls not yet implemented) ([Hardware][hardware]).
- **PyMTL3**: function-, cycle- and register-transfer-level models of a component in one framework, tested by one
  suite; only RTL translates to Verilog.

### Tooling and ecosystem

#### Verilog output as a deliverable

Every language compiles through Verilog, and the output's character varies more than the hardware
([The generated Verilog][genv]):

- **Veryl**: the only output rated hand-written quality, and with SystemVerilog the only one that kept the IDCT's
  shared logic as one parameterized module under two thin wrappers; every other language emitted a copy per
  specialization ([Reuse and parameterization][idct]). **DFHDL** keeps constant parameters as SystemVerilog
  parameters (in two full modules) and emits structs and enums as SV types.
- **VHDL**, **SystemVerilog**, **DFHDL** and **Veryl** needed nearly no code to deliver a fixed Verilog module; **XLS**
  and **Kanagawa** can't name ports and need a SystemVerilog adapter everywhere ([Code][code]).
- What a drop-in adds to the host's namespace ranged from one module to dozens of global helpers (PipelineC 47,
  Filament 50) ([Verilog integration][dropin]).

#### Debugging in source terms

- **Tool-consumed source locations**: `` `line `` directives (TL-Verilog, XLS) and source maps (Veryl), so
  simulator and lint messages cite the source; seven languages emit no locations at all ([Tools and ecosystem][tools]).
- **Source-level views**: TL-Verilog in Makerchip (waveforms and visualization in TL-Verilog terms), Bluespec's BDW
  (schedules, types; barely maintained), Spade values in Surfer, Amaranth's typed VCDs, and ROHD's new DevTools and
  ROHD Tools pack (schematic and waveform views linked to Dart; untried here).

## By language

### SystemVerilog

- The baseline and the common target: read directly by every tool, so nothing to map back, and, with Veryl, the
  only language whose reuse survives as a parameterized Verilog module ([Verilog output][output]).
- The largest ecosystem: assertions, coverage and constrained random in the language (with UVM as methodology),
  the most editor and IDE support, and the form hardware IP is delivered in.
- Its costs are the pitfalls other languages remove: silent truncation, blocking vs nonblocking, separate
  declarations. The only real bugs other languages prevent outright (6 of 161) are SystemVerilog's own pitfalls
  ([Real bugs][bugs]).

### VHDL-2008

- Strong typing with explicit conversions (`std_logic_vector` vs `unsigned` vs `integer`): the type checker rejects
  width and type mismatches; with Bluespec, the best seeded-bug reporting after SpinalHDL (15 vs 17 of 18).
- Delivers a Verilog module with no wrapping (module tier 0 on all four measured designs), and PSL is part of the
  language (GHDL supports it, so SymbiYosys proves VHDL properties); OSVVM and VUnit add coverage and test running.
- Costs: the largest RTL core in characters (RISC-V), a generic payload needs a generic package (~2x the base's
  code), and GHDL's Verilog output is netlist-like (19% of the RISC-V core's names).

### Veryl

- SystemVerilog semantics in modern syntax (`let`/`var`, no blocking/nonblocking choice): a day to learn from
  SystemVerilog, the shortest from-base time here.
- Typed clocks and resets with project-wide polarity and checked domain annotations ([Clocks][clocks]).
- The only hand-written-quality output, with source maps, and shared parameterized modules ([Verilog output][output]);
  `$std` components (`fifo`, `ram`) and its own simulator.
- Costs: 0-based arrays only (a 32-entry register file where others have 31), and `$std::fifo` registers its
  head and flags by default (turned off to match a hand-written FIFO).

### TL-Verilog

- The only structural payload transport, `$ANY` ([Payloads][payloads]), and timing-abstract pipelines (`@N`,
  `>>N`) with inferred staging ([Pipeline stages][stages]): the smallest ring and the fewest RISC-V characters
  (with Silice).
- Validity as when-conditions, checked by X-injection, from which SandPiper derives clock gates or enables, the
  only compiler here that emits gates ([Validity][validity], [Gating][gating]).
- Replicated scopes with implicit index matching ([Replicated scopes][scopes]), the smallest vocabulary (53 tokens,
  23 new), the leanest component tier (macros add 18-86 tokens to the core), `` `line `` directives and source-level
  debug in Makerchip ([Debugging][debug]).
- Costs: no hold construct (the change study's hold took 832 tokens), untyped M5 macros, SystemVerilog's permissive
  widths, and sigils that tokenize into more pieces; the compiler used here is a cloud service.

### Bluespec (BSV)

- Guarded atomic rules scheduled by the compiler, and methods whose implicit conditions become `RDY`/`EN`
  handshakes ([Rules][rules], [Handshakes][handshakes]).
- `StmtFSM`, the only sequential style that stayed cycle-exact ([FSMs][fsms]).
- Clocks as first-class values in clock families ([Clocks][clocks]); Bluesim; the BDW IDE ([Debugging][debug]).
- Costs: 20 days from scratch (rules, provisos, numeric types), a wrapper turning methods into ports, numeric types
  for a size parameter (713 tokens, [Sizes][sizes]), and few names surviving into the Verilog (31% on the RISC-V
  core).

### Spade

- First-class pipelines with stage references, and dynamic pipelines that propagate stalls
  ([Pipeline stages][stages], [Hold][hold]).
- `inv` ports for backward-flowing signals ([Backward signals][backward]).
- `Option<T>` with an opt-in pass deriving register enables ([Gating][gating]), and Surfer waveforms showing Spade
  values; Rust-style errors with suggested fixes, which stood out in the study.
- Costs: option-type payload overhead (ring +17% area), a stall that fans out to every earlier register, only
  literal expressions at compile time (its first Huffman tables made 22.5 million wire bits), and compiler panics.

### Pyrope

- `stage[N]`/`pipe[N]` and checked `@[N]` latencies; function kinds as latency contracts ([Timing in
  types][timing-types]).
- Unbounded-precision integers with range checking (`wrap`, `sat`) ([Ranges][ranges]) and a per-memory read
  ordering (`ordering="fwd"` gave write-through) ([Sequential semantics][sequential]).
- A clock-gate construct (`Clock(..., enable=...)`), `test` blocks run by LiveHD's simulator, and formal checking
  that produced a counterexample test; its memory was the only register file Yosys mapped to iCE40 block RAM.
- Costs: docs run ahead of LiveHD (fluid flow control, `retime`, inferred templates), the simulator crashed here,
  netlist-like output, and the most failed attempts in the later rounds.

### Silice

- Language-level pipelines whose variables trickle down, with `^=` for hazards: the smallest RISC-V core in
  tokens ([Pipeline stages][stages]).
- Algorithms compiled to FSMs by documented cycle rules, with generated run/done handshakes ([FSMs][fsms],
  [Handshakes][handshakes]).
- A Lua preprocessor rerun per instantiation with its port widths ([Text generation][textgen]).
- Costs: sequential semantics caused a decoder bug, `always` pipelines can't stall (hold: 649 tokens), and a
  cycle check that needs `output(!)` on two-way handshakes.

### Filament

- Timeline types: pipelining correctness proved by an SMT solver, including that no instance is reused too early
  ([Timing in types][timing-types]).
- Costs: no design's timing fit the types (each uses a trusted primitive), structural code with no operators or
  `if` on signals (about 3x SystemVerilog's code; hold 1,800 tokens), 1,727 generated lines for the ring, and a
  research toolchain with little recent activity.

### XLS (DSLX)

- Untimed functions and procs scheduled to a clock period with technology delay models ([Scheduling][scheduling]);
  channels with derived valid/ready ([Handshakes][handshakes]).
- Stage-validity enables on pipeline registers, `` `line `` directives, and an interpreter/JIT for untimed tests.
- Costs: all proc state resets, with no opt-out (RISC-V +21% tool-gated power; the decoder's RAMs), coupled procs
  can't be composed, the optimizer hid RAM write enables (+77% area until rephrased), and an adapter is always
  needed.

### Kanagawa

- Wavefront threading: C++-like classes whose methods become compiler-scheduled pipelines with derived valid/rdy
  and FIFOs ([Scheduling][scheduling]); production use at Microsoft, with a multi-hart RISC-V core in its
  standard library.
- Sub-blocks as calls gave the least stitching on the 2-D IDCT ([Backward signals][backward]).
- Costs: +11% to +53% area, a runtime reset and ~20-cycle startup (its scheduled UART passes RTL simulation
  only), its documented automatic clock gating not yet implemented, a miscompile, and an adapter everywhere.

### PipelineC

- Automatic pipelining of pure functions to a frequency target using synthesis timing feedback
  ([Scheduling][scheduling]), alongside clock-by-clock `MAIN` functions.
- Conditional calls as clock enables ([Domain enables][domains]), and globals as wires between `MAIN`s and clock
  domains.
- Costs: C macros as the only generics, sequential semantics (a decoder bug), derived FSMs without reset, 47
  helper modules in a drop-in, ~24 s builds, and the weakest diagnostics with Kanagawa.

### Clash

- The only inferred generic transport: a ring with no type signatures at all ([Payloads][payloads]).
- Hidden clock, reset and enable, with domains configured as types ([Domain enables][domains]);
  `autoReg` derives enables from `Maybe` ([Gating][gating]).
- Designs are Haskell functions, simulated by running them; `DSignal` puts cycles in types; Template Haskell
  computes tables at compile time; temporal assertions render to SVA/PSL.
- Costs: 20 days from scratch (Haskell), `Maybe` payload overhead (ring +14% area), a type-level size in every
  signature (510 tokens), and few names surviving (27% ring, 38% RISC-V).

### Chisel

- The largest open hardware-generator ecosystem (Rocket Chip, Chipyard), and library valid/ready types
  (`Decoupled`, `Valid`, `Queue`, `Pipe`).
- Initialization checking (every wire driven), a `ClockGate` intrinsic, and assertions emitted as SVA in
  verification layers, through CIRCT's `firtool`.
- The fewest agent output tokens after SystemVerilog (3k on the RISC-V core, which passed on its first build), and a
  26-token pipeline hold.
- Costs: `:=` silently truncates, and a lowering lost an enable on the IDCT (+8% tool-gated power).

### SpinalHDL

- The Pipeline API: `haltWhen`, `bypass`, and `throwWhen`, the only first-class flush here ([Hold][hold]); the
  smallest change-study total and UART core.
- `Stream`/`Flow` with an operator library, first-class clock domains, and elaboration errors for latches, loops and
  width mismatches: the best seeded-bug reporting (17 of 18).
- SpinalFormal runs SymbiYosys from Scala; VexRiscv and SoC generators.
- Costs: `StreamFifo`'s default latency silently changes timing and capacity, and `ClockGating` is glitchy (no
  latch).

### DFHDL

- Dataflow, register-transfer and event-driven domains in one syntax ([Levels][levels]).
- `process` steps with `onEntry`/`fallThrough` ([FSMs][fsms]); widths as Scala types checked by the compiler;
  readable output keeping parameters, structs and enums ([Verilog output][output]).
- Costs: the dataflow domain's young lowering (ring +41% area), no component library, and the most failed attempts
  in the controlled rounds (compiler crashes and a miscompile).

### Amaranth

- Domain transformations: `EnableInserter`, `ResetInserter`, `DomainRenamer` ([Domain enables][domains]).
- Signatures checked by `wiring.connect`, data layouts as views over bits, a built-in Python simulator with typed
  VCDs, and `Assert`/`Print` in the language.
- Costs: `.eq()` truncates silently, and every `sync` signal resets unless marked `reset_less`.

### MyHDL

- The smallest API of the embedded DSLs (27 new vocabulary tokens, 3 days from Python), one of the oldest
  embedded HDLs (2003), simulated by its own event-driven simulator and converted to Verilog or VHDL.
- `intbv` range checks in simulation ([Ranges][ranges]).
- Costs: the convertible subset is found by trial, no records in converted code (per-field flip-flop blocks), and
  little recent maintenance.

### PyMTL3

- Function-, cycle- and register-transfer-level models in one framework ([Levels][levels]), one test suite across
  Python and Verilator simulation.
- Strict `Bits` widths, including index widths; readable output that keeps names and structs.
- Costs: dated docs, an adapter where a clock isn't named `clk`, and its generated IDCT arrays stalled open-source
  synthesis (no hardware results there).

### Hardcaml

- Functors over interfaces (records of signals with derived plumbing) for generic components, and a register spec
  that can carry a global enable ([Domain enables][domains]).
- Cyclesim with expect-test waveforms, and `hardcaml_verify` (SAT equivalence, NuSMV model checking).
- Costs: every register names its clock, a size parameter needs a functor (466 tokens), netlist-like output (`_N`
  names), and its library FIFO's registered output cost the UART +77% tool-gated power.

### ROHD

- A `Pipeline` with per-stage stalls ([Hold][hold]), and ROHD-HCL interfaces with timing contracts checked at
  composition ([Handshakes][handshakes]).
- An event-driven simulator in Dart that cross-checks against the generated SystemVerilog, and new IDE tooling
  with views linked to the source ([Debugging][debug]).
- Prototype-cloned payloads that carry added fields unedited ([Payloads][payloads]).
- Costs: ports stated three times, integer constants truncated silently, a stall that ran a squashed instruction,
  and a register-file read lowered as an AND-OR (lower power, a lowering accident rather than a design choice).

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
[ranges]: #arithmetic-as-value-ranges
[textgen]: #text-generating-elaboration
[scopes]: #replicated-scopes
[backward]: #backward-signals-and-sub-blocks-as-values
[domains]: #enables-and-resets-applied-to-whole-domains
[gating]: #clock-gating-derived-from-validity
[clocks]: #clocks-and-resets-as-typed-values
[rules]: #guarded-atomic-rules
[sequential]: #sequential-per-cycle-semantics
[fsms]: #sequential-code-compiled-to-state-machines
[levels]: #several-abstraction-levels-in-one-language
[output]: #verilog-output-as-a-deliverable
[sizes]: #sizes-as-types
[debug]: #debugging-in-source-terms

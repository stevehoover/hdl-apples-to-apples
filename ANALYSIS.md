# Analysis

What the comparisons show, across all designs. Numbers are in each design's `RESULTS.md` (definitions:
[METRICS.md](METRICS.md)); feature ratings and learning-curve assessments, with mechanisms and evidence, in each
`toolchains/<hdl>/features.toml` (taxonomy: [features.toml](features.toml)); per-toolchain experience in
`toolchains/<hdl>/README.md`. [DISTINCTIVE.md](DISTINCTIVE.md) summarizes the properties unique to one or a few
languages, and what each contributes. The evidence comes from these designs:

- The **ring** ([spec](designs/ring/SPEC.md), [results](designs/ring/RESULTS.md)): replication, a cyclic register
  structure, valid/ready conventions and payload handling.
- The **RISC-V** pipeline ([spec](designs/riscv/SPEC.md), [results](designs/riscv/RESULTS.md)): a five-stage RV32I
  core with forwarding, a load-use stall and branch squashes, cycle-exact against a pinned microarchitecture and
  verified with the `riscv-tests` suite. It exercises decode, a register file, pipeline hazards and backward
  (younger-to-older) signals, at about 1,400 flops.
- The **UART** ([spec](designs/uart/SPEC.md), [results](designs/uart/RESULTS.md)): full duplex, with 8-entry FIFOs,
  runtime-configurable framing and a 16x-oversampling receiver, specified cycle for cycle. It exercises state
  machines, sequential control and standard-library FIFOs, at about 240 flops.
- The **JPEG input** module ([spec](designs/jpeg-input/SPEC.md), [results](designs/jpeg-input/RESULTS.md)): a
  drop-in replacement for a module of an open-source Verilog JPEG decoder (a marker parser with three handshaked
  output streams, about 125 flops), plugged into the unmodified decoder. It measures integration with existing
  Verilog, with its boundary (names, reset style, cycle behavior) dictated by existing code.
- The **JPEG IDCT** ([spec](designs/jpeg-idct/SPEC.md), [results](designs/jpeg-idct/RESULTS.md)): the same
  decoder's two near-identical 1-D IDCT modules, replaced by one definition specialized into both: reuse and
  parameterization, in a multiplier-heavy datapath (about 2,100 flops for the pair).
- The **JPEG 2-D IDCT** and **JPEG output** stages ([2-D IDCT](designs/jpeg-idct2d/SPEC.md),
  [output](designs/jpeg-output/SPEC.md)): each a module of the decoder and its whole subtree as one synthesis unit
  (about 9,600 and 33,000 flops, mostly RAMs), with internal hierarchy free: composition and stitching overhead.
- The **RISC-V change study** ([spec](designs/riscv-change/SPEC.md)): each language's RISC-V core changed in five
  steps (a size parameter, added and removed logic, a deeper pipeline, a pipeline-wide hold): changing existing
  code rather than writing it.
- The whole **JPEG decoder** ([spec](designs/jpeg-decoder/SPEC.md), [results](designs/jpeg-decoder/RESULTS.md)):
  the three stages above reused, plus entropy decoding with generated Huffman tables (about 30,000 flops):
  composition at scale and elaboration-time computation.

Findings will be revised as designs are added.

## At a glance

- **Every HDL expressed every design**, cycle-exact: the ring, a RISC-V core, a UART, and an existing Verilog JPEG
  decoder's parts and then the whole decoder; all 21 pass RTL and gate-level simulation on each, except PyMTL3's
  stand-alone IDCT (its synthesis stalls in the flow) and Kanagawa's sequential UART variant (RTL only). But the HLS
  languages (XLS, Kanagawa) only as RTL in their own syntax: their schedulers can't produce a pipeline with forwarding
  and stalls (XLS's own scheduling of an instruction-at-a-time processor takes 2.2-2.9x the cycles), a UART's fixed
  timing or a host's fixed protocol, and Filament's timeline types can't describe any of the designs' timing (all use a
  trusted state primitive).
- **Hardware is mostly a wash, once designer choices are aligned**: 17-20 of the 21 languages come within 7% of
  SystemVerilog's area on each design, and the median difference in tool-gated power is 0-7% per design. The
  exceptions trace to execution models and idioms more than to languages: Kanagawa (+3% to +53% area) and XLS
  (+5% to +16%) from their execution models, option types (Clash, Spade), Hardcaml's registered library FIFO.
  Before alignment, the implementations' own choices (a write-through read from the register file's write mux,
  registers loaded with values nothing reads, updates synthesis can't infer an enable from) moved tool-gated power
  by up to +130%, and SystemVerilog's UART had one too ("Aligning designer choices").
- **Code size separates languages by their pipeline and decode abstractions**: on the RISC-V core, Silice and
  TL-Verilog (0.77x SystemVerilog's core characters) and SpinalHDL's Pipeline API (0.86x) are smallest;
  the Python/Dart DSLs ~1.35-1.6x; Filament 3x. TL-Verilog's lead is much smaller than on the ring (0.61x), as a
  CPU's bulk is decode and ALU, which every language writes alike. In LLM tokens (what code costs an AI), novel
  notation costs more: TL-Verilog's sigils put it at 0.94x on the RISC-V core, behind Silice (0.81x) and
  SpinalHDL (0.86x), level with Chisel. On the UART and the decoder's modules, which have no pipelines, cores fall
  within about 0.76-1.6x SystemVerilog's (Filament 2.7-3.5x): most languages write such logic alike.
- **Delivering the logic as the required Verilog module costs 0 to about 500 LLM tokens** beyond the language's own
  component ("Code tiers", below): nothing in VHDL and little in SystemVerilog, DFHDL and Veryl; most in Kanagawa,
  XLS, Bluespec, PyMTL3, Amaranth and TL-Verilog. Only XLS and Kanagawa need a hand-written SystemVerilog adapter
  everywhere (Filament and PyMTL3 only where a design's clock isn't named `clk`); every other language names,
  flattens and clocks its ports itself.
- **Toolchain maturity matters at this scale**: building the RISC-V core hit miscompiles or compiler crashes in
  Kanagawa, DFHDL, Spade, PipelineC and Pyrope (see Toolchains).
- **The UART, a design of state machines and FIFOs, ended up as RTL in every language.** Every sequential or
  scheduled style (Silice's algorithms, PipelineC's `__clk()`, XLS's and Kanagawa's schedulers) was rejected for its
  cycle timing, so the implementations converged: area within -5% to +4% of SystemVerilog's for 18 of 21, core size
  0.76-1.37x (Filament 2.7x). Eight used a standard-library FIFO; whether one could be used depended on its
  cycle-level timing, which its documentation rarely stated.
- **Given timing tolerance, sequential styles still kept the timebase in RTL, and cost hardware.** The `@sequential`
  UARTs (Silice, PipelineC, XLS, Kanagawa, Bluespec), checked by transactions rather than cycles, all kept the prescaler
  and line handling as per-cycle RTL and sequenced only frames. Bluespec's `StmtFSM` stayed cycle-exact and shrank its
  core 17% for 9% more area; the others cost 14-52% more area, and Kanagawa's scheduled threads 3.8x (and they can't
  pass gate-level simulation: they depend on its runtime's startup). Where control flow costs cycles they also act
  later: back-to-back frames 1.6-3.3 cycles apart (PipelineC, Silice), and received bytes appearing 47 cycles (Kanagawa)
  after their stop bit's middle, against 7 for the cycle-exact designs (XLS's measured 246 is an artifact: its port
  drops `rx_valid` between entries, so queued entries count).
- **Every HDL can replace a module of existing Verilog, 17 of 21 without a SystemVerilog adapter.** What a language
  adds to the host's module namespace varied more than the code it takes: from one module to dozens of global
  helper modules (PipelineC, Filament).
- **Every HDL could write a module once and specialize it, but only SystemVerilog and Veryl kept it shared in the
  Verilog.** Replacing the decoder's two IDCT copies (6,584 tokens) with one definition took 1,311-2,354 tokens
  (Filament 4,286); every other language emitted the logic again per specialization.
- **Changing existing code, the cost was in how far a change spread.** Changing each RISC-V core in five steps
  rarely failed, but the same change touched 26 tokens of SystemVerilog or Chisel and 650-1,800 of Silice,
  TL-Verilog or Filament (a pipeline-wide hold), and a size parameter 170 tokens where widths are values and
  500-1,400 where they're types ("Changing a design").
- **The whole JPEG decoder composed each language's own stages with their logic unchanged in 18 of 21.** Reuse cost
  naming (same-named types clashed in most languages) more than logic. Composition styles differed most on same-cycle
  backward signals: free with port lists, a forward declaration where sub-blocks are calls or values, and impossible
  between XLS's procs coupled both ways. Every language generated the Huffman tables at elaboration, though Spade,
  Kanagawa and Filament strained to ("The whole decoder").
- **AI agents wrote every implementation**, and their failed attempts tracked toolchain maturity and how well a
  language's execution model fits the design (DFHDL, Pyrope, Silice, XLS, Kanagawa and PipelineC failed most) more
  than a language's exposure in training data ("Working with an AI").

## Hardware: the language mattered only through idioms and execution models

All 21 HDLs produce 76 flops' worth of ring, and 16 of them (plus most variants) synthesize to the *same* 167-cell
sky130 netlist as the SystemVerilog baseline: when a language lets the designer state the structure, open-source
synthesis erases the differences. The exceptions are instructive, because each traces to a specific cause:

- **Option types (Clash +14%, Spade +17% area).** `Maybe Packet`/`Option<Packet>` registers compile to `'x`
  payloads for `Nothing`/`None`, which Yosys/ABC don't exploit as don't-cares, so data gets gated with valid bits.
  (Spade's figure was +37% while an adapter passed the payload's raw bits to the ports; its in-language module now
  unwraps them with `unwrap_or_undef`, an undefined payload synthesis can simplify. Clash's was +35% while each
  stop also output a `Maybe`, a designer choice, now a valid bit and payload as in SystemVerilog.) The `@valid-bit`
  variants (a separate valid bit and an unconditionally registered packet, still idiomatic) recover the baseline:
  Spade's netlist matches SystemVerilog's exactly, Clash's is within one cell. Most of Clash's remaining overhead is
  the `'x` *reset value* of `register (repeat Nothing)` (about a third of the original +35%).
- **HLS execution models (XLS +16%, Kanagawa +53%).** Both could only match a cycle-exact spec by pinning their
  schedulers (one stage, zero latency). XLS's channels always carry a ready (so per-output "already done" flops)
  and all proc state is reset; Kanagawa needed every ring flop behind an enable and its own reset sequencer. These
  costs are the price of an abstraction the ring can't use, not of bad code.
- **DFHDL's dataflow domain (+41%).** The timing-agnostic domain expresses the ring, but its payload registers stay in
  the reset domain, where DFHDL holds registers without a reset value during reset (an enable flop each: the RT ring's
  figure before it moved them to a no-reset domain; +1% tool-gated).

Power differences are small and track flop count and gating more than language.

On the **RISC-V core**, area is within -6% to +6% of SystemVerilog's (66,500 µm², ~1,360-1,400 flops) for all
but three languages, again with traceable exceptions:

- **Execution models**: Kanagawa (+14%) and XLS (+14%, and every state element reset, including the register
  file, which XLS can't opt out of) as on the ring; Spade (+11%) from option-type payloads and its stall
  implementation (below).
- **Reset and enables**: most implementations reset only the PC and valid bits (36-107 flop bits; XLS resets all
  1,394, Kanagawa 376). Veryl first wrote its reset in the same clocked block as the pipeline payload, so the
  payload held during reset and nearly every flop became an enable flop (1,391 bits vs ~1,090-1,120): +11%. That
  was a designer choice (a reset-less block for the payload is as idiomatic): now +4%. SystemVerilog did the same
  until it was restructured to reset only control state (as ASIC style guides such as lowRISC's recommend), which
  took it from 70,600 to 66,500 µm². ROHD (-6%) has no such simple cause: its reset and enable counts are typical
  (its register-file read lowers to an AND-OR: "Aligning designer choices"). (FPGAs initialize every flip-flop at
  configuration, so FPGA-oriented code often resets nothing; the report's Reset flops column shows each
  implementation's choice.)
- **Register-file arrays**: 31 or 32 entries depending on the language's array model (VHDL `(1 to 31)`, BSV
  `RegFile(1, 31)`, TL-Verilog `/xreg[31:1]` vs Veryl's 0-based-only arrays, Chisel `Mem(32)`): ~30 flops, +3.5%
  area and ~+4% tool-gated power (measured on SystemVerilog). Pyrope's memory primitive was the only register file
  Yosys mapped to iCE40 block RAM (1,602 LUTs vs ~3,000-4,500).
- **Critical paths vary more than the logic does**: 14.4-20.9 ns for the same microarchitecture, Spade aside
  (Yosys's `abc` maps for area without a delay target; a trivial SpinalHDL change moved its path from 17.6 to 13.6
  ns, and the alignment moved several by up to 6 ns either way), so compare them only coarsely. One has a cause in
  the code: Spade's stall (`reg[!stall]`) freezes every pipeline register at and before the stalled stage, so its
  enable fans out to ~250 flops where the other designs hold ~100 and load a bubble (31.7 ns). Spade's figure is
  mostly the flow's: nothing buffers high-fanout nets (Yosys and ABC don't, even with a delay target), so the stall
  net's slew alone is ~25 ns; a physical flow's buffer tree would cut that to well under a nanosecond. Every
  implementation's worst path has such a net (fanouts of 250-450 with 5-17 ns slews, e.g. register-file read
  selects). ABC's buffering doesn't level this: it buffers only combinational nets, so it helped implementations
  whose read select is combinational (TL-Verilog, 8.7 ns) and not those that drive it straight from a flip-flop
  (SystemVerilog, 12.0 ns). Logic depth (cells between flip-flops) avoids the artifact: 28-30 levels for Filament,
  Hardcaml, MyHDL, DFHDL, Silice, Veryl, Chisel, PyMTL3, SystemVerilog and TL-Verilog; 32-34 for Kanagawa,
  PipelineC, Pyrope and ROHD; 38-39 for Amaranth, SpinalHDL, XLS, Bluespec, Clash, Spade and VHDL.

On the **UART**, area is within -5% to +4% of SystemVerilog's (10,440 µm², 242 flops) for 18 languages. The
exceptions are library components and execution models:

- **A library FIFO with registered outputs**: Hardcaml's first-word-fall-through `Fifo` (a synchronous-read RAM plus
  an output register, a write-collision bypass, a fill count and level flags: 295 flops vs ~240; +15%). Veryl's
  `$std::fifo` registers its output and flags by default; with both off (`DATA_FF_OUT`, `FLAG_FF_OUT`), like
  SystemVerilog's FIFO, +4%. The library FIFOs that read the oldest entry combinationally (Veryl's so configured,
  Chisel `Queue`, Amaranth `SyncFIFO`, PyMTL3 `NormalQueueRTL`, SpinalHDL `StreamFifo` at `latency = 1`, Bluespec
  `mkSizedFIFOF`) cost no more area than hand-written ones.
- **HLS execution models, again**: XLS (+11%; all 240 flops reset) and Kanagawa (+12%; enables and a reset
  sequencer, and the greatest logic depth, 20 levels against 10-13 for the rest).
- Critical paths are 4.3-6.2 ns, except Kanagawa (7.0).

## Aligning designer choices

A comparison of languages needs every implementation to build the same microarchitecture, and the first round's
agents made choices of their own that changed hardware without changing behavior. So every implementation was
reviewed against SystemVerilog's, attributing gate-level power to registers (each gate's power, from OpenSTA,
assigned to the registers its logic feeds) and measuring each suspect pattern by injecting it into the
SystemVerilog design. Where a fluent user of the language could equally have written SystemVerilog's choice, the
implementation was changed to it, idiomatically (with any variant that is the base code plus a flag); where the
language or its compiler forces or strongly encourages a difference, it was left and is documented here. The
effort data ("Working with an AI") describes the original implementations. In one case SystemVerilog was the
outlier: its UART FIFO pointers (`wr <= wr + push`) gave synthesis no enable to infer, so it was fixed
(`if (push) wr <= wr + 1`: -19% tool-gated power) and every hand-written FIFO follows it.

The designer choices found, with their costs in tool-gated power unless noted:

- **No hold path, no enable.** Yosys infers a load enable, which clock gating needs, only from a path on which a
  register keeps its value. Write-through that reads the register file's write mux, rather than the old value plus
  an explicit bypass, left the RISC-V cores of Filament, PipelineC and XLS ungated (+90-130%). Updates written as
  recurrences (`x + cond`, AND/OR forms, a FIFO's `count + push - pop`) or as a reset followed by a separate
  update lost enables in UART FIFOs and across JPEG input (TL-Verilog, DFHDL, SpinalHDL, Clash, Bluespec, and
  others' `ended` flags). So did an output computed from a register's next value (Clash), and a word written a bit
  at a time (`bit_select(i, 1).eq(b)` in Amaranth, `replaceBit` in Clash, per-bit writes of a reset register in
  Veryl and Pyrope), which gives each bit its own enable and clock gate where SystemVerilog's
  `rx_d[rx_bit] <= vote` gets one for the word (UART +8-10% each).
- **Loading values nothing reads, instead of holding.** The IDCT's multiplier operands loaded every cycle ("don't
  care when unused") rather than only at the indices whose products are used: +33-45% in Bluespec, Filament,
  Pyrope, Silice, Spade and TL-Verilog, all now within 5% of SystemVerilog. On the RISC-V core, the wrong-path
  instruction loaded into ID on a taken branch, where SystemVerilog's holds (+8%, 11 HDLs), and unused
  source-register numbers zeroed before the register-file read, toggling its mux selects (+10%, 9 HDLs). In the
  UART, sub-tick counters counting while idle, vote samples shifted every tick rather than captured at samples 7
  and 8, and receive registers rewritten every idle cycle (~8% in each of Amaranth, MyHDL, ROHD and PyMTL3).
- **Resetting data.** Resetting datapath registers, or holding them during reset, costs logic: Veryl's RISC-V +11%
  area; Bluespec's RISC-V; the IDCT datapaths of Spade, Pyrope, Silice, Hardcaml, Clash and Kanagawa; UART data
  registers. (Without the reset, flops map to sky130 enable flops, raising ungated power slightly, as in
  SystemVerilog.)
- **Structure.** Constant NOP bubbles instead of valid bits (+8%; VHDL, XLS); LUI, AUIPC, addresses and JALR
  targets routed through the ALU instead of a separate adder and result mux (+2%; Chisel, DFHDL, SpinalHDL);
  whole-frame UART transmit shift registers (Silice, Spade, TL-Verilog, Kanagawa, XLS) and received bits shifted
  in at the top, then realigned by a barrel shifter; Clash's per-stop `Maybe` ring output (21 points of its +35%
  area) and sum-typed UART transmitter; Veryl's library FIFO with its registered outputs left on; Spade's
  combinational `txd` (the spec says registered); in JPEG input, Clash's segment kind and length inside its phase
  constructors, and TL-Verilog's and Bluespec's segment length decrementing through entropy-coded data;
  TL-Verilog's ring reset gating validity before, not after, the exit compare (one cell).

Aligned, and with Yosys's FSM extraction off (below), the median difference from SystemVerilog's tool-gated power
fell from 17% to 5% on the RISC-V core, 14% to 4% on the UART, 10% to 3% on JPEG input and 8% to 3% on the IDCT;
median area differences stayed 1-4%. Code size
moved little, except where a structure was replaced (TL-Verilog's UART core: 960 to 1,193 tokens). A test added
along the way (an FF C0 inside a JPEG frame header) found a latent bug in DFHDL and Kanagawa, and five more
implementations not writing header fields in input gaps as the original does; all are fixed.

What remains is the languages' and tools', documented rather than aligned:

- **Option types** (Clash `Maybe`, Spade `Option`): `'x` payloads cost gating logic (ring +14% and +17% area).
- **HLS execution models**: XLS resets all proc state and adds channel bookkeeping (RISC-V +16%); Kanagawa's
  runtime adds a reset sequencer and enables on every write, and its IDCT operands can't be registered in a
  latency-0 method (+55%).
- **Pipeline APIs that load the payload on a squash** (Spade, SpinalHDL's `StageLink`, ROHD's `Pipeline`).
- **Library FIFOs**: Hardcaml's first-word-fall-through `Fifo` (UART +77%; its non-showahead mode fails the spec's
  timing), ROHD-HCL's `Fifo`, which resets its storage (+31%), Veryl's library word counter.
- **Array models**: 0-based arrays give a 32-entry register file where SystemVerilog's has 31 (~+4% power, +3.5%
  area).
- **Lowering accidents**: Chisel (CIRCT) lowers a register written in three or more `switch` arms to an array mux
  that includes itself, with no enable (IDCT +8%); ROHD's `selectIndex` register-file read becomes an AND-OR
  rather than a mux tree (RISC-V -14%; SystemVerilog with an AND-OR read: -19%).
- (A flow artifact, now removed: Yosys's FSM extraction re-encoded whichever state registers it recognized one-hot,
  depending on incidental code shape (initial values, how Spade emits `match`), and the re-encoded registers lost
  their enables, so clock gating couldn't use them. It put a -10% to -19% group below SystemVerilog on JPEG input.
  sky130 synthesis now skips it (`-nofsm`, as `METRICS.md` says): SystemVerilog's tool-gated power fell 17% on
  JPEG input and 8% on the UART, and every JPEG input implementation is within 8% of it but Kanagawa's (+22%) and
  ROHD's (+14%). A second pass over the UART found the rest of Clash's, Amaranth's and Veryl's gaps (+10% to
  +18%) to be designer choices that hid hold paths (above), now level with SystemVerilog; Pyrope's +11% is half a
  flow artifact: LiveHD's memory wrapper marks its array `ram_style = "block"`, so Yosys builds a memory despite the
  flow's `--no-implicit-memories` and pulls each FIFO's read pointer back out as an ungated register.)

**The lesson**: most of the power spread between languages came from designer choices and from what open-source
synthesis can infer from a description (an enable only from a hold path; a mux tree or an AND-OR from how an array
read is written), not from the languages. A comparison of HDLs has to align such choices before it measures
anything, and a reviewer needs power attribution to find them: every implementation passed its testbench.

## Power: clock gating

The `@low-power` variants clock (or load) each stop's packet registers only when a packet moves on. The flow
measures each as written and with clock gates inserted by synthesis from register enables ("tool-gated"; Yosys
`clockgate`), with power from the gate-level simulation's activity on every net. Power is at 100 MHz with ideal
clocks, so savings in a real clock tree would be larger.

| Mechanism | HDLs | Area (µm²) | Power (mW) | Extra core tokens |
|---|---|---|---|---|
| None (base) | most | 2,435 | 0.490 | |
| Clock gates written explicitly (gated clocks, gate primitives bound to the sky130 cell) | Chisel, SpinalHDL, ROHD, Bluespec, Pyrope, Silice | 2,521 | 0.308 | +12 (SpinalHDL) to +117 (Pyrope) |
| Clock gates derived from validity (when-conditions + `--clkGate`) | TL-Verilog | 2,505 | 0.304 | +60 (a `/continue` scope); a single `?$valid` line gates idle stops only: 0.423 mW, +0 |
| Register enables, as written / tool-gated | SystemVerilog, Amaranth, PipelineC | 3,173 / 2,522 | 0.541 / 0.308 | +7 (SV) to +34 (Amaranth) |
| Enables derived from option types, as written / tool-gated | Clash (`autoReg`), Spade (`enum_clock_gating` pass) | 3,503 / 2,853; 3,557 / 2,907 | 0.568 / 0.342; 0.581 / 0.355 | +7 (Clash), +13 (Spade) |

- **Every route to the same gates gives the same result.** Explicit gates, TL-Verilog's derived gates, and enables
  converted by synthesis all reach ~2,520 µm² (+3.5%) and ~0.308 mW (-37%). Enables alone cost power (the enable
  muxes outweigh the avoided toggling); their value is as input to clock gating, which synthesis tools provide.
- **So the language's contribution is expressing *when* registers needn't load, cheaply.** Clash's `autoReg`
  (+7 tokens), an SV `if` enable (+7) and Spade's optimization attribute (+13) are nearly free; explicit gated
  clocks cost more, mostly to bind a clock-gate cell the language doesn't know (black boxes, `import "BVI"`, inline
  Verilog), and in Silice and Pyrope a module per stop to give each register its own clock. Clash and Spade keep
  their option-type logic overhead, so their gated rings use ~11-15% more power than the others'.
- **Automatic gating from validity is rare and narrow.** TL-Verilog derives clock gates from when-conditions it already
  uses for validity (the only compiler here that derives gates from validity; Pyrope's also emits gates, from
  conditional calls); Clash and Spade derive enables from option types (opt-in); XLS and Silice (algorithm pipelines)
  derive enables for pipeline registers, which the ring (state with feedback) can't use. Kanagawa documents automatic
  gating, but version 1.4.0 rejects it (not yet implemented in its backend). The IDCT shows the payoff where values are
  unused on a schedule ("Reuse and parameterization").
- **Granularity follows the validity model.** In TL-Verilog, one `?$valid` line over a stop's logic gates idle
  stops (-14%, at no code cost); gating at the others' finer "forwarding" granularity took a `/continue` scope under
  `?$continue` (-38%).
- **Measure activity, don't estimate it.** With only the ports' activity annotated, OpenSTA estimated the clock-gate
  enables' probabilities from the logic structure and got them wrong by tens of percent (showing gating saving 12%
  instead of 37%, and Clash's structurally different logic as the lowest power); the flow now annotates every net
  from gate-level simulation.

On the **RISC-V core**, synthesis-inserted clock gating halves power in every language (SystemVerilog 9.15 -> 4.46
mW, from ~1,300 enable flops, mostly the register file; 4.39-4.98 mW tool-gated except ROHD, 3.83, and XLS, 5.16).
Before alignment it didn't for three: PipelineC (8.07 mW tool-gated), Filament (8.58) and XLS (9.62) got 3-6 clock
gates instead of ~35, as did TL-Verilog's first version (8.68). Each wrote the register file's write-through by
reading each register's value *after* this cycle's write (PipelineC writing `regs[]` before reading it; Filament's
read muxes taking the write muxes' outputs; XLS updating its register state before decoding; TL-Verilog's
`$value = ... ? ... : $RETAIN`, read at WB's stage), so the write mux feeds both the flop and the read path and
Yosys doesn't infer an enable flop. Each language can as easily read the old value and bypass explicitly, as
SystemVerilog does; so aligned, all three gate (34-39 clock gates: PipelineC 4.50 mW, Filament 4.68, XLS 5.16, its
remaining +16% from resetting all proc state and its channels' bookkeeping). So **how a design expresses state
retention, more than its language, determines what power optimization synthesis can do**, though a language's
semantics can make the costly form the natural one ("Semantics that needed care"). TL-Verilog's register file is
when-conditioned state (`?$wr` with `<<1$Value`) and an explicit bypass (+41 core tokens over its first version):
4.46 mW tool-gated, and 4.45 mW with SandPiper's own clock gating instead (`@low-power`, the same code compiled with
`--clkGate`; 4.31 with synthesis gating added), which also gates the pipeline stages' flops under `?$valid`. That
stage gating alone saves little (8.38 mW in the first version), since a CPU's stages are rarely idle.

On the **UART**, synthesis-inserted clock gating cuts power by two thirds to four fifths in every language (1.05-1.39
mW as written, 0.25-0.45 mW tool-gated, from 27-43 clock gates), since FIFO entries and shift registers load rarely,
even in the busy loopback workload. Hardcaml keeps the most (0.45 mW, +77% over SystemVerilog's 0.252, from its
library FIFO), then XLS (0.35), ROHD (0.33; ROHD-HCL's FIFO resets its storage) and Kanagawa (0.32). The
`@low-power` variants, gated in the source, are next.

## Generic transport: who can carry arbitrary payloads, and how

The `payload-generic` feature asks whether a component like the ring can carry any payload without depending on
its type. Every HDL with an `@generic` variant proves its rating with a working, testbench-verified ring
(TL-Verilog's base ring is already generic, so it has no variant):

| Level | HDLs | Mechanism |
|---|---|---|
| 3: Structural | TL-Verilog | `$ANY`: no payload type exists anywhere; the ring routes whatever fields the producer sets and the consumer reads |
| 2: Inferred | Clash | No type signatures needed: GHC infers `ring` polymorphic in the payload *and* N (`Vec n (Maybe (Index n, a))`) |
| 1: Explicit (type parameter) | SystemVerilog, VHDL-2008, Veryl, Bluespec, Spade, Pyrope, XLS, Kanagawa, Chisel, SpinalHDL, DFHDL, Amaranth, Hardcaml, PyMTL3, ROHD; PipelineC (unchecked macro) | `parameter type T`, generics/templates, `Ring[T <: Data]`, functors, a shape argument |
| 1: Width only | MyHDL, Silice, Filament | Payloads are bit vectors; widths are inferred (MyHDL, Silice) or parameters (Filament), fields packed by hand |

Findings:

- **Genericity is nearly free where it exists.** Core code barely changes (Chisel, SpinalHDL, Amaranth, Hardcaml,
  Bluespec, Kanagawa, XLS: within 8 core tokens), the hardware never changes, and Clash's generic ring is *shorter*
  (109 vs 157 core tokens) because inference removes the signatures and the `Packet` type. The cost shows up in
  languages where types are heavy: VHDL-2008 needs a generic package plus an interface-package generic to get an
  array of a generic type through a port (794 vs 477 total tokens).
- **Explicit vs inferred vs structural are different things.** With type parameters, someone still defines the
  payload type and threads it through. With inference (Clash), the ring's author writes no types, but the payload is
  still a value of some type. With `$ANY` (TL-Verilog), there's no payload type at all: fields are individual
  signals that flow where they're consumed, so adding a field touches only the producer and the consumer. Of 21
  HDLs, only TL-Verilog has this.
- **Docs vs implementation.** Pyrope's documentation describes inferred templates, but LiveHD requires the type to
  be bound explicitly at the call (and can't register tuple payloads); it's rated on what works.

## Code: where the abstraction comes from

Core size of the ring's logic (by the rule in [METRICS.md](METRICS.md) "Core regions"), in LLM tokens /
non-whitespace characters: TL-Verilog 120 / 258; Kanagawa 131 / 350; PipelineC 148 / 383; Amaranth 155 / 421;
Clash 157 / 442; SpinalHDL 158 / 392; Chisel 161 / 392; SystemVerilog 180 / 436; Pyrope 186 / 486; Veryl 197 /
452; MyHDL 198 / 624; DFHDL 205 / 574; Spade 206 / 509; Silice 223 / 512; XLS 251 / 558; Hardcaml 256 / 633; VHDL
270 / 679; PyMTL3 291 / 662; ROHD 291 / 767 (including its packet class); Bluespec 308 / 795; Filament 317 / 742.
(The "Feature level vs code size" chart in the report relates these to each feature.) The two measures mostly
agree; Python's familiar notation tokenizes compactly (MyHDL is 1.1x SystemVerilog in tokens but 1.4x in
characters). What made code shorter:

- **Implicit payload handling** (`$ANY`, above) and **implicit registers**: TL-Verilog's `>>1$ANY` ("the upstream
  stop's value last cycle") replaces register declarations, updates and staging, which every other language spells
  out (as `Reg`/`register`/`reg` expressions at best, processes at worst).
- **Inferred declarations.** Languages rated 2 on declaration burden (Chisel, SpinalHDL, Clash, Spade, Pyrope,
  Hardcaml, DFHDL, XLS) cluster in the middle of the range; the most verbose (VHDL, MyHDL, PyMTL3) declare signals
  separately. Inference helps, but less than removing the need for registers and payload plumbing.
- **Library valid/ready types** (Chisel `Decoupled`, SpinalHDL `Stream`, ROHD/PyMTL3 interfaces) shorten interfaces
  more than logic; their cores are mid-pack.
- **Being verbose by construction.** Filament instantiates every gate as a component to type its timing; PyMTL3's
  strict index widths forced elaboration-time wiring; Bluespec pays for methods, `RWire`s and a synthesis wrapper,
  in exchange for deriving `in_ready` from a guard; ROHD's packet type is a class with its own constructor and
  clone method.

On the **RISC-V core**, in LLM tokens / characters: Silice 1,470 / 3,023; SpinalHDL 1,560 / 3,414; Chisel 1,696 /
3,771; TL-Verilog 1,705 / 3,039; Veryl 1,735 / 3,891; SystemVerilog 1,812 / 3,951; DFHDL 1,858 / 4,150; Bluespec
1,863 / 4,356; Pyrope 1,925 / 3,992; Clash 2,147 / 4,585; Hardcaml 2,225 / 4,605; PipelineC 2,235 / 4,691; VHDL 2,253
/ 5,377; Amaranth 2,281 / 5,359; Spade 2,321 / 5,124; XLS 2,339 / 4,809; Kanagawa 2,351 / 5,580; ROHD 2,392 / 5,736;
MyHDL 2,524 / 6,194; PyMTL3 2,603 / 5,296; Filament 6,056 / 12,194. Silice and TL-Verilog write the least
(characters), but TL-Verilog's sigil-dense notation (`|cpu>>1$rd`) tokenizes into more pieces. The spread (outside
Filament) is narrower than the ring's, and different things matter:

- **Pipeline constructs that carry values down the pipeline** save the most: Silice's `always` pipeline (variables
  trickle to later stages; `^=` sends hazard and bypass values back), TL-Verilog's `|cpu` pipeline (`>>N`
  references to older instructions), and SpinalHDL's Pipeline API (`Payload`s registered into every later stage
  that reads them; `haltWhen`, `throwWhen` and `bypass` express the stall, squash and forwarding). The others
  declare a record per pipeline register and copy fields stage to stage.
- **Pipeline constructs that don't fit feedback** don't help: Spade's `pipeline` with `reg[!stall]` references other
  stages but has no flush (its core's size is mostly typed decode); ROHD's `Pipeline` handles stalls, but its stage
  values are single-use SSA proxies; Pyrope's `stage`/`pipe` (no stall, unused by its agent) and Silice's algorithm
  pipelines are feed-forward or FSM-based; XLS's and Kanagawa's schedulers don't forward. All of these designs carry a
  hand-written valid bit for squashes.
- **Decode is the bulk, and every language writes it alike**: enum/ADT pattern matching (Clash, Spade, Bluespec)
  is clearer, but not shorter than `case` tables. Python and Dart DSLs pay ~35-60% for host-language plumbing
  (`.eq`, `Signal(...)` declarations, per-field registers in MyHDL, no signed operators in PyMTL3).
- **No structs** cost most: Filament (every field and gate an instance, 3x) and MyHDL (per-field flip-flop
  blocks).

On the **UART**, in LLM tokens / characters: SpinalHDL 981 / 2,603; Chisel 1,013 / 2,602; Amaranth 1,046 / 2,727;
Silice 1,060 / 2,298; Pyrope 1,071 / 2,360; Bluespec 1,079 / 2,590; PyMTL3 1,114 / 2,675; DFHDL 1,138 / 2,713; Clash
1,181 / 2,854; TL-Verilog 1,193 / 2,296; Kanagawa 1,194 / 3,177; PipelineC 1,271 / 3,074; SystemVerilog 1,294 /
3,174; Veryl 1,295 / 3,082; MyHDL 1,339 / 3,659; Hardcaml 1,380 / 3,421; Spade 1,533 / 3,898; ROHD 1,614 / 4,656;
VHDL 1,625 / 4,057; XLS 1,770 / 3,949; Filament 3,491 / 8,282. The spread outside Filament (0.76-1.37x
SystemVerilog's tokens) is narrower than the ring's. What mattered:

- **Encoding state in data saved code, but partly by a designer choice.** TL-Verilog's receiver keeps one counter
  holding the bit index and sample number; Silice uses busy flags and counters. Five transmitters (TL-Verilog,
  Silice, Spade, Kanagawa, XLS) first sent a whole-frame shift register with a count of bits left; aligned to
  SystemVerilog's state machine (a 9-bit shift, parity computed at the load, a registered `txd`), TL-Verilog's core
  went from 0.57x SystemVerilog's characters to 0.72x (still the fewest, with Silice's) and from 960 to 1,193
  tokens.
- **Library FIFOs help**: the three smallest in tokens (SpinalHDL, Chisel, Amaranth) and Bluespec use one; Silice
  and TL-Verilog wrote their own, generic over the entry (a Silice unit with `sameas`, a TL-Verilog macro over a
  replicated scope).
- **FSM constructs don't shrink code by themselves.** SpinalHDL's `StateMachine` and Amaranth's `m.FSM` are among
  the smallest; ROHD's `FiniteStateMachine` (transitions and actions declared separately, repeating conditions,
  with registers outside it: 1.25x) and Hardcaml's `Always.State_machine` (no per-state data, so separate
  registers: 1.07x) are not. Clash's and Spade's receiver states carry their data (`Receiving Pos ...`), which
  reads clearly but isn't short (0.91x, 1.18x). (Clash's transmitter state was such a sum type too, until its `'x`
  payload when idle was found to cost enables.)
- **Typed literals and declarations** cost tokens: XLS (`u4:0` literals) is 1.37x SystemVerilog's tokens in fewer
  lines; VHDL is 1.26x.

**Code tiers.** Every design delivers a Verilog module with fixed names and ports, and each implementation is
measured in three tiers ([METRICS.md](METRICS.md) "Code tiers"): its core (the logic), its component (the logic
as an instantiable component of the language, with its natural interface) and its total (the module), adapters
and build settings included. Beyond the component, the module tier (LLM tokens):

| HDL | Module tier: ring / RISC-V / UART / JPEG | Component beyond core: ring / RISC-V / UART / JPEG | SV adapter |
|---|---|---|---|
| VHDL-2008 | 0 / 0 / 0 / 0 | 207 / 171 / 331 / 371 |  |
| SystemVerilog | 89 / 0 / 0 / 0 | 143 / 85 / 214 / 252 |  |
| DFHDL | 32 / 37 / 41 / 0 | 122 / 101 / 335 / 363 |  |
| Veryl | 172 / 59 / 61 / 58 | 111 / 95 / 164 / 293 |  |
| Pyrope | 105 / 111 / 174 / 0 | 97 / 62 / 160 / 334 |  |
| Hardcaml | 352 / 75 / 72 / 72 | 225 / 162 / 166 / 343 |  |
| SpinalHDL | 227 / 68 / 319 / 38 | 82 / 161 / 151 / 340 |  |
| Filament | 465 / 0 / 0 / 209 | 149 / 158 / 366 / 599 | JPEG |
| MyHDL | 381 / 96 / 119 / 147 | 151 / 100 / 216 / 218 |  |
| Spade | 212 / 193 / 318 / 41 | 44 / 101 / 114 / 351 |  |
| PipelineC | 269 / 184 / 321 / 4 | 96 / 112 / 165 / 443 |  |
| Chisel | 271 / 143 / 333 / 54 | 85 / 119 / 129 / 366 |  |
| Silice | 160 / 165 / 266 / 277 | 256 / 58 / 190 / 263 |  |
| Clash | 307 / 175 / 352 / 93 | 85 / 91 / 94 / 359 |  |
| ROHD | 458 / 100 / 440 / 109 | 202 / 213 / 262 / 534 |  |
| TL-Verilog | 207 / 179 / 276 / 470 | 18 / 26 / 47 / 86 |  |
| Amaranth | 323 / 288 / 418 / 115 | 146 / 158 / 192 / 316 |  |
| PyMTL3 | 343 / 107 / 440 / 280 | 120 / 167 / 152 / 318 | JPEG |
| Bluespec (BSV) | 502 / 238 / 522 / 80 | 132 / 159 / 160 / 570 |  |
| XLS (DSLX) | 490 / 252 / 329 / 414 | 124 / 132 / 222 / 380 | ring, RISC-V, UART, JPEG |
| Kanagawa | 386 / 334 / 381 / 567 | 94 / 50 / 116 / 242 | ring, RISC-V, UART, JPEG |

- **The module tier is mostly naming, flattening and clocking, and the language's mechanism sets its size.** Where
  the component already has flat, named ports (SystemVerilog, VHDL, and DFHDL and Veryl through annotations or
  settings), it is nearly free. Wrappers that flatten per-stop vectors or bundles cost 200-500 tokens (the ring in
  most languages; Bluespec everywhere, as it turns guarded methods into valid/ready ports with rules). XLS and
  Kanagawa can't name ports at all, so an adapter remains.
- **Where agents drew the component boundary is partly judgment**, most visibly on the JPEG module, whose natural
  interface many agents took to be the drop-in's (module tier near 0) while TL-Verilog's macro left every port's
  wiring to the module (470). Compare the module tier within a language across designs more than across languages
  on one design.
- **TL-Verilog's component is the leanest and its module tier mid-pack**: its macro adds only 18-86 tokens to the
  core, but its `\SV` module wires each Verilog port to a pipesignal (179-470 tokens). Its agent had no curated
  guidance for macros (such as Makerchip's macro guide), as no agent had for its language.

## State machines, sequential styles and library FIFOs

The UART asked each language to use its FSM constructs, sequential ("algorithm") styles and standard FIFOs where a
fluent user would, provided they met the spec's cycle behavior ([designs/uart/SPEC.md](designs/uart/SPEC.md)). From
the agents' reports ([designs/uart/ai-reports/](designs/uart/ai-reports/)):

- **No sequential or scheduled style fit a cycle-exact, tick-driven spec.** Each was considered and rejected for
  its cycle timing. Silice's algorithms spend cycles on control flow (entering a `while`, a `goto`, returning to a
  loop), so a timing-exact one is a one-cycle `while(1)`, i.e. an always block (Silice's own UART uses always
  blocks). PipelineC's `__clk()` FSMs group states and handshake on calls as the compiler decides. XLS's channel
  FIFOs can't give a `ready` independent of `valid` (and a two-stage schedule changes the cycle behavior), and
  Kanagawa's FIFOs are memories, which its `[[latency(0)]]` per-cycle method can't access. Bluespec's `StmtFSM` can
  be cycle-exact (its agent measured the costs: a `for` takes a cycle to initialize and one per iteration; `while`,
  `if` and `await` take none), so it is the `@sequential` variant's candidate. These styles suit designs whose
  timing the tool may choose; a spec that fixes every cycle, as interface protocols do, leaves RTL.
- **With the timing relaxed (the `@sequential` variants), the sequential styles work, but only for the sequencing.**
  A second testbench checks the same traffic by transactions: correct frames whose bits hold through the middle
  half of each nominal bit, frames received in order, an overrun pulse per dropped frame, and nothing about which
  cycle anything happens on ([designs/uart/SPEC.md](designs/uart/SPEC.md) "Variants"; every base implementation
  passes it too). It also measures promptness: the mean idle between back-to-back frames, and the mean latency from
  a received frame's stop-bit middle to its entry appearing (when the FIFO was empty); every cycle-exact
  implementation scores 0 and 7.3 cycles. Against each language's own RTL base (LLM tokens; area):

  | Style | Core | Total | Area | Flops | TX gap / RX latency (cycles) |
  |---|---|---|---|---|---|
  | Bluespec `StmtFSM` (`seq`, `while`, `await`) | 896 vs 1,079 | 1,587 vs 1,761 | +9% | 266 vs 244 | 0 / 7.3 (still cycle-exact) |
  | Silice algorithms | 886 vs 1,060 | 1,461 vs 1,516 | +14% | 276 vs 238 | 3.3 / 7.6 |
  | XLS procs, blocking channels, scheduled | 1,898 vs 1,770 | 2,483 vs 2,321 | +15% | 285 vs 240 | 0 / 245.9 (artifact, above) |
  | PipelineC `__clk()` FSMs | 1,280 vs 1,271 | 1,854 vs 1,757 | +52% | 356 vs 241 | 1.6 / 7.4 |
  | Kanagawa threads, scheduled | 919 vs 1,194 | 1,844 vs 1,691 | 3.8x | 1,463 vs 249 | 0 / 47.3 (gate-level sim fails) |

  - **Every style kept the timebase in RTL.** The prescaler, the synchronizer and anything that must happen every
    cycle stayed per-cycle code (an always block, a per-cycle function or proc, a `[[latency(0)]]` method, rules);
    the sequential code sequences frames. Control flow costs cycles in Silice, PipelineC and Kanagawa (entering and
    leaving loops, calls, thread reactions), so counting ticks in sequential code drifts: their agents instead wait
    for timestamps of a free-running tick count, as PipelineC's own UART library does. XLS's sequential procs only
    exchange bits and samples with a per-cycle PHY proc. Bluespec's statements cost no hidden cycles, so its
    `StmtFSM` counts ticks directly and stays cycle-exact (it passes the base testbench too).
  - **Code shrinks modestly**: the frame reads as its own description (start, data, parity, stops), but the per-cycle
    parts and the plumbing between them and the sequential code (globals, channels, timestamps) take back what the
    sequencing saves; Silice's, Bluespec's and Kanagawa's cores shrink 16-23%, XLS's grows.
  - **Hardware grows with what the compiler derives.** State registers per step, live variables held across
    cycles, and in Kanagawa FIFOs at every basic-block boundary: each at least 32 entries deep for every device in
    its library (8,501 flops, 27x the base's area), until its agent wrote a device definition for standard cells
    with 1-entry minimums (1,463 flops, 3.8x).
  - **Reset is where compiler-generated control is weakest.** PipelineC's derived FSMs have no reset (they rely on
    FPGA power-up values; its agent made them reset by overriding a library macro), and Kanagawa's scheduled
    hardware needs its runtime's reset and a ~20-cycle startup, which an ASIC netlist can't reproduce and the spec's
    immediate post-reset traffic can't wait for: it passes RTL simulation only. Silice's algorithms, XLS's procs
    and Bluespec's FSMs reset with the design's reset.
  - A bsc bug: StmtFSM's `repeat (n)` ran its body n-1 times when the body stalls two or more cycles (found only
    at divisor 3 and up).
- **Library FIFOs: the timing contract decided, and it was rarely documented.** Eight used a standard FIFO:
  Chisel `Queue` (defaults), Amaranth `SyncFIFO`, PyMTL3 `NormalQueueRTL`, Bluespec `mkSizedFIFOF`, Veryl
  `$std::fifo`, Hardcaml `Fifo` (`~capacity:7`, as its output register is an entry), SpinalHDL `StreamFifo` (only
  with `latency = 1`: the default makes an entry visible two cycles after its push and holds 9, which fails the
  testbench) and ROHD's `Fifo` (with the caller gating push and pop; its `ReadyValidQueue` accepts while full if the
  head leaves). Five have no FIFO (MyHDL, Pyrope, Silice, Filament, DFHDL); the rest have one with different timing
  (TL-Verilog's flow library bypasses when empty; PipelineC's `FIFO_FWFT` adds a cycle and an entry; Spade's
  `std::mem::fifo` and Clash's `asyncFIFOSynchronizer` are dual-clock). Most agents established the timing by
  reading the library's source.
- **FSM constructs differ in what they carry.** Amaranth's `m.FSM` mixes transitions and register updates in a
  state; SpinalHDL's `StateMachine` manages the state register (and adds a boot state unless
  `makeInstantEntry()`); ROHD's `FiniteStateMachine` separates them; DFHDL's `process` steps have transition
  semantics (`onEntry`, `fallThrough`) that express back-to-back frames directly, where others needed a shared
  "next frame" helper or, in Bluespec, rule urgency (`descending_urgency`). Clash's Mealy machines over ADTs and
  Spade's enums with payloads keep per-state data in the state.
- **Same-cycle feedback from a component's outputs to its inputs** (the transmitter's pop depends on its FIFO's
  `empty`) needed an explicit declaration in several languages: Spade `decl`, Pyrope `wire`, Hardcaml
  `Variable.wire`, PipelineC `#pragma FEEDBACK`, and Silice `output(!)` to suppress a false combinational-loop
  error (documented only in the error message).
- **Names collided with keywords or library names**: `tick` (Pyrope), `config` (XLS), `bit` (MyHDL, emitted
  verbatim, a SystemVerilog keyword), `Data` (Chisel's type), `Parity` (Clash's Prelude), and `RX_DATA` vs
  `rx_data` (PipelineC, through case-insensitive VHDL, caught only by GHDL deep in generated code).

## Learning curve

Each HDL's `[learning]` assessment (the report's Learning curve section) estimates the days to become productive in
it, from scratch and from its base language, and counts vocabulary (tokens whose meaning must be learned), grammar
(rules for combining them, counted by rule) and concepts, each as base-language + new (only what idiomatic hardware
design uses). They're judgments, anchored on synthesizable SystemVerilog at 10
days from scratch and grounded in counts from grammars and APIs, with the lists auditable.

- **From scratch, most HDLs take 7-12 days**, like SystemVerilog. The outliers (14-20 days) have one of two causes:
  a demanding host language (Clash's Haskell, Hardcaml's OCaml, DFHDL's Scala 3, SpinalHDL's Scala) or a novel
  execution model (Bluespec's rules, XLS's procs, Kanagawa's threads, Filament's timeline types).
- **Knowing the base language removes most of the learning** for embedded DSLs and language subsets (3-5 days:
  Chisel, SpinalHDL, Amaranth, MyHDL, PyMTL3, ROHD, Clash, Hardcaml, PipelineC) and for TL-Verilog from
  SystemVerilog (3). Veryl from SystemVerilog takes a day: SystemVerilog semantics in new syntax, with 4 new
  concepts. Languages whose model differs from their base's (Bluespec 12, Silice 11, Kanagawa 10, XLS 9) save little.
- **Concepts, not syntax, drive the effort.** New concepts span a narrow range (4-10 per HDL); vocabulary and
  grammar vary widely and track effort weakly. Embedded DSLs and language subsets add almost no grammar (0-5 rules:
  Hardcaml none, Clash and PipelineC 2) but 40-90 library names, and their host's 20-33 grammar rules and 6-11
  concepts are the from-scratch cost. TL-Verilog has the smallest vocabulary (53 tokens, 23 of them new) and, after
  Filament, the least grammar (9 SystemVerilog rules for its module header and expressions, plus 11 of its own: its
  sigils compose into references by one rule), but 9 new concepts (timing abstraction, `$ANY`, when-conditions,
  ...). Silice (25 new rules, some from its Lua preprocessor), Pyrope (25) and Filament (19) have the most new
  grammar; Bluespec the largest new vocabulary of the standalone languages (80, mostly library names).

## Semantics that needed care

- **Sequential per-cycle semantics vs cyclic state.** In PipelineC, Kanagawa and Silice, and for Pyrope's register
  arrays (its memories; scalar and tuple registers read their current value), reading a register (or variable)
  after writing it in the same cycle yields the *new* value. A ring updates every stop's register
  from its neighbor's, so a loop over stops silently chains combinationally (the testbench caught it each time)
  unless the old values are snapshotted first (Pyrope, PipelineC, Kanagawa) or each stop is its own unit (Silice).
  RTL, functional, rule-based and transaction-level languages express "last cycle's value" directly. This was the
  most common semantic pitfall across languages. On the RISC-V core the same semantics turned helpful: writing the
  register file before reading it gives write-through for free (Kanagawa; Pyrope's `ordering="fwd"`), though where
  the read then takes the write mux's output, synthesis infers no enables (PipelineC's first version; see Power).
- **Reset defaults.** SpinalHDL and Clash's `System` domain default to asynchronous reset; Bluespec's `RST_N` is
  active low; Amaranth and MyHDL's `@always_seq` reset everything they drive unless told otherwise; Hardcaml
  distinguishes `clear` (sync) from `reset` (async); DFHDL registers without `init` still hold during reset (an
  enable per flop) unless placed in a no-reset domain; XLS resets all state; Kanagawa runs a multi-cycle reset
  sequence of its own. Matching a spec's reset needed documentation in most languages.
- **Timing abstractions vs a cycle-exact spec.** The HLS-style languages (XLS, Kanagawa) and Filament's timeline
  types are built for computations whose latency the compiler or type system manages. The ring's next state depends
  on its current state (one stage, no pipelining possible), its latency is data-dependent, and its arbitration is
  dynamic, so XLS and Kanagawa were pinned to zero-latency single-stage forms, and Filament's checker had to be
  bypassed with a trusted primitive (its README explains precisely why). These languages would shine on a pipelined
  datapath design; that's a good next design.
- **Combinational input-to-output paths** (a packet for its own stop exits the same cycle) are trivial in RTL-like
  languages; Bluespec routes method arguments to rules through wires the scheduler orders; XLS and Kanagawa had to
  disable I/O flops or use zero-latency methods.
- **Backward signals** (a younger instruction's stall, squash and forwarding from older ones) are where pipeline
  styles differ most on the RISC-V core: references to other stages' values (TL-Verilog's `>>N`, Spade's
  `stage(ex).x`), lazy recursive bindings (Clash), `^=` (Silice), wires declared before use (Hardcaml, Pyrope,
  ROHD), sequential ordering within a per-cycle function (PipelineC, Kanagawa, XLS's state update before reads),
  and in Bluespec, wires between rules that the scheduler must order WB < MEM < EX < ID < IF (forwarding from MEM
  reads a register, from WB needs a wire; the register file needed its conflict-free variant for write-through).
- **Bubbles** were valid bits (most) or option types (`Maybe`/`Option`/`With_valid`: Clash, Bluespec, Spade,
  Hardcaml, Kanagawa). VHDL and XLS first inserted constant NOPs with no valid bits at all, a designer choice that
  cost 8% in tool-gated power (now valid bits). Several implementations set `rd` to 0 for instructions that write
  no register, so hazard checks need no separate write flag.
- **Closing the loop.** The ring register vector is defined in terms of itself: imperative/RTL styles assign
  elements in a loop; Clash uses a lazy recursive binding; Spade needs `decl`; Hardcaml and ROHD create wires or
  signals before driving them.

## The generated Verilog

Every HDL compiles via Verilog, and its output's character varies more than the hardware does:

- **Size** (on the ring, counting modules in use and excluding location metadata; see METRICS.md): from about the
  source's own size (SystemVerilog 34 lines, Veryl 63, TL-Verilog 92, of which 68 are SandPiper 1.15's configuration
  header) to over a thousand (Spade 1,987 lines in 64 modules, including the standard-library helpers it instantiates;
  Filament 1,727 in 58, as each primitive is a module; PipelineC 1,700 via VHDL and GHDL; Kanagawa 1,069 with its
  runtime).
- **Names** (ring / RISC-V): SystemVerilog and TL-Verilog keep all of the core's signal names in both; Veryl (86% /
  95%), PyMTL3 (89 / 86) and Silice (76 / 86) most; Clash (27 / 38), Hardcaml (21 / 25), Filament (37 / 24) and,
  on the RISC-V core, Bluespec (50 / 31) few, so their waveforms are hard to relate to source. Most generators keep
  fewer names on the larger design (Chisel 100 / 54, VHDL via GHDL 87 / 19).
- **Source mapping** (in the source's own terms): `` `line `` directives (TL-Verilog, XLS), source maps (Veryl),
  `src` attributes (Amaranth, Spade, VHDL via GHDL), file:line comments (Chisel, SpinalHDL, Kanagawa, PyMTL3); the
  rest map by name only (PipelineC's `src` attributes locate its intermediate VHDL).
- **Cleanup reliance**: Clash (89 → 42 Yosys cells), XLS (122 → 73) and Filament (80 → 44) emit much more structure
  than survives generic optimization; SystemVerilog, Chisel, SpinalHDL, Hardcaml, Veryl and DFHDL emit nearly
  minimal structure.
- **Lint**: most outputs are Verilator `-Wall`-clean; Spade (69), Filament (34), Amaranth (33), Kanagawa (28) and
  PipelineC (24) aren't, mostly widths and unused signals in generated helpers.
- Verilator build times are uniform (~11 s, dominated by compiling the testbench), so output style didn't affect
  simulation turnaround at the ring's scale. On the RISC-V core (ring figures above), output size ranges from 155
  lines (SystemVerilog) and ~200-280 (DFHDL, Veryl, Chisel, TL-Verilog with its header) to 6,000-9,500 (Kanagawa with
  its runtime, Filament, PipelineC's 73 per-operator modules), and PipelineC's output took Verilator 52-82 s.

## Toolchains

| | Fast, small | Heavier |
|---|---|---|
| Install | Binaries: Veryl, Bluespec, XLS, Kanagawa; pip: Amaranth, MyHDL, PyMTL3, TL-Verilog; Silice/Filament (quick source builds) | Pyrope (LiveHD Bazel build, ~1 h), Clash (~12 min, 4.6 GB), Spade (Rust build, ~3 GB), Hardcaml (opam, 5 min, 1.7 GB), JVM DSLs (~1 GB on first use), ROHD (Dart, 0.8 GB) |
| Build | <0.3 s: SystemVerilog, Pyrope, Silice, VHDL, MyHDL, Filament, PyMTL3, Veryl; ~0.5-2 s: Amaranth, Bluespec, XLS, Spade, Hardcaml, Kanagawa, TL-Verilog (cloud round trip) | 2.7-12 s: PipelineC, ROHD, SpinalHDL, Chisel, Clash, DFHDL (JVM/GHC/Dart startup and generator compile) |

On the RISC-V core, builds stayed under ~5 s except Clash (~11 s, GHC type checking), DFHDL (~18 s) and PipelineC
(~24 s: it elaborates each distinct operator from its C model). The larger design also found compiler bugs:
miscompiles in Kanagawa 1.4.0 (a templated `cast` to a wider return type zero-extends instead of sign-extending)
and DFHDL 0.23.3 (a function value called in two `match` branches assigns from an undeclared name), and crashes or
panics in DFHDL, Spade, PipelineC and Pyrope's simulator, each with a workaround recorded in the toolchain's README.

Error-message quality stood out for Spade (Rust-style, with suggested fixes), PyMTL3, Bluespec (scheduling
explanations) and the typed host languages. Elaboration errors in embedded DSLs arrive as host exceptions (Scala
and Dart stack traces, OCaml S-expressions).

## Tools and ecosystem

The report's Tools and ecosystem section rates each toolchain on source mapping, debugging in source terms,
verification, editors, error messages, libraries, documentation and maintenance (definitions in
[features.toml](features.toml) `[[ecosystem]]`, evidence per HDL), next to measurements from the designs.

- **Debugging the output is the weak spot of most new HDLs.** Only TL-Verilog (`` `line ``) and XLS (`` `line ``, an
  option this flow now uses) emit locations that simulators and linters cite directly, and Veryl source maps that its
  `sourcemap-resolver` applies to their logs; seven can't emit any (Bluespec, Clash, Hardcaml, DFHDL, MyHDL, Silice,
  Filament), and their output keeps a quarter to a third of the source's names (Bluespec, Clash, Hardcaml, Filament).
  Source-level debug (waveforms in source terms) exists for TL-Verilog (Makerchip), Bluespec (BDW), Spade (Surfer
  plugins), Amaranth (typed VCDs) and ROHD (new DevTools), besides the established RTL tools.
- **Generated-code options change measurements**: SpinalHDL's simulation-only enum-name registers were 18% of its
  RISC-V output; Amaranth's per-signal `src` attributes more than doubled its characters; Kanagawa's `-O2` output is 2.6x its
  `-O1`'s; Chisel's randomization blocks are ~27% unless disabled. The flow now excludes location metadata and
  unreachable modules from size, uses free source-location options, and drops simulation-only output.
- **Maintenance varies most among the research languages**: MyHDL, PyMTL3 and Filament had a handful of commits in the
  past year; Spade moved to Codeberg; Hardcaml's public repository receives bulk syncs. `sandpiper-saas`, the TL-Verilog
  compiler service used here, runs an October 2026 SandPiper build whose version string still reads 1.14-2022/10/10, so
  fixes reach it late.

- **Generated code quality** (the matrix's Generated code column, one rater across all 21): only Veryl's output
  reads as hand-written SystemVerilog; DFHDL, Chisel, TL-Verilog, PyMTL3 and MyHDL are readable with the source
  alongside; seven are netlist-like (XLS, Pyrope, Hardcaml, Filament, Kanagawa, PipelineC, and VHDL through GHDL's
  synthesis). Quality tracks size, but not exactly: Hardcaml's output is compact but every internal net is `_N`;
  Spade's is large mostly from standard-library helpers, around a level-1 core; names-preserved overstates VHDL's
  (a netlist that keeps port and signal names) and understates MyHDL's.
- **The same six bugs** (`diagnostics/`; the report's error-message table): a misspelled name and an unbalanced
  parenthesis are pinpointed by most toolchains (19 and 12 of 21 at level 3). The others separate the languages'
  semantics as much as their tools: a width mismatch, conflicting assignments and a combinational loop are errors
  by design in some languages (strict types; single-driver signals in SpinalHDL, Veryl, Filament, ROHD, Clash and
  TL-Verilog; the loop checks of Veryl, Silice, SpinalHDL, Amaranth and Chisel's firtool) and legal in others (truncation;
  last-assignment-wins; sequential semantics, where reading the current value instead of last cycle's makes a
  chain, not a loop, and a silently wrong design). Where the compiler accepts a bug, Verilator or Yosys usually
  catches it in the generated code, citing the source only through `` `line `` directives (TL-Verilog). SpinalHDL
  (17/18), Bluespec and VHDL (15) reported best; Kanagawa (5) and PipelineC (6) worst. TL-Verilog (11; SandPiper
  1.14 as `sandpiper-saas` serves it) catches conflicting assignments at the line, but passes expression syntax
  through to Verilator, names a misspelled signal without a line (and blames the `$ANY` that might have supplied
  it), folds an over-indented statement into the previous one silently, and doesn't detect combinational loops.

## Real bugs

Every confirmed RTL bug in the trackers of two open-source SystemVerilog RISC-V cores (85 from OpenHW CV32E40P,
76 from lowRISC Ibex), classified by root cause from its fix and judged for each HDL through 13 language
properties ([bugs/SPEC.md](bugs/SPEC.md); results, including rater agreement, in
[bugs/RESULTS.md](bugs/RESULTS.md)). This stands apart from the designs: most of these bugs are in features the
repo's RISC-V core doesn't have (30 of 161 could occur in it).

- **Two-thirds of real bugs (107 of 161) have no language property that would prevent or reduce them**: spec gaps
  (13), most missing cases (34, mostly decode, illegal-instruction and CSR coverage), datapath algorithms (5),
  reset/clock/power (4) and most configuration, condition, mix-up and interrupt/debug bugs. This matches the
  literature (bugs/LITERATURE.md): bugs are mostly in what the designer meant, not in how the language let them say
  it. A first pass found 72%; a closer look at bugs with no property found mechanisms the first property set
  missed, now added: tagged unions (an illegal instruction decoded as its own variant has no jump target to
  redirect to), effects gated as a whole transaction (atomic rules, or validity that governs a stage's logic, so a
  killed instruction can't take one effect, as in several "illegal instruction still incremented minstret /
  redirected the PC" bugs), registers that hold by default (two bugs where a next-state default cleared a flag
  every cycle), and replication written once (port checks and configuration branches copied by hand that drifted).
  Some suspected mechanisms didn't survive: unused-signal checks wouldn't have caught the copied port check (the
  other port's signal was still used), and no property helps legality that depends on configuration.
- **Only SystemVerilog's own pitfalls are prevented outright**: 6 bugs (an inferred latch, a blocking assignment in
  `always_latch`, a combinational loop introduced by a fix, an `x` in a `case` item, an unchecked `unique case`, a
  register written by two processes, which the LRM forbids but the developers' tools accepted), each by a property many
  other HDLs have, plus one bug tagged unions would prevent (an instruction flagged both breakpoint and illegal). Two
  more SystemVerilog pitfalls come from its textual preprocessor (a missing `` `include ``, a stray `;` after a macro);
  they aren't credited, since every language has pitfalls of its own kind and these bugs only sample SystemVerilog's.
- **Pipeline hazards are where languages help most**: 17 of 24 (stale operands behind multicycle units, write-port
  conflicts, incomplete squashes) would be less likely with derived pipeline control (SpinalHDL), validity tied to
  data (option types, when-conditions, streams) or atomic rules (Bluespec), but none would be impossible: the
  faulty code is usually a hand-written list of which registers an instruction reads.
- **Per HDL**, relative to SystemVerilog and crediting only properties an HDL has more fully than SystemVerilog:
  Bluespec (4 unlikely, 49 less likely) and Kanagawa (3, 47) address the most, then SpinalHDL and XLS (4, 39), Spade
  (4, 36), TL-Verilog (2, 38), Silice and ROHD (1, 34-35); VHDL (0, 8), Veryl (2, 6) and Filament (4, 6) the
  fewest. The spread is in the "less likely" column, which rests on partial properties; no HDL makes more than 5
  bugs unlikely. Treat the ranking as soft: it depends on property ratings, and both cores were written in
  SystemVerilog, so the bugs sample its weaknesses, not other languages' (each has its own, unmeasured here).

## Verilog integration: drop-in modules

The JPEG input design asks each language to replace `jpeg_input` in an unmodified Verilog JPEG decoder: same module
name, same ports (checked), same clock, reset and cycle behavior where the decoder reads it. As in every design, the
module tier measures the glue ("Code tiers", above); the agents first wrote a logic-free shell of the module, which
measured the glue on its own (316 tokens in SystemVerilog to 865 in Filament) until the code tiers made it
redundant. The agents' reports: [designs/jpeg-input/ai-reports/](designs/jpeg-input/ai-reports/).

| HDLs (module total, LLM tokens) | How the exact interface was produced |
|---|---|
| SystemVerilog 1,606, Chisel 1,689, SpinalHDL 1,693, Pyrope 1,702, DFHDL 1,735 | Ports declared under their Verilog names; the module, clock and reset named by the language: SpinalHDL `setDefinitionName` and `renamePulledWires`, Chisel `RawModule` with `ImplicitClock`/`ImplicitReset`, DFHDL class annotations, Pyrope `Clock`/`Reset` port types |
| Veryl 1,821, Clash 1,853, Amaranth 1,870, TL-Verilog 1,882, MyHDL 1,922, PipelineC 1,987, Hardcaml 2,062, Spade 2,069, VHDL 2,097 | Likewise: `Veryl.toml` (`omit_project_prefix`, `reset_type`), an Amaranth clock domain driven from ports, Hardcaml deriver suffixes (`~rtlsuffix:"_o"`), VHDL's entity; or with more ceremony: Spade `#[no_mangle(all)]` with outputs as `inv` ports; Clash names in the types (`"clk_i" ::: Clock Dom`) and `makeTopEntityWithName`; MyHDL widths given at the conversion call; TL-Verilog an `\SV` module wiring each port to its macro, plus `wire clk = clk_i` (SandPiper's flip-flops use `clk`); PipelineC ports as `DECL_INPUT`/`DECL_OUTPUT` globals and `--top` |
| Bluespec 1,899, Silice 1,937, ROHD 2,294, PyMTL3 2,316, Kanagawa 2,352, XLS 2,707, Filament 4,430 | A wrapper or extra structure. SV adapters for fixed names or port schemes: Filament and PyMTL3 (`clk`, `reset`), XLS (channel ports with `_vld`/`_rdy`, `clk`), Kanagawa (method ports, its own reset). Silice: a host framework file restating the pins. Bluespec: interfaces of methods, bypass wires, and a reset inverter (polarity is a Verilog macro). ROHD: inputs are constructor arguments, so its `main` builds one per port, restating widths |

- **The glue is small next to the logic, except where a wrapper is needed.** Languages that name ports, clocks and
  resets themselves are within about 1.3x SystemVerilog's total; Silice's framework file, Bluespec's methods and reset
  inverter, ROHD's restated port widths, and the adapters of PyMTL3, Kanagawa, XLS and Filament take the rest.
- **The logic barely separates languages, and the rewrite mattered more than the language.** Cores are 0.92-1.27x
  SystemVerilog's (Bluespec 0.92, Chisel 0.94, SpinalHDL 0.97 at the small end; VHDL 1.27, XLS 1.41, Filament
  2.68). Every agent restructured the original's 18 named states into a phase and a segment kind, and every
  module (SystemVerilog included) is 39-67% of the original Verilog-2001's 4,070 tokens (Filament 109%). Hardware
  is within -1% to +7% of SystemVerilog's 5,356 µm² (the original: 6,424, with dead registers), except Kanagawa
  (+32%).
- **Same-cycle paths through the module are where transaction abstractions stop.** The upstream accept depends on
  the downstream accepts and on the offered byte in the same cycle. RTL-style languages wrote it as an expression.
  XLS's channels can't make a receive depend on its own data, so its module is one always-valid struct channel
  each way around RTL in a proc; Kanagawa's is a `[[latency(0)]]` method the adapter calls every cycle (and its
  reset, followed by a ~20-cycle startup sequence, can't serve a module that must respond right after reset);
  Bluespec's EN/RDY handshake (enable implies ready) can't express AXI-Stream's, so its streams are plain `Bool`
  methods. At a Verilog boundary with this protocol, those abstractions are bypassed.
- **What the host must also compile differs more than the glue.** Most languages emit one module (TL-Verilog and
  DFHDL add an include file). Others add global modules a second drop-in could collide with: Bluespec a library
  primitive (`ResetInverter`), Silice `M_main`, Spade escaped helper and standard-library modules, Kanagawa a
  runtime and per-register modules, PipelineC 47 helper modules with generic operator names (its
  `--module_prefix` avoids clashes), Filament 50 modules and its whole primitive library. The logic-free shell
  alone generated 17-51 lines in ten languages and 205-634 in Silice, PipelineC and Kanagawa.
- **Generated code broke the host build in ways no single-language test shows.** Source names that are
  SystemVerilog keywords came out verbatim (`byte` in Clash, MyHDL and DFHDL), caught only when the flow read the
  ports; DFHDL leaves `` `default_nettype none `` set after its file, which would break host files relying on
  implicit nets; Amaranth's anonymous nets crashed yosys-slang once its module was the top (its build now
  renames them).
- **The logic-free shell exposed how ports come to exist.** SpinalHDL and DFHDL create clock and reset ports only
  when something uses them (a rename call or `alwaysattop` forces them); MyHDL infers directions from use (an
  undriven output converts as an input) and can't convert a block of constants; PipelineC requires every output
  written; Amaranth ties undriven outputs to their reset values by itself.
- Five toolchains' build scripts needed generic changes to build a drop-in (XLS, PipelineC and Silice to name the
  top module; TL-Verilog to accept SandPiper's exit status for warnings; Amaranth, above).

## Reuse and parameterization: one IDCT, two modules

The JPEG IDCT design replaces the decoder's `jpeg_idct_x` and `jpeg_idct_y`, 400-line copies of one 1-D IDCT
differing in input width, output shift and output index order, with one definition per language specialized into
both, under their names and ports ([designs/jpeg-idct/SPEC.md](designs/jpeg-idct/SPEC.md)). Every language passes
(PyMTL3's synthesis excepted, below). The mechanisms:

| Mechanism | HDLs |
|---|---|
| Value parameters of a module (emitted as Verilog parameters, or elaborated per value) | SystemVerilog, Veryl (`param`), VHDL (generics), DFHDL (design parameters) |
| Arguments to a host-language generator (a class or function evaluated at elaboration) | Chisel, SpinalHDL, Amaranth, MyHDL, PyMTL3, ROHD, Hardcaml (a functor) |
| Generic or type parameters, monomorphized by the compiler | Clash (a type-level width, plus function arguments), Spade (a type parameter inferred from the ports, const generics), Pyrope (generics), XLS (parametric procs), Kanagawa (a template, with a function parameter for the index order), Filament (component parameters bound by a file per specialization), Bluespec (a numeric type, an `Integer` and a function module parameter) |
| Text substitution | TL-Verilog (macro arguments), PipelineC (C macros declaring a function per specialization), Silice (its Lua preprocessor, rerun per instantiation) |

- **Writing it once took a quarter of the original's code**: totals of 1,311 (SpinalHDL) to 2,354 tokens (XLS,
  PyMTL3) against the two copies' 6,584; Filament 4,286. Cores are 0.98-1.46x SystemVerilog's (PyMTL3 1.62,
  Filament 3.5), a spread like the other designs': reuse didn't separate languages much.
- **Specializing into the host's modules separated them more.** Where a module's interface is a written port list,
  each specialization restates it: thin wrapper modules (SystemVerilog, Veryl, VHDL), `#[no_mangle]` entities
  (Spade), `pub mod`s (Pyrope), `\SV` modules around the macro (TL-Verilog), 330-560 tokens of module tier. Where a
  module is an object, a specialization is a constructor call whose interface follows from its arguments
  (SpinalHDL, DFHDL, Chisel, Amaranth, Bluespec, MyHDL, Clash, Hardcaml, ROHD): 100-220 tokens. XLS and Kanagawa,
  which can't name ports, add adapters (625-660).
- **Only SystemVerilog and Veryl emit the shared logic once**, as a parameterized module under two thin wrappers.
  DFHDL keeps the parameters as SystemVerilog parameters but in two full modules; VHDL (through GHDL), and every
  generator, compiler and macro language, emit a specialized copy per module, so the reuse exists only in the
  source. Spade (42 modules), Kanagawa (29), PipelineC (68) and Filament (114) add helper modules as for the JPEG
  input module.
- **Specializing parameters costs nothing in hardware**: within -5% to +3% of SystemVerilog's 179,755 µm² except
  Kanagawa (+14%, and a 34 ns critical path against ~13) and XLS (+12%), as in the other designs, from their
  execution models, and Clash (+10%, with 9% more flops). In tool-gated power, six implementations first loaded
  every multiplier operand register every cycle, a designer choice that cost 33-45% ("Aligning designer
  choices"); what remains is Kanagawa's (+55%: a latency-0 method can't register the operands) and Chisel's (+8%:
  a lowering that loses an enable).
- **Where a language tracks validity, the schedule's unused values can be gated too.** The `tl-verilog@author` variant
  (by TL-Verilog's author, outside the AI rounds; `METRICS.md`) computes each multiplier's operands and products under
  when-conditions naming the indexes whose products the butterflies use. Compiled with `--clkEnable`, SandPiper stages
  each condition with its values and makes it the enable of every flop downstream, so the product registers, which
  SystemVerilog (like the original) loads every cycle, also hold on unused cycles and are clock-gated: 9.78 mW
  tool-gated against SystemVerilog's 11.26 (-13%; the base TL-Verilog 10.74), for +0.7% area. SystemVerilog could match
  it only by staging each condition beside its data and writing an enable on every stage's registers, which designs
  rarely do, so this is a language difference rather than a designer's choice; and it's checkable: SandPiper's
  X-injection (`--xinj`, not used here) makes invalid values X, so in a four-state simulator a consumed one propagates X
  toward the checked outputs. Elsewhere, Chisel's `Valid` with `Pipe` (data in a `RegEnable` per stage) and option types
  in Clash (`Maybe`, with `regMaybe` or `autoReg`) and Spade (`Option`, with its `enum_clock_gating` pass) can express
  the same per value, the option types with a type check that an absent value isn't read (and the payload overhead seen
  on the ring); Bluespec writes registers only from rules that fire; XLS, Silice and Kanagawa derive enables from a
  whole transaction's validity, not a per-value schedule; in the rest, enables are written by hand per stage. No
  AI-written implementation gated its products (all are 10% or more above the variant).
- **Integer semantics mattered more than reuse.** The original's datapath is 32-bit and wraps on the testbench's
  full-range coefficients (though not on real images): languages whose arithmetic widens (Amaranth, Chisel,
  SpinalHDL, Pyrope, Python integers in MyHDL) need explicit truncation to match, while fixed-width arithmetic (as in
  ROHD, PyMTL3, Clash's `Signed n`) wraps as Verilog does; `x * 181 / 256`, a division rounding toward zero, needs
  care in languages whose shift or `//` rounds down. The spec first said the arithmetic never overflows, which the
  Amaranth agent disproved.
- **PyMTL3's generated arrays stall open-source synthesis**: an `always_ff` loop over unpacked arrays, read with
  yosys-slang's `--no-implicit-memories` (as every design is), keeps ABC busy past the flow's 30-minute limit, where the
  same module synthesizes in seconds without that option, so PyMTL3 has no hardware results here (the same IDCT inside
  its 2-D IDCT and decoder synthesizes at SystemVerilog's area).

The agents were cut off by usage limits three times in this round and resumed from their predecessors' work, so
there's no effort data or agents' reports for it.

## Modularity and stitching: the 2-D IDCT and output stages

These two designs replace a module of the decoder and its subtree (block buffers, RAMs, FIFOs, the 1-D IDCTs reused
from jpeg-idct) as one synthesis unit, so each language composes the parts as it naturally would, and marks the code
that only composes them (sub-block interfaces, connecting signals, instantiations) as stitching (`METRICS.md`). All
21 languages pass both, most written in 8-25 minutes of agent time each (PipelineC 80, its builds slow).

- **Stitching is a quarter of the core where interfaces are port lists, less where sub-blocks are values.**
  SystemVerilog spends 26% of its core on it on the 2-D IDCT and 22% on the output stage; VHDL, Veryl, Bluespec, ROHD
  and Silice 19-31% (ROHD states each port three times: constructor parameter, `addInput`/`addOutput`, getter; Silice
  needs a named variable per connection and can't pass arrays to units). Where a sub-block is a function or object whose
  outputs are a value the caller reads (Kanagawa, Spade, PipelineC, Pyrope; Clash and Hardcaml on the output stage),
  it's 10-17%: no connecting signals are declared, and one loop or closure connects all three output buffers (Amaranth,
  Hardcaml, PyMTL3). Kanagawa's is the fewest tokens on the 2-D IDCT (336 to SystemVerilog's 691), at a cost the
  language doesn't check: sub-blocks must be called in dataflow order. On the 2-D IDCT, Chisel, SpinalHDL and Amaranth
  are high (26-30%) because the reused 1-D IDCT keeps the host's flat scalar ports, so bundles can't be connected whole:
  reuse inherits a component's interface style.
- **One parameterized buffer served every buffer** in every language: both buffers of the 2-D IDCT (width, blocks,
  read order, sparseness) and all three of the output stage, through parameters, generics, constructor arguments,
  Lua (Silice) or macros, so composition, not reuse, is where languages differed.
- **Memories separated the languages more than stitching** (next section).

## Memories and library code

The two designs' RAMs and FIFOs are where the languages' building blocks differed most. Code that a standard library
could provide (a RAM built from registers, a FIFO) is marked as library code, the code-size chart's Library segment
(`METRICS.md`); a language primitive or standard-library component contributes none, its use being logic or
stitching. Each implementation aligned its memories with SystemVerilog's (arrays read a cycle ahead, contents never
reset; hand-written FIFOs) except where its language or library forced a difference, recorded in its reports'
"Memories and library code" sections ([designs/jpeg-idct2d/ai-reports/](designs/jpeg-idct2d/ai-reports/),
[designs/jpeg-output/ai-reports/](designs/jpeg-output/ai-reports/)).

- **RAMs: three languages have no usable memory.** Thirteen write RAMs as arrays or a memory construct, and five
  with a standard-library memory (Amaranth `Memory`, Bluespec `BRAMCore`, Hardcaml `ram_rbw`, Spade
  `clocked_memory`, PyMTL3 `RegisterFile`). ROHD, Filament and TL-Verilog build them from registers, a write decode
  and a read multiplexer: Filament has no memory construct, ROHD-HCL's register file resets its entries and its SRAM
  allows one access a cycle, and TL-Verilog's flow-library `array1r1w` dictates the pipeline around it. Their
  library code is up to twice SystemVerilog's FIFO-only library code (ROHD 350 and 496 tokens, Filament 512 on the
  2-D IDCT, TL-Verilog 290 and 274; SystemVerilog 166 and 232).
- **Primitives often missed one property.** Kanagawa's `memory<T,N>` can't be accessed from the `[[latency(0)]]` methods
  a cycle-exact design uses, so its RAMs are register arrays. XLS's arrays are proc state, which always resets: its
  output stage shows zeros after a reset where the original shows stale RAM contents (it fails 12 of 40 random seeds,
  though not the default one), and its 2-D IDCT resets 11,746 flop bits to SystemVerilog's 326 (+5% area, +19%
  tool-gated; on the output stage +7% and +25%, with 81 mW of tool-gated power to SystemVerilog's 42). Its optimizer
  also hid the RAMs' write enables until the writes were rephrased ("The whole decoder"). Synchronous-read primitives
  often can't hold a read: Chisel's `SyncReadMem` registers the address (and reads new data on a collision even as
  `ReadFirst`), Clash's `blockRam` enable gates its writes too, and PipelineC's built-in RAMs have no read enable, so
  these read asynchronously into an enabled register; Silice's BRAM has no read enable either, so its 2-D IDCT reloads
  the read register while idle. PipelineC's built-in dual-port RAM is written and read in different processes, which
  Verilator simulates as write-first. Amaranth's memories can't be left uninitialized, MyHDL converts only 1-D lists
  (four banks rather than a 2-D array), and GHDL infers no RAM from VHDL's array of arrays at a run-time index (a
  `generate` per bank).
- **FIFOs: four standard libraries fit.** Amaranth `SyncFIFO`, Chisel `Queue`, SpinalHDL `StreamFifo` and Veryl
  `$std::fifo` replace SystemVerilog's hand-written FIFO (no library code), each with at most a gate (a push during
  a flush) and a flop or two of different level counting. The others hand-write it because their libraries' FIFOs
  differ: a head that shows the last entry popped when empty, where the design shows the slot at the read pointer
  (Bluespec; Hardcaml's failed the testbench; Kanagawa's `data.vector`); no flush (PyMTL3 `NormalQueueRTL`,
  PipelineC `FIFO_FWFT`, Kanagawa `data.fifo`, XLS channels); a different latency or clocking (PipelineC's adds a
  cycle and an entry, Spade's and Clash's are dual-clock); or storage in a memory per-cycle code can't reach
  (Kanagawa). DFHDL, Filament, MyHDL, Pyrope, Silice and VHDL have no library FIFO. As with the UART ("State
  machines, sequential styles and library FIFOs"), a library FIFO's timing contract decides, here including what
  its head shows when empty.
- **Parameterization decides how feasible a library is.** A FIFO generic in element type and depth, like
  SystemVerilog's `jpeg_output_fifo #(type T, DEPTH)`, can be written once in Bluespec, Chisel, SpinalHDL, Veryl,
  VHDL-2008, Kanagawa, Spade, DFHDL, Clash (power-of-two depths) and Pyrope (not for tuple elements). Amaranth's
  `SyncFIFO`, Filament, Silice, MyHDL, Hardcaml and ROHD parameterize the width, not the type (a layout cast, or a
  width taken from a signal). PipelineC, being C, has no generics (a library would need `DECL_` macros), TL-Verilog's
  macro takes a textual width at a fixed depth, and XLS's FIFO is type-generic at a fixed depth.
- **Aligned, the hardware converged.** Area is within about 3% of SystemVerilog's except Kanagawa's 2-D IDCT (+6%)
  and XLS's two (+5% and +7%, from its resets). Power
  mostly measures how the RAM read is lowered: the flow has no SRAM macros, so the RAMs are flip-flops (33,000 in the
  output stage), and their read multiplexers are most of the power (31 of SystemVerilog's 42 mW tool-gated in the
  output stage is combinational). Before alignment, ROHD's `selectIndex` lowered to a one-hot AND-OR that toggled
  far less than a mux tree, the riscv register file's lowering accident ("Aligning designer choices") at RAM scale:
  -81% tool-gated power on the output stage, -44% on the 2-D IDCT. With an explicit mux tree it's within 3% of
  SystemVerilog's on both. PipelineC and Kanagawa spend 52% and 84% more on the output stage, where a raw flop bit
  of the read address drives the read tree's leaves directly (about 4,000 pins, at slews near 200 ns), likely the
  flow artifact the whole decoder confirms ("The whole decoder"): unbuffered select nets, wired as ABC happens to map
  them. A real implementation would use SRAM macros, so these designs' power isn't a language comparison.

## The whole decoder

The decoder design replaces core_jpeg's top, `jpeg_core`, and with it the whole decoder
([spec](designs/jpeg-decoder/SPEC.md)): each language reuses its own jpeg-input, jpeg-idct2d and jpeg-output and adds
the entropy decoding (a bit buffer, the Huffman tables and decoding, block ids, dequantization), cycle-exact with
the original over the same 143,877-cycle test. All 21 pass RTL and gate-level simulation. From the agents' reports
([designs/jpeg-decoder/ai-reports/](designs/jpeg-decoder/ai-reports/)):

- **Reuse held: the three stages composed with their logic unchanged in 18 of 21.** What composing them needed was
  naming: their same-named types (each stage's `Kind` and `Mode`) clashed in Chisel, DFHDL and Clash (renamed,
  qualified), SpinalHDL (a package per stage), Bluespec (an export list: no selective import), ROHD (`show`),
  Pyrope (enums are file-wide) and TL-Verilog (macros share one namespace: two FIFOs named `fifo`), and Filament's
  global component names forced the stages' identical helpers into one shared file. SystemVerilog's, VHDL's and
  Veryl's copies needed only their markers. Three changed logic: XLS rewrote every reused proc as a step function
  (below); Kanagawa added accessor methods for the backward signals; PipelineC flattened a RAM to dodge a
  Verilator miscompile. Filament also needed a trusted one-line Verilog primitive to connect the reused 2-D IDCT,
  whose ports are typed at different times of one invocation, with no cast in the language.
- **Same-cycle backward signals separated the composition styles.** The stages are coupled both ways within a
  cycle (accepts, bits consumed, a lookup's request and result, buffer space). Port lists just wire them. Where
  sub-blocks are calls or values, each backward signal needs a forward declaration (Hardcaml and Pyrope `wire`,
  Spade `decl`, PipelineC `#pragma FEEDBACK`), or an order the language doesn't check: Kanagawa's accessors must be
  called before the stage's `cycle`, or they silently read next-cycle values. XLS couldn't compose these procs (a proc's
  input readiness is its outputs' readiness, so procs coupled both ways form a combinational loop), so its decoder
  is one proc. Silice's cycle check assumes every output of a unit depends on all its inputs, so every two-way
  handshake was rejected until the outputs were declared `output(!)`. Bluespec's stages took the interfaces they
  use as module arguments and wired themselves.
- **Stitching ranked as in the two stages.** It's 32% of SystemVerilog's core (the reused stages' interfaces are
  now internal), 30-35% for VHDL, Veryl, ROHD, Chisel and Silice, and 17-24% where sub-blocks are calls or values
  (Kanagawa, Filament, TL-Verilog, Spade, XLS, Clash, Hardcaml, SpinalHDL's areas). The top alone is 1,216 tokens
  in SystemVerilog, 305-880 where connections are arguments or values (Clash 305, Kanagawa 315, Bluespec 364).
- **Every language generated the Huffman tables**, from about 170 numbers (T.81's BITS and HUFFVAL) in place of
  1,800 lines of generated `case` statements, and every agent checked its lookups on all 4 x 65,536 inputs.
  Embedded languages compute them in their host language at elaboration (Clash with Template Haskell, in a
  module of its own: a splice can't call its own module's functions); SystemVerilog, VHDL and Veryl with constant
  functions (TL-Verilog only at module level: yosys-slang won't call one declared in a generate scope); Silice in
  Lua; XLS during type checking; PipelineC by constant folding, which ignores C's type widths (masks needed). Three
  languages strained: Spade evaluates only literal expressions, so its tables are logic for synthesis to fold (its
  first version made 22.5 million wire bits and 13 minutes of Yosys); Kanagawa treats only expressions of constants
  as compile-time (an array version took 85 s and 3.8 GB to build); and Filament computes only with integer
  parameters, so the lists are decimal-encoded and the algorithm is recursion through port-less components (125
  lines to SystemVerilog's 55, and 1,677 empty modules in its Verilog).
- **Code**: cores of 9,110 (SpinalHDL) to 14,996 tokens (VHDL), SystemVerilog 11,975, Filament 24,527. Beyond the
  three reused stages' cores, the decoder took 3,900-7,100 tokens (SystemVerilog 5,949, Filament 9,328),
  including the reused stages' interfaces, now internal stitching.
- **Read-after-update semantics caused the only design bugs that reached a full simulation.** Silice and
  PipelineC both read a register after updating it in the same block, getting its new value, as their sequential
  semantics define: Silice's last 4:2:0 block of each image was corrupted, and PipelineC's blocks ended a code
  early. Toolchain bugs: an XLS optimizer pass miscompiled an array-indexed write enable (worked around), a
  Verilator miscompile hid behind PipelineC's 2-D RAM, a Kanagawa frontend bug with enum comparisons in call
  arguments, and the flow's own: Yosys wrote a netlist line longer than Verilator accepts (now split).
- **XLS's natural conditional write hid its write enables.** Its optimizer turns `if we { update(a, i, v) } else
  { a }` into a write every cycle of `if we { v } else { a[i] }`, a second read of the array at the write address,
  so synthesis finds no write enable, adds a read multiplexer per RAM, and can't merge the RAM bits that
  SystemVerilog's synthesis merges (the IDCT results' sign extension, about 17,000 flops): +77% area. Writing
  `update(a, !we ++ i, v)` instead (an out-of-range index, a no-op, when not writing) recovers the enables: +3.5%.
  A `match` of updates hid hold paths the same way (an AND-OR select). XLS's other JPEG stages got the same fix.
- **Hardware: -1.5% to +3.5% of SystemVerilog's area, with the same ~30,100 flops,** as the aligned stages predicted.
  With the flow's fanout buffering (METRICS.md "Timing and power"), tool-gated power is 23-28 mW in every language but
  XLS (SystemVerilog 24.7) and critical paths 12.5-14 ns. Unbuffered, the Y buffer's read select nets (about 2,000 pins
  each) split power into two clusters that didn't follow language, as ABC drove them from a flop directly in some
  netlists and through decode gates in others. XLS is apart (38.6 mW, +57%, and +22% tool-gated area): every one of its
  RAM bits resets (47,807 reset bits to SystemVerilog's 809), not yet analyzed further. Generated Verilog ranges from
  SystemVerilog's 940 lines to 90,000-108,000 (Kanagawa, Filament, PipelineC).

## Changing a design: the RISC-V change study

The change study ([spec](designs/riscv-change/SPEC.md)) had each language's agent change its own RISC-V core in
five cumulative steps, as a maintainer would: the register count as a parameter (RV32E), Zba and Zbb (21 added
instructions), no forwarding from MEM (removed logic, for timing), branches resolved in MEM (a deeper pipeline) and
data-memory wait states (a new input that must hold the whole pipeline). Each step was recorded once its own
testbench passed, cycle-exact; the measures are the core code each step changed and how scattered the edits were,
comments and formatting excluded ([METRICS.md](METRICS.md) "Change studies"; per-step patches in
`designs/riscv-change/changes/`, the agents' accounts in
[designs/riscv-change/ai-reports/](designs/riscv-change/ai-reports/)). All 21 finished every step, matching the
reference's cycle counts.

| Core LLM tokens changed (added + removed) | 1. RV32E | 2. Zba/Zbb | 3. No MEM fwd | 4. Branch in MEM | 5. Wait states | Total (churn) | Review (min) |
|---|---|---|---|---|---|---|---|
| SpinalHDL | 223 | 761 | 192 | 152 | 92 | 1,420 (0.91) | 77 |
| Chisel | 355 | 899 | 107 | 126 | 26 | 1,513 (0.89) | 59 |
| PipelineC | 168 | 908 | 188 | 230 | 33 | 1,527 (0.68) | 73 |
| VHDL | 214 | 914 | 100 | 278 | 35 | 1,541 (0.68) | 61 |
| Veryl | 238 | 931 | 138 | 229 | 40 | 1,576 (0.91) | 76 |
| SystemVerilog | 248 | 1,041 | 58 | 199 | 34 | 1,580 (0.87) | 66 |
| Bluespec | 713 | 551 | 177 | 236 | 83 | 1,760 (0.94) | 89 |
| PyMTL3 | 210 | 1,051 | 229 | 235 | 69 | 1,794 (0.69) | 70 |
| Amaranth | 232 | 1,179 | 119 | 264 | 39 | 1,833 (0.80) | 61 |
| Hardcaml | 466 | 789 | 251 | 239 | 226 | 1,971 (0.89) | 81 |
| DFHDL | 488 | 1,215 | 94 | 216 | 27 | 2,040 (1.10) | 62 |
| Spade | 364 | 1,269 | 285 | 119 | 47 | 2,084 (0.90) | 90 |
| Silice | 299 | 819 | 304 | 124 | 649 | 2,195 (1.49) | 128 |
| TL-Verilog | 221 | 798 | 148 | 202 | 832 | 2,201 (1.29) | 124 |
| ROHD | 398 | 1,204 | 188 | 301 | 163 | 2,254 (0.94) | 91 |
| Kanagawa | 634 | 1,434 | 198 | 177 | 97 | 2,540 (1.08) | 77 |
| Clash | 510 | 938 | 574 | 77 | 476 | 2,575 (1.20) | 82 |
| MyHDL | 516 | 1,119 | 214 | 463 | 263 | 2,575 (1.02) | 78 |
| Pyrope | 816 | 1,235 | 285 | 346 | 259 | 2,941 (1.53) | 88 |
| XLS | 1,247 | 1,586 | 299 | 281 | 59 | 3,472 (1.48) | 80 |
| Filament | 1,388 | 2,083 | 385 | 289 | 1,800 | 5,945 (0.98) | 149 |

(Churn: tokens changed over the base core's. Review: minutes a fluent reviewer needs to approve the five steps,
judged by one reviewer agent reading each step's whitespace-insensitive diff and the code around it, calibrated on
SystemVerilog, ±30%. Hunks, attempts and failures per step are in the report's charts.)

- **Review cost tracks what a reviewer must verify, not how much changed** (rank correlation 0.63 with tokens over
  the five steps; 0.12 for Zba/Zbb, 0.01 for branches in MEM). Zba/Zbb was half of all review time, driven by decode
  style: one row per encoding (`casez`, `case?`, `BitPat`, `M""`, tuple matches) reviews in 30-35 minutes, while a
  shorter funct7-major decode makes the reviewer prove no immediate aliases a new opcode (38-50), and Filament's
  hand-wired muxes took 85. Small diffs were costly where behavior lives in a construct's semantics the diff doesn't
  show (SpinalHDL's `haltWhen` priority and bubble collapsing, known only from library source; Spade's `reg[cond]`;
  ROHD's `Pipeline` stalls; Bluespec's rule guards; XLS's blocking receive, correct only given codegen flags), and
  where nothing checks a hand-kept list (Silice's and Filament's holds, TL-Verilog's rebuilt per-stage scopes): those
  holds took 22-45 minutes to review against 5-7 for an enable around one block. Large diffs were cheap where
  mechanical and compiler-checked (type threading for a size parameter in XLS, Clash, Bluespec, Kanagawa), and what
  passed both compiler and a quick review was never widths but stall, squash and hold priority, decode aliasing and
  hand-kept lists. Ignoring whitespace removes re-indentation noise in brace languages but hides real scope changes
  where indentation is scope (Python DSLs, Scala 3 braceless, TL-Verilog), which must be read raw.
- **Adding logic was the bulk everywhere, and varied least.** Zba/Zbb cost 550-1,600 tokens (Filament 2,083): the
  20 operations and their encodings are what any language must write, so library bit functions (count, rotate,
  population count in Chisel, SpinalHDL, Clash, Hardcaml, XLS, Kanagawa) and decode tables helped less than one
  might expect; Bluespec's was smallest, XLS's typed literals and Filament's lack of `case` and expressions largest.
- **A size parameter is cheap where a width is a value, expensive where it's a type.** Where a parameter can size
  declarations in place (SystemVerilog, VHDL generics, SpinalHDL, Chisel, Veryl, Amaranth, PyMTL3, PipelineC's
  macros, TL-Verilog's macro argument), RV32E cost 170-360 tokens. Where register indices are types defined outside
  the parameter's scope, the width had to be threaded as a type parameter through every record, function and
  signature carrying one: XLS (1,247), Filament (1,388), Pyrope (816), Bluespec (713, numeric types with provisos),
  Kanagawa (634, templates), Clash (510, a type-level `n` in every signature), Hardcaml (466, a functor around half
  the file). Bluespec, Clash and Hardcaml can't give it a default; DFHDL's natural constant parameter can't size a
  struct field, so its parameter is Scala's.
- **The hold across the pipeline separated the languages most, relative to its logic.** Where registers take an enable
  or all state updates sit in one block, it was one condition: SystemVerilog, Chisel, VHDL, Veryl, DFHDL and PipelineC
  (26-40 tokens), Amaranth's `EnableInserter`, Hardcaml's global enable (v0.17.1; gone in the v0.18 preview), Spade's
  `reg[!wait]` stage marker, ROHD's `Pipeline` stall list, SpinalHDL's `haltWhen` (on every stage), Bluespec's rule
  guards; XLS's blocking channel receive held the proc with no hold logic at all. Where a pipeline construct has no
  hold, it was rebuilt: TL-Verilog (832: per-stage scopes recirculating `$ANY`, and a SandPiper bug in sizing `$ANY`),
  Silice (649: always-block pipelines can't stall, so each stage re-assigns its outputs), Filament (1,800: its enables
  come from static invocation events, so all 33 registers became holding registers). Clash's 476 were its agent's choice
  of an enable per register: `andEnable` around a stage function narrows the hidden enable of a group of registers, and
  a reproduction passed in 129. A pipeline abstraction helped a cross-cutting change when it modeled stalls and hurt
  when it didn't.
- **Removal and retiming were small everywhere** (58-574 tokens). Moving branch resolution a stage later needed
  no new pipeline registers where stages refer to each other's values (TL-Verilog's `>>N`, Spade's stage
  references, Silice's trickling, SpinalHDL's builder registering what a later stage reads), but its cost tracked
  the squash logic more than the pipeline style (Clash 77, Spade 119, Silice 124, SpinalHDL 152, SystemVerilog 199,
  TL-Verilog 202). Removal can't be checked in simulation (the dead forwarding path is unobservable), so it rests on the
  agents' discipline; every agent removed it.
- **The removal exposed a latent hazard in six cores.** With the stall widened to any dependency on EX, a taken JAL
  could now stall and redirect in the same cycle. Hardcaml, Bluespec, Clash and Silice let the stall win (losing
  the jump); ROHD's and Spade's built-in pipeline stalls held the squashed instruction, which then ran. Each was a
  failed simulation in step 3, fixed in a line, but it shows where a language's stall construct doesn't know about
  squashes.
- **The hardware moved as the changes implied, but the timing-motivated steps bought little.** RV32E's halved
  register file (about 480 fewer flops in every language, so none kept 32 registers) more than paid for Zba/Zbb:
  area fell 16% (median). Through SystemVerilog's recorded steps (each through the full flow), the critical path
  went 8.7 ns (base), 8.1, 8.0 (Zba/Zbb), 7.6 (no forwarding from MEM: -6%, as intended), 8.0 (branches resolved in
  MEM: no gain, as the redirect wasn't the critical path) and 9.1 ns (wait states: +14%, the hold driving every
  register's enable), and area rose 8% for the hold. Across languages the final critical path ranged from -37% to
  +69% of each language's base (median +3%), tracking incidental mapping (logic depth moved by up to 10 levels
  either way), so it isn't a language comparison.
- **Effort was low and failures rare** (0-3 failed attempts over the five steps for most; DFHDL 9, mostly finding that
  its constant parameters crash elaboration when they size a struct; Bluespec 5, two of them a rule-schedule conflict in
  step 5): changes to working code in a mature toolchain rarely fail. The difficulty shows in how much code a change
  touches and how far it spreads, not in failed builds.

## Working with an AI

Every implementation here was written by an AI (Claude Opus 5.5), mostly by agents working unattended, and every
one passed. How much effort each took, on the controlled RISC-V, UART and JPEG input rounds and the less controlled
later JPEG rounds ([METRICS.md](METRICS.md) "Working with an AI"; data in `designs/<design>/ai-effort.json`, the
agents' own accounts in `designs/<design>/ai-reports/`; output tokens and what cost effort are the RISC-V round's;
SystemVerilog was the later rounds' reference, written with their specs, except on the IDCT):

| HDL | Failed attempts (RISC-V / UART / JPEG input) | Attempts (same) | Later JPEG rounds, failed (IDCT / 2-D IDCT / output / decoder) | Output tokens (k) | What cost effort | Exposure (GitHub) |
|---|---|---|---|---|---|---|
| ROHD | 0 / 0 / 0 | 3 / 3 / 4 | 0 / 0 / 0 / 1 | 5 | `Pipeline`'s single-use signal proxies | 0.5k stars |
| Chisel | 0 / 1 / 0 | 3 / 4 / 6 | 2 / 1 / 0 / 0 | 3 | Nothing notable; passed on its first build | 4.8k stars |
| TL-Verilog | 1 / 0 / 0 | 8 / 5 / 8 | 1 / 0 / 0 / 6 | 36 | Choosing `>>N` offsets; the stall as recirculation (TL-Verilog's model replays); SV signedness in `? :` | 0.4k repos |
| Bluespec | 1 / 0 / 0 | 9 / 7 / 8 | 0 / 3 / 1 / 4 | 6 | Rule scheduling forced a conflict-free register file; library primitives (toolchain) | 0.7k repos |
| Hardcaml | 1 / 0 / 1 | 5 / 3 / 5 | 1 / 2 / 0 / 0 | 15 | Wires for every backward reference | 1.2k stars |
| PyMTL3 | 1 / 1 / 0 | 3 / 4 / 7 | 3 / 1 / 1 / 1 | 7 | Its translatable subset: no signed operations, no `and`/`or`/`not` | 0.5k stars |
| Veryl | 1 / 1 / 0 | 13 / 8 / 7 | 1 / 2 / 0 / 0 | 10 | SV signedness rules in expressions; 0-based arrays only | 1.1k stars |
| PipelineC | 1 / 0 / 1 | 17 / 5 / 8 | 3 / 0 / 1 / 2 | 18 | Compiler crashes (enum compares, struct-field slices); ~25 s builds | 0.8k stars |
| Filament | 3 / 0 / 0 | 8 / 3 / 5 | 1 / 1 / 1 / 2 | 15 | Timeline types can't describe the pipeline (trusted primitives, as on the ring); followed its `frisc` example | 0.2k stars |
| SystemVerilog | 2 / 1 / 1 | 5 / 6 / 4 | 4 / – / – / – | 1 | SV semantic traps: static initializers in `always_comb`, signedness in `? :` | 57k repos |
| VHDL | 1 / 2 / 1 | 5 / 6 / 4 | 5 / 0 / 0 / 3 | 30 | Verbosity; no conditional expressions in VHDL-2008 | 68k repos |
| Clash | 2 / 1 / 1 | 7 / 4 / 5 | 3 / 5 / 3 / 4 | 8 | Applicative noise; Prelude name clashes | 1.6k stars |
| SpinalHDL | 1 / 1 / 2 | 6 / 4 / 7 | 3 / 4 / 2 / 0 | 9 | Read the Pipeline library's source to confirm cycle semantics | 2.1k stars |
| Silice | 1 / 1 / 2 | 13 / 8 / 8 | 0 / 5 / 1 / 1 | 15 | Keyword clashes; a declaration-scoping bug; followed its ice-v cores | 1.4k stars |
| Kanagawa | 2 / 1 / 3 | 13 / 7 / 13 | 4 / 2 / 0 / 2 | 21 | A miscompile (sign extension in templates); width growth into template arguments | 0.1k stars |
| Spade | 5 / 0 / 2 | 14 / 4 / 7 | 3 / 6 / 0 / 7 | 24 | Compiler panics; stall semantics; followed the author's spade-v core | 0.1k stars (GitLab) |
| MyHDL | 1 / 3 / 4 | 4 / 6 / 11 | 0 / 0 / 0 / 1 | 18 | No records; generators must be `@block`s | 1.1k stars |
| Amaranth | 1 / 0 / 9 | 3 / 3 / 14 | 3 / 0 / 0 / 1 | 7 | Memory read ports aren't write-through | 2.1k stars |
| XLS | 11 / 3 / 1 | 21 / 8 / 6 | 4 / 3 / 6 / 9 | 11 | Its scheduler can't make this pipeline; token ordering; forced reset | 2.0k stars |
| Pyrope | 8 / 2 / 6 | 25 / 9 / 11 | 10 / 2 / 0 / 14 | 18 | Register-read semantics differed from the ring's notes (only memories see same-cycle writes); tuple and range quirks; a build fix | 0.3k stars (LiveHD) |
| DFHDL | 15 / 6 / 3 | 35 / 11 / 10 | 3 / 1 / 1 / 1 | 34 | Compiler crashes and a silent miscompile | 0.1k stars |

The RISC-V round's SystemVerilog and TL-Verilog are from re-runs in a clean copy of the repository with only what
the other agents had (the TL-Verilog agent with SystemVerilog as its reference, the SystemVerilog agent with VHDL),
and no Makerchip skill or tools (audited in its transcript). Both re-implementations passed and came out smaller than the
coordinator's (core tokens 1,559 vs 1,688 for TL-Verilog before its alignment, 1,684 vs 1,812 for SystemVerilog).

- **Toolchain maturity and model fit predicted effort; familiarity and exposure much less.** DFHDL (24 failed
  attempts in the controlled rounds), Pyrope (16) and XLS (15) lost theirs to compiler bugs, semantics that
  differed from what was documented or expected, and an execution model that didn't fit, not to unfamiliar syntax;
  Amaranth's 10 are mostly one toolchain interaction (yosys-slang crashing on its JPEG input's anonymous nets, which
  the flow now renames). Most languages, mainstream or rarely seen, failed 0-4 times over the three rounds, a band
  in which single failures are noise. SystemVerilog sits in it (4, one of them the same agent's VHDL charged to it
  by the attribution heuristic): two Verilator width warnings the flow's lint makes fatal, and one simulation
  mismatch; ROHD, Chisel, TL-Verilog and Bluespec, far less familiar, failed 0-1 times. The agent's far greater
  exposure to SystemVerilog bought no measurable advantage on designs this size: with a mature toolchain and a
  precise spec, it rarely fails in any language.
- **The later rounds count less cleanly and ranked the languages differently** (rank correlation 0.43 of total
  failed attempts with the controlled rounds, SystemVerilog aside): their briefs asked for verification beyond the
  testbench (exhaustive table checks, flop comparisons), and agents had their own earlier implementations to
  reuse. Pyrope (26) and XLS (22) stayed hardest, Spade (16) and Clash (15) rose, and DFHDL fell to 6.
- **A language's own reference designs helped.** The agents for Spade, Silice and Filament found and followed the
  language authors' RISC-V cores for idioms; Kanagawa's standard-library core was a different microarchitecture,
  and the agent wrote its own decoder (the library's would have shrunk its core well below the others').
- **Tokens measure deliberation and code size more than difficulty**: VHDL and MyHDL had one failed attempt each
  but high output, spent writing verbose code (VHDL's cores are 1.24-1.5x SystemVerilog's in tokens) and
  checking it; TL-Verilog's agent reasoned at length about `>>N` offsets but needed one retry. Chisel's 3k is the
  floor.
- **The UART took 40% of the RISC-V core's failed attempts** (24 vs 59). Most agents report passing the testbench
  on their first simulation, so their failures were compile errors. DFHDL again had the most (6, including a
  compiler crash in its `MatchToIf` stage), then XLS and MyHDL (3). The TL-Verilog agent, like the rest, had no
  Makerchip skill or tools (audited in its transcript).
- **The JPEG input round (shell and module together) took 37 failed attempts.** Integration cost attempts where a
  toolchain or a language's naming didn't fit: Amaranth's anonymous nets crashed yosys-slang (9), Pyrope's
  tuple-register resets must be literals (6), MyHDL (4) and Kanagawa (3; a frontend bug). (Attempts are split
  between the shell and the module only roughly: agents often built both in one command.)
- **Curated guidance is untested**: a further run with the Makerchip skills would measure what curated AI
  guidance is worth, the lever any HDL's community controls.

## What this suggests for HDL research

- **Pipelines with feedback are the gap between HLS and RTL.** Neither HLS language's scheduler could produce a
  textbook CPU pipeline (forwarding, stalls, squashes); both were written as RTL in their own syntax. The languages
  with the most compact CPUs are those whose pipeline constructs model stages *and* references between in-flight
  instructions (Silice, TL-Verilog, SpinalHDL's Pipeline API, and Spade's stage references). First-class flush
  (only SpinalHDL has it) and stall semantics that don't fan out to every register (Spade's) are open design points.
- **Library components need cycle-level contracts.** Whether a standard FIFO could be used depended on details (a
  registered or combinational head, whether "full" counts a same-cycle pop, bypass when empty, capacity) that agents
  established by reading library sources, and SpinalHDL's default (`latency = 2`) changes both timing and capacity,
  documented only under older flag names. Machine-checkable timing contracts on library interfaces (what Filament's
  types do for fixed schedules, but for data-dependent control) would let a designer, or an AI, choose components
  safely.
- **Sequential styles lack a cycle-exact mode, and a reset contract.** Every sequential or HLS style tried here but
  Bluespec's `StmtFSM` spends cycles on control flow or schedules freely (DFHDL's RT processes document zero-cost
  control flow too, untried); none can say "this step happens at the next tick" for a tick at a runtime rate, so all 21
  base UARTs are RTL, and even with timing relaxed every sequential UART kept its timebase in RTL and waited on
  timestamps. `StmtFSM`, with a defined cycle cost per construct (and none for control flow), stayed cycle-exact.
  Compiler-generated control also needs a reset the design controls (PipelineC's has none; Kanagawa's needs a startup
  sequence).
- **Reuse stops at the Verilog boundary.** Every language could write the IDCT once, but nearly all emitted it twice,
  and those that name ports in text restated the interface per specialization. A generator that can emit a
  parameterized Verilog module, or specialize an interface without restating it, would carry reuse into the
  codebases these languages must join.
- **Interoperability is a feature to design, not a backend detail.** What made a drop-in easy was first-class
  control of module, port, clock and reset names and polarity; output that is self-contained (one module, or
  prefixed helpers) and escapes the target's reserved words; and, for languages built on channels, methods or
  threads, a raw-port escape hatch with same-cycle paths. Each was missing in several languages here, and each is
  cheap to provide.
- **State retention is power intent.** Whether flops got enables, and so clock gates, depended on how the code
  expressed "hold" (a hold path, not a recurrence or a read of the write mux) and whether registers loaded values
  nothing reads, not on the designer's intent; that was most of the power spread before alignment. Every language
  here can write either form, but some idioms make the costly one natural (writing before reading in sequential
  semantics, recurrences such as `x + cond`, "don't care" loads). Compilers could emit enable-style code (or clock
  gates) for retained state regardless of the source's form, or languages could make holding the default and
  loading the exception.

- **The open problem isn't hardware quality for structural designs**; it's expressiveness and the debugging bridge
  back from generated Verilog. Most languages here produce identical hardware; they differ in how much the designer
  writes and how recognizable the output is.
- **Payload transport is a distinct axis from type-system power.** Strong type systems (Clash, Spade, Hardcaml,
  XLS) give genericity through parameters or inference; only TL-Verilog's `$ANY` removes payload types altogether.
  Structural, field-level flow is underexplored outside TL-Verilog.
- **Power intent belongs with validity.** Languages that already model validity (when-conditions, option types,
  pipeline occupancy) can derive clock gating almost for free; elsewhere it's extra code and cell binding. Few do it
  today, and only for some structures.
- **Idioms leak through synthesis.** Option types and HLS channel models cost area unless synthesis exploits
  don't-cares or the compiler avoids emitting them; compilers that lower option types could emit cheaper encodings.
- **Sequential semantics and stateful structures don't mix well.** Four languages hit the same read-after-write
  pitfall on the ring; languages with sequential per-cycle semantics might benefit from an explicit
  previous-cycle reference (like TL-Verilog's `>>1$sig`), distinct from reading a variable's current value.

## Compared with DAC 2020

The session showed TL-Verilog, Clash and Pyrope rings that weren't behaviorally equivalent (Clash's had retry
backpressure and dropped returning packets; Pyrope's used fluid backpressure). Here a single spec makes 21 HDLs
comparable cycle for cycle, at the cost of steering each away from its preferred flow-control style. Pyrope's
syntax has changed completely since 2020 (its current ring reads much like the SystemVerilog one, minus
declarations), and Clash's generic ring, with no signatures at all, is the closest analogue to TL-Verilog's
`$ANY` ring that type inference allows.

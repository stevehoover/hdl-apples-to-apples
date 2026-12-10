<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, for jpeg-input and jpeg-input-glue, 2026-12-01, verbatim. Token counts in it predate the flow counting build settings files (designs/jpeg-input/SPEC.md "Measures"). Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

All six implementations are done. Sim, Gate sim and Gate sim with tool-inserted clock gating all PASS in the final `--no-record` runs, with no port-check errors and no hand-written adapter in any of them. No `build.sh` needed changes. Per your rules I didn't touch git, commit, or write a draft commit message.

Files:
- `/home/steve/repos/hdl-apples-to-apples/designs/jpeg-input-glue/{chisel,spinalhdl,dfhdl}/JpegInput.scala`
- `/home/steve/repos/hdl-apples-to-apples/designs/jpeg-input/{chisel,spinalhdl,dfhdl}/JpegInput.scala`
- README gotcha bullets in the "Use" sections of `toolchains/{chisel,spinalhdl,dfhdl}/README.md`

## Results (tokens from result.json)

| HDL | Shell total | Module core | Module total | Flops | sky130 area (µm²) |
|---|---|---|---|---|---|
| chisel | 412 | 1270 | 1690 | 122 | 5398 |
| spinalhdl | 364 | 1308 | 1686 | 125 | 5839 |
| dfhdl | 412 | 1368 | 1731 | 125 | 5692 |

All three modules use the same restructured logic, not a transliteration:
- **State machine:** the original's 18 states become a phase enum (Idle, Active, LengthHigh, LengthLow, Segment, ScanData) plus a register for the kind of segment (Skipped, Dqt, Dht, Sof, Sos). The marker codes are a Scala `Seq` looped over.
- **Marker detection** is gated by `inport_valid_i`, which the spec lists as a legitimate rewrite.
- **Length:** only the original's last write is kept (the low length byte − 2, 16-bit wrap).
- **Mode:** at the end of the SOF segment it falls back to Unsupported. That is provably the register's value at that point.
- **Header fields** are written whether or not the input is valid, as in the original. This matters when the 6-bit index wraps.
- **Registers whose reset can't be observed** (length, index, kind, the held data byte) have no reset.

## Chisel
- **Interface:** `class JpegInput extends RawModule with ImplicitClock with ImplicitReset`.
  - `override def desiredName = "jpeg_input"` sets the module name.
  - `val clk_i = IO(Input(Clock()))` and `val rst_i = IO(Input(Bool()))`, with `implicitClock` and `implicitReset` overridden to point at them. A `Bool` reset is synchronous.
  - Every other port is an `IO` named after its val; `val a, b = IO(...)` declares several at once.
  - Everything is native.
- **Build:** firtool emits one file, `gen/jpeg_input.sv`, containing the single module `jpeg_input`. The flags are `-disable-all-randomization -strip-debug-info -default-layer-specialization=enable`.
- **Shell vs module glue:** the module adds `import chisel3.util._` (for `switch`, `MuxCase` and `RegEnable`). The shell zeroes its outputs in a single `Seq(...).foreach(_ := 0.U)`.
- **Easy/hard:** both designs passed on the first build. One trap: a field defined later in a Scala class body reads as null. `:=` from a wider `UInt` truncates silently.

## SpinalHDL
- **Interface:**
  - `setDefinitionName("jpeg_input")` sets the module name.
  - Ports are declared directly as members of the component (`val a = in(Bool())`), so they get no `io_` prefix.
  - `ClockDomain.current.renamePulledWires(clock = "clk_i", reset = "rst_i")` names the clock and reset. It also creates those ports in the shell, which has no registers.
  - The synchronous reset comes from `SpinalConfig(defaultConfigForClockDomains = ClockDomainConfig(resetKind = SYNC))`.
  - Everything is native.
- **Build:** one file, `gen/jpeg_input.v`, with the single module. It starts with `` `timescale 1ns/1ps ``. The module output is 711 lines: `*_string` debug registers under `` `ifndef SYNTHESIS `` inflate it, and the flow counts 696 generated lines.
- **Logic:** uses `spinal.lib.fsm.StateMachine` (`makeInstantEntry`, plus an `always { goto(idle) }` override), `RegNextWhen`, SpinalEnums and Bundles.
- **Shell vs module glue:** the module adds the `spinalhdl-lib` dependency and imports `spinal.lib._` and `spinal.lib.fsm._`.
- **Gotchas hit:**
  - A Bundle field named `component` clashes with Bundle's own member.
  - `val Seq(a, b, c) = vec.map(...)` gives `Any`s; `vec.toSeq.map` is needed.
  - A component `val` holding SpinalEnum elements renamed those elements in the Verilog (for example `Kind_segments_4_1`). Making it a `def` fixed it.

## DFHDL
- **Interface:**
  - `@hw.annotation.setName("jpeg_input")` on the class sets the module name.
  - `@timing.clock(portName = "clk_i", inclusionPolicy = _.alwaysattop)` and `@timing.reset(portName = "rst_i", inclusionPolicy = _.alwaysattop)` name the clock and reset. The reset defaults to synchronous, active high. `alwaysattop` is lowercase in 0.23.3, while the docs say `AlwaysAtTop`. Without it, the shell would have no clock or reset ports.
  - Ports are named after their vals; `val a, b = Bit <> IN` works.
  - Everything is native.
- **Build:** `gen/jpeg_input.sv` (the single module) plus `gen/include/dfhdl_defs.svh`. The existing `build.sh` works unchanged: the hdl folder follows the `setName` name, and the cache folder stays under the class name.
  - Each output file starts with `` `default_nettype none `` and never restores it. Host files compiled after it that rely on implicit nets would break; that didn't happen here.
- **Shell vs module glue:** identical, apart from the zeroing statements.
- **Hard parts (0.23.3):**
  - A val named `byte` is emitted as an unescaped SV keyword, giving invalid SV that only the flow's port check caught. A val named `end` was renamed `end_0`.
  - `Bits.as(Bits(8) X 4)` puts the most significant byte at element 0, so I index with `3 - byteIndex`. Reading the bytes in the wrong order deadlocked the simulation: the testbench waits forever for an accept and has no timeout.
  - An `if` expression ending in `else 1` gets a type that a later `&&` rejects ("Unsupported argument types for this operation"). The error is reported where the value is used, not where it's defined. Writing the type explicitly (`: Bit <> VAL`) fixed it.
  - Builds take about 16–35 s, against about 5 s for Chisel and SpinalHDL.

## Observations for comparing HDLs
- All three produced the exact interface with language features alone: zero adapter tokens, and no changes to any `build.sh`.
- Glue sizes: SpinalHDL is the smallest shell (364 tokens); Chisel and DFHDL tie at 412.
  - Chisel needs the RawModule and implicit-clock traits plus two overrides.
  - SpinalHDL needs only a rename call. Its synchronous reset is set in the generator's config rather than on the module.
  - DFHDL puts the name, clock and reset in three annotations on the class.
- SpinalHDL and DFHDL create clock and reset ports only when something uses them, so a register-less module needs an explicit step: SpinalHDL's rename call creates them, DFHDL needs `alwaysattop`. Chisel's ports exist because they are declared as IOs.
- The combinational path from the downstream accepts to `inport_accept_o` needed nothing special in any of the three.
- Core sizes are similar (1270–1368 tokens), against the original's 4,070 tokens without comments.
- Flop counts are 122–125. The original's comes to roughly 120 by hand count; the difference is the phase plus kind registers replacing the 5-bit state.

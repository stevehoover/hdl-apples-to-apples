# jpeg-decoder in Filament

## What was built

`designs/jpeg-decoder/filament/`: the whole decoder as the Filament component `JpegCore` (`jpeg_core.fil`, the one
top-level `.fil` that `build.sh` compiles), wrapped by `adapter.sv` (core_jpeg's `clk_i`/`rst_i`; Filament always
names them `clk`/`reset`). The stages are in `stages/`, one file per SV module, as the SV reference:

- New: `jpeg_bitbuffer.fil` (`JpegBitBuffer`), `jpeg_dht.fil` (`JpegDht`, `DhtTable` and the compile-time table
  generation), `jpeg_mcu_proc.fil` (`JpegMcuProc` and `JpegMcuId`), `jpeg_dqt.fil` (`JpegDqt`, with a compile-time
  `ZigZag`), and `common.fil` (the reused designs' shared helpers, below).
- Reused: `jpeg_input.fil`, `jpeg_idct2d.fil` + `jpeg_idct.fil`, `jpeg_output.fil`.
- `recast.sv`: a one-line Verilog primitive with a Filament `extern` signature (below).

`JpegCore` only instantiates and connects the stages (its core is all stitching, as SV's `jpeg_core`). Everything
is a netlist of primitive instances (`Add`, `Mux`, `Eq`, `ContPrev`, ...), every signal in the one-cycle interval
`['G, 'G+1]` of an invocation that recurs every cycle, with state in `ContPrev` registers, as in this repo's other
Filament designs: the timeline types check widths and structure, not the decoder's data-dependent timing.

## Reuse

The reused designs' logic is unchanged. Changes, each stated in the file's header:

- Their tops lose `#[toplevel]` (and their adapters), and the code-tier markers move as in the SV reference: their
  interfaces and output wiring are stitching inside the core.
- **Global names**: every reused file defined its own identical helpers (`Is`, `Reg`, `DataReg`, `CtlReg`, `Count`,
  `Decode`, `Pick`, `Ram`), and Filament's component names are global, so importing them together fails. They're
  moved unchanged into `stages/common.fil`, which each stage imports; the new stages use them too.
- `jpeg_idct.fil` sits beside `jpeg_idct2d.fil` instead of in `lib/`.

**Timing mismatch at the IDCT.** The reused `JpegIdct2d` is the one block whose types carry latency (its 1-D IDCTs
type their multiplier pipelines), so it has ports at `'G+2` and `'G+4` (image start for its later stages, end of
block and block id for its id FIFO) and outputs at `'G+4`. Standalone, its adapter fanned one Verilog wire out to
each; inside `JpegCore` those wires come from other stages at `'G`, and its outputs feed `JpegOutput` at `'G`. A
value at `'G+4` of invocation t is the same wire as at `'G` of invocation t+4, but Filament has no cast between
invocations, so I added one: `Recast[W]<'G: 1, 'H: 1>(in: ['G,'G+1] W) -> (out: ['H,'H+1] W)`, an `extern` whose
Verilog is `assign out = in` (`recast.sv`), trusted like the library's primitives. Eight instances in the top (four
in, four out). The alternatives were worse: looping each wire out of `JpegCore` and back in through `adapter.sv`
(15 extra ports on the component, which would no longer be self-contained), or retyping the reused 1-D IDCT to hide
its pipeline in `ContPrev`s (losing the one place the types do check timing).

## Huffman tables

Generated at compile time from T.81 Annex K's BITS and HUFFVAL, with the SV's compact listing (the AC tables'
16-bit codes' symbols left out and enumerated as the unlisted run/size symbols in increasing order). Filament can
compute at compile time, but only with parameters: `u64`s written in decimal (no hex), `+ - * / %`, `pow2` and
`if`-expressions. There are no arrays or functions; a port-less, event-less component with existential (`some`)
outputs serves as a function (`n := new Listed[T, 0]; ... n::N`), recursion as a loop. So:

- **Data**: each list (BITS, HUFFVAL's listed symbols) is 3-digit decimal numbers, six to a parameter
  (`001002003000004017, ...`), read by `Digits[K, N0, ...]`; `Bits[T, L]` and `Listed[T, K]` hold the four tables'
  literals (the two DC tables share HUFFVAL).
- **Code assignment** (`Lengths[T, L]`): each length's first code, count and preceding count, recursively (T.81 C.2).
- **Unlisted symbols** (`HuffVal`, `Unlisted`, `Mask`): the listed symbols as a 256-bit set in four `u64`s, and
  each next symbol found by recursion over candidates.
- **Hardware** (`DhtTable[T]`): `for` loops over lengths and codes instantiate a `Code[L, CODE, SYMBOL]` per entry
  (the top `L` bits compared with the code, giving `{L, SYMBOL}` or 0), ORed in a chain; `JpegDht` picks the
  requested table's result and registers it.

Checked exhaustively against the SV's `jpeg_dht_table` (all 4 x 65,536 inputs, a scratch Verilator bench on a
scratch Filament top: 0 mismatches; one changed symbol gave 3), scratch deleted. The cost: the tables are ~125 lines
with their data (SV ~55), and every monomorphized helper leaves an empty Verilog module (1,677 of the 2,373 in the output),
which dominates the 7.3 s build and the 104k generated lines. `ZigZag[K]` (the DQT's zig-zag order) is the same
kind of helper, a walk along the anti-diagonals.

## Stitching

4,574 of 24,527 core tokens (SV: 3,873 of 11,975). The top is 781 core tokens (SV 1,216), plus 39 for `recast.sv`:
instantiation is cheap, since arguments are positional and outputs are read as `inst.port` (forward references
allowed), so no connecting signals are declared; the eight `Recast`s and ten output-port assignments are its
overhead. The new stages' stitching is 1,378 tokens (SV 956): their headers, where every port carries an interval
(`img_width_i: ['G, 'G+1] 16`), and their output-port assignments, which Filament needs in a separate statement each.
The reused stages carry their own stitching as measured in their designs.

## Memories and library code

No memory construct exists in the language or library, so RAMs are registers: `Ram[W, K]` (common.fil, marked
library: a decoder, `DataReg`s and a mux tree) serves the DQT's 256-byte table RAM (written by the DQT stream, read
into a register when a coefficient arrives, as SV's), as it serves the reused IDCT buffers and FIFOs. The bit
buffer's eight bytes have five read ports, which `Ram` doesn't offer, so its register array is inline (marked
library) and its five reads are `Pick` mux trees (design logic, as SV's indexing). Library total 1,024 tokens (SV
398): the reused FIFOs and `Ram`, plus that array. Filament's registers all have a reset; `ContPrev[W, 0]`'s is to
`'x`, which synthesis drops, so memories and data registers aren't reset in hardware, as SV's.

## Deviations from the SV reference

None in the flops: Yosys (`proc; flatten; opt`) on a scratch top of just the new stages (bit buffer, DHT, MCU
decoding with MCU id, DQT) gives 2,467 flop bits, 2,461 with enable, for both. Reset bits are 115 against SV's 163:
the three DC predictions (48 bits) are cleared by an image start but not reset, as SV's, and since Filament has no
reset-free register (`ContPrev[16, 0]` resets to `'x`), Yosys keeps the image-start clear as logic in front of an
enabled flop rather than a `$sdffe`; same bits and function. Whole design: 47,746 flop bits against SV's 47,731
(after `memory_map`), the difference from the reused designs.

Language-driven, all noted in comments:

- No register resets to 1, so the DQT's segment byte index (reset 0xFF) and the MCU decoder's `first` are held
  complemented (as jpeg-input's `eof` and mode).
- The decoder's state machine is a `Pick` over per-state bundles of "step" and "next state" (Filament has no
  `case`); same encoding and transitions.
- The DHT's registered result is one 13-bit register where SV has two; the same bits and enable.
- `dc_pred[kind]` for kind 3 (no codes, never read) reads entry 2 where SV's is out of range.
- In 4:2:0, a Y block's column is `{y_count[15:2], mcu_idx[0]}` by concatenation, SV's add with a zero bit.
- The bit buffer's RAM write is blocked during an image start, as SV's, but not during reset, which Filament code
  can't read (moot: the reset sets the registers to `'x`).

## Difficulties and tool problems

It compiled and passed `--sim-only` on the first run, and the table prototype matched the SV exhaustively on its
first run; the work was in finding how to compute at compile time (the toolchain README's new "Compile-time
computation" note) and the IDCT's timing mismatch ("No cast between invocations"). Both, and the global-names issue,
are recorded in `toolchains/filament/README.md`. Verilating the 104k-line output takes ~2 minutes.

## Recorded results

`bin/compare jpeg-decoder filament` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | filament | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 24,527 / 4,574 / 1,024 / 24,998 / 25,134 | 11,975 / 3,873 / 398 / 12,123 / 12,123 |
| sky130 area (µm²) / flops | 1,329,113 / 30,112 | 1,262,318 / 30,116 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 153.0806 / 24.4743 | 174.978 / 47.338 |

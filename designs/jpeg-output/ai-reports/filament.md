# jpeg-output in Filament

## What was built

`designs/jpeg-output/filament/jpeg_output.fil`, the component `JpegOutput` and its sub-blocks, and `adapter.sv`
(core_jpeg's names for the clock and reset, which Filament always calls `clk` and `reset`; `img_end_i` is left
unconnected). No build changes.

- `OutputBuffer[B, CHROMA]`: one block-buffer definition for Y (`B` = 3: eight blocks) and both chromas (four blocks,
  `CHROMA`: read while more than one sample is counted, a compile-time `if`), as the SV's `jpeg_output_buffer`: a
  32-bit level, write and read pointers, the 4:2:0 read order computed from the next pixel count's bits (`up_addr`,
  reset but not flushed), a RAM read every cycle into a register, and a skid register loaded only when it takes a
  sample.
- `Fifo[W, K]`: 2^K W-bit entries (here `Fifo[32, 3]`) with pointers and a count, pushes dropped when full, flushed
  by an image start, its head shown even when empty.
- The top: routing by block kind, the accept threshold, the read-out control (`active`, `pix`, `quad`), color
  conversion (`Scale[C]`: a product shifted right by 12; `Saturate`), the output registers and `idle_o`.
- Helpers for what SV writes as operators, declarations and arrays: `Is`, `AtLeast`, `DataReg` (enabled, not reset),
  `CtlReg` (enabled, cleared by an image start and reset), `Count`, `Decode[K]` (a recursive one-hot decoder),
  `Pick[W, K]` (a mux tree) and `Ram[W, K]` (a bundle of `DataReg`s written through `Decode`, read through `Pick`).
  Filament has no memories, so `Ram` is the RAM of each buffer and of the FIFO.

All signals are in `['G, 'G+1]` of an invocation that recurs every cycle, with state in `ContPrev` registers, as in
the repo's other Filament designs: the timeline types check widths and structure, not timing (nothing here is a
static pipeline). No register resets to 1, so `idle_o` is a `busy` register, inverted.

## Reuse

Within the design: one `OutputBuffer`, specialized three times by parameters, and one `Ram` for the buffers and the
FIFO. The helpers (`Is`, `Pick`, `DataReg`, `CtlReg`, `Count`, `Decode`, `Ram`) are the same as jpeg-idct2d's
Filament ones, re-declared here since each design is one self-contained file.

## Stitching

348 of 4,726 core tokens (SV: 433 of 1,967). Instantiations are short: positional arguments, and outputs read as
`y.level`, `ids.head`, so no connecting signals are declared. The headers cost more than SV's: every port carries an
interval (`push_idx: ['G, 'G+1] 6`), and each sub-block's output assignments (`data = offered.out`) are marked
stitching. The FIFO's and RAM's headers are library code (below), their instantiations stitching. Constant arguments need instances (the Y buffer's `upsample` is a `Const` from the top). The core is 2.4x
SV's, as in Filament's other designs: every operator is a named instance.

## Deviations from the SV reference

None in hardware: Yosys (`proc; flatten; opt`, memories kept) infers the same non-RAM flops as SV's (96 RAM read
registers without enable; 152 enabled data bits: skid registers and pixel registers; 205 reset control bits against
SV's 205, one bit counted as enabled rather than plain), and the 1,024 RAM words as 32,768 enabled flops. SV's 24
color bits infer `$sdffce` (the saturation's 0 as a reset), Filament's the same function as `$dffe` with logic. The
FIFO's eight entries are 256 enabled flops where SV's are a memory, mapped to the same flops at synthesis.

Language-driven: RAMs are registers with decoders and mux trees (no memory construct); RAMs and data registers are
`ContPrev[W, 0]`, whose reset to `'x` synthesis drops (RTL simulation sees it; the testbench passes); `idle_o` held
complemented.

## Difficulties and tool problems

It compiled and passed `--sim-only` on the first run (build ~1.5 s; 30,413 lines of Verilog in 93 modules, most of
them the primitive library and the decoder and mux-tree levels). No new tool problems beyond those noted for
jpeg-idct2d in `toolchains/filament/README.md` (no memories; scalar bundles for compile-time `if` branches).

## Memories and library code

- **RAMs (hand-built, marked library).** Filament has no memory construct, and its library (`primitives/`) has no
  memory or FIFO, so `Ram[W, K]` builds one from registers: a `Decode[K]` write decoder, a `DataReg` per word and a
  `Pick[W, K]` read mux tree, read combinationally. `Ram` (its interface included) is library code (193 tokens); its
  instantiations (in `OutputBuffer` and `Fifo`) are stitching. `Decode`, `Pick` and `DataReg` aren't marked: they
  stand in for SV's indexing and enabled-register idiom and are used by design logic too.
- **Buffer RAMs: already aligned.** Each `OutputBuffer` has one `Ram[32, B+6]` (SV's `ram [BLOCKS * 64]`), written on
  every push (a flush doesn't stop it, as SV's) and read every cycle into a `ContPrev` without enable, as SV's
  `rd_data <= ram[rd_addr]`. The level, pointers, 4:2:0 addressing and output stage are design logic, as in SV.
- **Id FIFO (hand-built, marked library).** Now `Fifo[W, K]`, generic in width and depth (was `IdFifo`, fixed at 8 x 32
  bits), as SV's `jpeg_output_fifo` is in type and depth: pointers, a count, pushes dropped when full, the head shown
  when empty. Its header and logic are library code (388 tokens, SV's 232), its `Ram` stitching. **Aligned**
  (hardware): the `Ram` was written on every accepted push, including during a flush; it now isn't, as SV's write is
  in the non-clearing branch (dead contents either way; the sim passes).
- **Kept, language-driven:** no memory primitive (registers, decoder and mux tree, which synthesis maps to the same
  flops as SV's arrays); every Filament register has a reset, and `ContPrev[W, 0]`'s is to `'x`, which synthesis
  drops but RTL simulation sees, so a reset clobbers RAM contents, where SV's survive (comments in the header and at
  `Ram`); a write isn't blocked during reset, as SV's FIFO's is, since Filament code can't read the implicit reset
  (moot: the reset sets the words to `'x`).
- **Parameterization.** Width and power-of-2 depth parameterize `Ram` and `Fifo` easily (`let N = pow2(K)`), so a
  standard library could provide both; but Filament has no type parameters (bit vectors only), so SV's
  `#(parameter type T)` FIFO of `block_id_t` becomes a 32-bit FIFO whose user slices the fields.

`bin/compare jpeg-output filament --sim-only --no-record`: Sim=PASS.

## Recorded results

`bin/compare jpeg-output filament` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | filament | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 4,726 / 348 / 581 / 5,147 / 5,321 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,280,045 / 33,187 | 1,278,110 / 33,190 |
| Logic depth | 41 | 41 |
| Power / tool-gated power (mW) | 220.8937 / 43.8195 | 237.7357 / 42.1674 |

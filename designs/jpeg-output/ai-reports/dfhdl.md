# jpeg-output in DFHDL

## What was built

`designs/jpeg-output/dfhdl/JpegOutput.scala`: DFHDL emits `jpeg_output.sv`, `OutputBuffer.sv` (`OutputBuffer_0` for
Y, `_1` for chroma, used twice), `IdFifo.sv` and `jpeg_output_defs.svh` (enums and the id struct).
`toolchains/dfhdl/build.sh` unchanged; no adapter.

- `JpegOutput` is an RT design named `jpeg_output` by `@hw.annotation.setName`, clock and reset `clk_i`/`rst_i` by
  `@timing` annotations, as jpeg-input. `img_mode_i` is a `Bits(2)` port viewed as a `Mode` enum
  (`img_mode_i.as(Mode)`: an enum port would be emitted with the enum's SV type), and the id a `BlockId` struct
  (`kind: Kind`, `y`, `x`) via `inport_id_i.as(BlockId)`. The pixel registers, `outport_valid_o` and `idle_o` are
  `OUT.REG` ports.
- `OutputBuffer(blocks, chroma)`: one RT design with Scala parameters, specialized for Y (8 blocks) and Cb/Cr (4
  blocks, read while more than one sample is counted, 4:2:0 read order computed). A register-vector RAM written by
  position at the write count's block and read every cycle into a register (the output can show a read not taken),
  a skid register loaded only when it takes a value, a 32-bit level, and the 4:2:0 read address reset only by
  `rst_i`.
- `IdFifo[T <: DFType](entry, depth = 8)`: generic over its entry type, instantiated as `IdFifo(BlockId)`; drops
  pushes when full, flushed by the image start, head readable when empty, pointers and a count as SV's.
- Control, color conversion (a saturating Scala function value, inlined three times), the output register and idle
  are in the top, as SV's.
- Reset: control state only. RAMs, read, skid and pixel registers are written from regions of a related domain
  without the reset (the toolchain's idiom); the FIFO's entries are in the reset domain without `init` (held during
  reset, as SV's, which writes them in the `else` of `rst_i || flush_i`).

## Reuse and stitching

317 of 1,946 core tokens (SV: 433 of 1,967). Stitching is `OutputBuffer`'s port declarations (`IdFifo`'s are
library code, as SV's), the three `OutputBuffer` and one `IdFifo` instantiations with their port-by-port `<>` connections, and the `id` alias of the
FIFO's head. There are no connecting-signal declarations (a child's ports are referenced directly, `y.level`,
`cb.data`), which is most of the saving against SV; the three buffers' connections are written out (a Scala helper
that instantiates and connects a buffer would be shorter, but a `def` with hardware arguments becomes a module per
call in DFHDL; a function value might work, untried). No jpeg component of an
earlier design was reusable.

## Deviations from the SV reference

None in the microarchitecture. Yosys's flop inference (with `memories = true`) matches SV exactly: 453 flop bits,
229 with reset, 350 with enable. The image start is an explicit `if (flush)` branch in each block, as SV's
`rst_i || flush_i`.

## Memories and library code

- **RAMs**: each `OutputBuffer`'s RAM is a register vector (`SInt(32) X (blocks * 64) <> VAR.REG`), DFHDL's memory
  primitive (an SV unpacked array in the output, as SV's array). No library code, as in SV.
- **Library code**: `IdFifo`, the generic FIFO (generic over its entry type, `depth` a Scala parameter), with its
  own interface: 255 tokens (SV: 232, `jpeg_output_fifo`, also marked whole). Its port declarations moved from
  stitching to library (stitching 376 to 317 tokens); its instantiation stays stitching. DFHDL's library
  (`dfhdl.lib`: a ROM, constant dividers, matrix algebra) has no FIFO. A type parameter (`T <: DFType`) makes it
  as reusable as SV's `parameter type T`.
- **Aligned already, nothing changed in hardware**: the RAMs are SV's (written when a sample comes, read every
  cycle into a register with no read enable, no reset of contents), and the FIFO is SV's (entries without reset,
  pointers and a count, pushes dropped when full, head read combinationally). Only the markers changed.
- **Differences kept**: none in the memories. As in jpeg-idct2d, unreset contents are written from a region of a
  related domain without the reset (a register only lacking `init` is held during reset, through an enable), a few
  lines of language cost; the FIFO's entries, held during reset in SV too, stay in the reset domain.

## Difficulties and tool problems

Passed simulation after three compile iterations:

- An `if` expression over widths computed from a Scala `Int` (`if (upsample) (mcu.bits, up_addr).toBits.uint else
  rd_ptr`) was typed `DFType <> VAL`, failing at its use; ascribing `UInt[Int] <> VAL` fixed it.
- `pop` as a `Bit <> VAR` wire connected to the buffers before its assignment was rejected as a latch (the README's
  process-FSM gotcha, which applies outside processes too); it's now a `val` defined before the instantiations.
- Cosmetic: the generated code has `x`-defaulted intermediates for inline `if` expressions inside conditional
  statements, and an unnamed concatenation in `OutputBuffer` borrowed the name `y` (the top's buffer instance).
  Notes recorded in `toolchains/dfhdl/README.md`.

## Recorded results

`bin/compare jpeg-output dfhdl` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | dfhdl | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 1,946 / 317 / 255 / 2,213 / 2,213 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,337,629 / 33,190 | 1,278,110 / 33,190 |
| Logic depth | 40 | 41 |
| Power / tool-gated power (mW) | 178.8652 / 21.5107 | 237.7357 / 42.1674 |

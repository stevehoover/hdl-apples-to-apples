# jpeg-idct2d in chisel

(Written by the orchestrator: the agent completed and recorded this design but hit a usage limit before writing its report. What follows is the implementation's own header comment, from `JpegIdct2d.scala`.)

core_jpeg's 2-D IDCT, jpeg_idct (../SPEC.md), in Chisel. Dequantized coefficients arrive one at a time, by position
in their 8x8 block, and each block's 64 results leave in column-major order with the block's id:  coefficients ->
BlockBuffer (4 blocks)  -> JpegIdct (rows)    -> BlockBuffer (2 blocks, read by column) -> JpegIdct (columns)      ->
results, with the block's id from a Queue of eight  One BlockBuffer generator (a Module whose Scala parameters are
the width, block count, read direction and whether unwritten values read as 0) serves as both the input buffer and
the transpose buffer, its interface a Decoupled input and a Valid output of four-value rows. Its four banks are Mems
with a registered read, held while idle (Chisel's SyncReadMem, as firtool lowers it, registers the address instead,
so it can't hold its read). An image start resets the buffers (withReset), since it clears exactly their control
state. JpegIdct is the jpeg-idct design's (JpegIdct.scala), instantiated for rows and columns; the id FIFO is
chisel3.util.Queue. Reset clears only control state: states, pointers, valids and the input buffer's written-
coefficient bits. > using scala 2.13.18 > using dep org.chipsalliance::chisel:7.17.0 > using plugin
org.chipsalliance:::chisel-plugin:7.17.0

## Recorded results

`bin/compare jpeg-idct2d chisel` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | chisel | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 2,420 / 714 / None / 2,630 / 2,687 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 463,347 / 9,631 | 457,304 / 9,577 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 54.7427 / 17.9353 | 55.2358 / 16.7777 |

## Memories and library code

- **RAMs (primitive).** The four banks of each `BlockBuffer` are Chisel `Mem`s (a language primitive; firtool emits
  each as its own `<name>_<depth>x<width>` module with a combinational read), organized as SV's `mem[4][BLOCKS*16]`,
  with the same write enable (one bank per accepted coefficient) and no reset of contents. The read is registered with
  `RegEnable(mem(addr), state =/= Idle)`: a cycle ahead while a block is read, held otherwise, as SV's
  `if (state != IDLE) rd_data <= ...`. Already aligned; nothing changed.
- **FIFO (standard library).** The id FIFO is `chisel3.util.Queue(ids, 8, flush = Some(img_start_i))`, whose
  semantics match SV's inline FIFO: a push when full is dropped (`enq.ready` is `!full`), the head reads whenever (also
  when empty, `deq.bits` is `ram(deq_ptr)`), pops only when non-empty, the flush resets the pointers, no reset of
  contents. One fix-up: `Queue` writes its RAM on a push during a flush, so `ids.valid` is gated with `!img_start_i`.
- **Library code marked: none.** The RAMs are primitives and the FIFO is the standard library's, so there are no
  `BEGIN-LIBRARY` regions; the `Queue(...)` call is stitching. (SV marks its inline FIFO as library.) The
  written-coefficient bits and the buffers' addressing and control are design logic, as in SV.
- **Differences kept.** `Queue` tracks fullness with a `maybe_full` flag beside 3-bit pointers, where SV's inline FIFO
  uses 4-bit pointers with a wrap bit (one flop fewer); that's the library's structure, not a choice. `SyncReadMem`, the
  synchronous-read primitive, isn't used: as firtool lowers it, it registers the address, not the data, so it can't
  hold a read without its enable (`'x` instead), and a read of an address being written returns the new value, even
  with `SyncReadMem.ReadFirst` (noted in the source's header comment).
- **Parameterization.** `BlockBuffer` is one Scala-parameterized generator (width, block count, transpose, sparse),
  and `Queue` is generic over its element type (`Decoupled[T]`), so the library covers the FIFO fully.

Only comments changed (no hardware); `bin/compare jpeg-idct2d chisel --sim-only --no-record`: Sim=PASS.

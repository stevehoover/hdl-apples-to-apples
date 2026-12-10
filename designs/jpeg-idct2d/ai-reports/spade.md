# jpeg-idct2d in Spade

(Written by the orchestrator from the code's header comments: the agent completed this design, passing the
testbench, but its session was interrupted before it wrote a report. The recorded results follow.)

`src/main.spade`: dequantized coefficients arrive one at a time by position in their 8x8 block, and each block's 64
results leave in column-major order with the block's id: an input `block_buffer` (4 blocks), `idct` for rows, a
`block_buffer` read by column (2 blocks), `idct` for columns, and an inline id FIFO of eight. As in the SystemVerilog
design, one generic `block_buffer` entity serves both buffers (block count, read direction and sparseness as const
generics, value width as a type parameter). Reset and image start clear only control state.

Reuse: `src/idct_1d.spade` is the jpeg-idct design's `idct`, copied; only `pub` and the tier markers differ (its
interface is stitching here).

## Memories and library code

- **RAMs (standard-library primitive).** Each `block_buffer` bank is a `std::mem::clocked_memory` of `BLOCKS * 16`
  values (four per buffer, as SV's `mem[4][BLOCKS * 16]`), written with a per-bank enable, contents not reset. Spade
  memories read asynchronously (`read_memory`), so the synchronous read is a `reg` of the four reads, loaded while a
  block is read (`state != Idle`) and held otherwise, with the read address a cycle ahead, as SV's. That's the
  primitive's use, not library code. The sparse buffer's written bits are design logic, as in SV. Already aligned:
  nothing changed. One difference with no hardware effect: within a bank, the transpose buffer's address is
  {block, column, which of the pair}, where SV's is {block, which of the pair, column}. Same depth and width;
  `line_index` gives both buffers one address form.
- **Id FIFO (hand-built, marked library).** It's inline, as in SV: two pointers with a wrap bit over an 8-entry
  `clocked_memory`, read asynchronously at the read pointer (so an empty FIFO shows a stale entry), with the clear
  (reset or image start) resetting the pointers and blocking the write. From its clear through its read is now a
  `BEGIN-LIBRARY` region (170 tokens, 8 lines), matching SV's. `std::mem::fifo` can't replace it. It's a
  dual-clock FIFO: its pointers cross through synchronizers, so a push reaches the read side cycles later, and
  it's full one entry early. A comment at the FIFO says so.
- **Parameterization.** Spade's `clocked_memory` is generic in size, width and write ports, so it covers the RAMs.
  A single-clock FIFO with these semantics would be easy to make a generic library entity (see jpeg-output's
  `fifo<T, #uint DEPTH>`), but Spade's standard library doesn't have one.

Only markers and comments changed (no hardware). `bin/compare jpeg-idct2d spade --sim-only --no-record`: Sim=PASS.

## Recorded results

`bin/compare jpeg-idct2d spade` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | spade | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 2,981 / 396 / 170 / 3,188 / 3,230 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 456,741 / 9,577 | 457,304 / 9,577 |
| Logic depth | 34 | 35 |
| Power / tool-gated power (mW) | 55.4431 / 17.4308 | 55.2358 / 16.7777 |

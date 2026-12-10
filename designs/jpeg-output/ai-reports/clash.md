# jpeg-output in Clash

(Written by the orchestrator from the code and the recorded results: the agent finished and recorded this design,
but hit a usage limit before writing its report. Its jpeg-idct2d report covers the Clash gotchas met in both.)

## What was built

`JpegOutput.hs`: the 2-D IDCT's samples are written by position into three block buffers, Y, Cb and Cr (one
`buffer` function: a `blockRamU`, a level count and a one-sample output stage), and each Y block's id into a FIFO
(the uart design's `fifo`, flushed by an image start). Once a block is buffered in all three (4:2:0: a whole MCU),
its pixels are read out one per cycle in raster order, converted to RGB and registered as the output. Sub-blocks are
functions on signals; their signatures and applications are the stitching. Registers with reset hold control state
only; the original's quirks are kept (noted "Original:" in the code).

## Memories and library code

- **RAMs (primitive).** Each `buffer`'s storage is `blockRamU NoClearOnReset` (a clash-prelude primitive),
  written by position whenever a sample comes and read every cycle into its output register, contents not reset:
  SV's `ram` and `rd_data <= ram[rd_addr]`. Already aligned; no library code. The level, pointers, 4:2:0
  addressing and skid stage are design logic, as in SV.
- **FIFO (hand-built, library).** clash-prelude has no single-clock FIFO (`asyncFIFOSynchronizer` is dual-clock;
  clash-cores isn't part of this toolchain), so `fifo` is written over `asyncRam`. Marked library, its signature
  included (it was stitching), as SV's `jpeg_output_fifo` module; its application stays stitching.
- **Aligned (hardware changed).** The FIFO had wrap-bit pointers and no count (8 flops); it now has SV's
  structure: pointers and a count one bit wider (10 flops), a push dropped when the count is the depth, a pop only
  when valid, the flush clearing all three. It's now parameterized like SV's (`SNat n`: 2^n entries; polymorphic
  in the entry type, as SV's `parameter type T`), so it could be a library function as is.
- **Differences kept.** The depth is a power of 2, so pointers wrap by overflow (SV's `DEPTH` also only works as a
  power of 2). The FIFO's RAM is also written during reset (the reset is hidden, so the write isn't gated by it,
  as SV's is); unobservable, since the pointers reset.

`bin/compare jpeg-output clash --sim-only --no-record`: Sim=PASS (core 1,560 tokens, stitch 156). The recorded
results below predate this change.

## Recorded results

`bin/compare jpeg-output clash` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | clash | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 1,560 / 156 / 215 / 1,941 / 2,033 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,276,883 / 33,171 | 1,278,110 / 33,190 |
| Logic depth | 42 | 41 |
| Power / tool-gated power (mW) | 220.6372 / 43.2505 | 237.7357 / 42.1674 |

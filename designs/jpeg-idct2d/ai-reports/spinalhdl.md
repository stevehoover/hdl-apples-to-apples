# jpeg-idct2d in SpinalHDL

## What was built

`designs/jpeg-idct2d/spinalhdl/`: `JpegIdct2d.scala` (the top, `jpeg_idct`, and the block buffer) and `JpegIdct.scala`
(the jpeg-idct design's 1-D IDCT, copied). One `gen/jpeg_idct.v` from `Main`; no adapter, no build changes.

- `JpegIdct2d` is a `Component` named `jpeg_idct` by `setDefinitionName`, its ports its own vals and the clock domain's
  wires renamed `clk_i`/`rst_i` (synchronous reset by `SpinalConfig`), as in jpeg-input.
- `BlockBuffer(width, blocks, transposed, sparse)`: one case-class component for both the input buffer (16 bits, 4
  blocks, unwritten values read 0) and the transpose buffer (32 bits, 2 blocks, read by column), as the SV reference's
  parameterized `block_buffer`. Its interface: a `Stream` of `Value` (data, index) in, `last`, `ready`, and a `Flow`
  of `Row` (four values, index) out. Four banks are `Mem`s read by `readSync(addr, enable = reading)`, so the read
  register holds while idle; the written bits are a `sparse generate` `Area` (a `Vec` of 64-bit registers, cleared at
  read-out, read alongside the banks by `RegNextWhen`).
- An image start empties both buffers through a `ResetArea(img_start_i, cumulative = true)` around their
  instantiation: it adds to exactly the registers with an `init` (states, pointers, complete and written bits), not
  the memories or read registers, so the buffer needs no flush port.
- The id FIFO is spinal.lib's `StreamFifo(Bits(32 bits), 8, latency = 1)`: wrap-bit pointers, push dropped when full,
  `flush` from the image start, head readable when empty, as the SV's inline FIFO.

## Reuse

The 1-D IDCT is `designs/jpeg-idct/spinalhdl/JpegIdct.scala`'s `case class JpegIdct(inWidth, outShift, transposed)`,
copied unchanged but for the markers (its port vals are now stitching) and dropping its `Main` (which specialized it
into `jpeg_idct_x`/`jpeg_idct_y`). The top instantiates it twice, `JpegIdct(16, 11, false)` and `JpegIdct(32, 15,
true)`, through a Scala `def idct(...)` that also connects its ports from a `Flow[Row]`. Since its interface is still
the host's flat ports (`inport_data0_i`..`3_i`, `img_end_i`), that function maps a `Vec` onto four ports with a `zip`;
a fresh design would have given it a `Flow[Row]` input like the buffer's output, but the brief says adapt nothing.

## Stitching

689 of 2,404 core tokens (SV: 691 of 2,705; Chisel 714 of 2,420). It is: the `Value`/`Row` bundles and the
`BlockBuffer` io bundle, the 1-D IDCT's port declarations, the `idct()` helper, the `ResetArea` with the two buffer
instantiations, the field-by-field connections of the buffer `Stream`s (SpinalHDL's `<>`/`>>` would connect whole
streams, but the producers here are flat ports and the 1-D IDCT's flat outputs, so every field is a line), and the
`StreamFifo` instance with its payload/flush connections. Bulk connection would only pay off between components
designed together with bundle interfaces; with a reused component keeping its host-shaped ports, the cost is
similar to SV's named port lists.

## Deviations from the SV reference

- None in the microarchitecture (same banks, states, read-ahead with hold, written bits, wrap-bit FIFO, control-only
  reset). Checked by comparing Yosys flop inference against SV: the buffers and FIFO match bit for bit (reset and
  enable); the remaining difference (+180 word-level flop bits per 1-D IDCT) is the reused jpeg-idct component's own
  word-level shape, which synthesizes to within 1% of SV's flops there (jpeg-idct results: 2,124 vs 2,132).
- `StreamFifo` writes its RAM on a push even while flushed, so the push is gated with `!img_start_i` (SV's FIFO gives
  the flush priority).

## Memories and library code

No `BEGIN-LIBRARY` regions: nothing is hand-built. The banks are `spinal.core` `Mem`s (the language's memory
primitive, like SV's arrays), and the id FIFO is spinal.lib's `StreamFifo` (standard library), whose instantiation
and payload/flush connections are stitching. The FIFO's control (push on an end of block, pop at a block's last
result) stays core logic; in SV it sits inside the inline FIFO's library region.

Already aligned, so nothing changed: four banks of `blocks * 16` values, written with a per-bank enable, read
synchronously a cycle ahead with `readSync(addr, enable = reading)`, which holds the read register while idle as
SV's `if (state != IDLE)` does; no memory reset (a `Mem` has none, and the read and written-bit read registers are
`init`-less). The FIFO's storage, wrap-bit pointers, full drop and empty head read match SV's inline FIFO. One
difference is kept, from the library: `StreamFifo`'s `flush` doesn't stop a push in the same cycle from writing, so
the push is gated with `!img_start_i` (commented in the code). `StreamFifo` takes the payload type and depth as
parameters (`Bits(32 bits)`, 8), so a generic FIFO costs one line here, where SV's inline one is 15 lines of library
code.

## Difficulties

None blocking. The work was resumed from an interrupted attempt whose code already passed simulation; this run
reviewed its alignment (flop inference against SV) and markers, and added the composition gotchas (ResetArea as a
synchronous clear, `readSync` enable, `StreamFifo` flush vs push) to `toolchains/spinalhdl/README.md`.

## Results

Recorded run (`bin/compare jpeg-idct2d spinalhdl`): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | SpinalHDL | SystemVerilog |
|---|---|---|
| Core / stitch / component / total tokens | 2,404 / 689 / 2,593 / 2,645 | 2,705 / 691 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 450,198 / 9,569 | 457,304 / 9,577 |
| Logic depth | 34 | 35 |
| Power / tool-gated power (mW) | 56.88 / 16.16 | 55.24 / 16.78 |

Generated Verilog: 1,304 lines, 6 modules (the two `BlockBuffer` and two `JpegIdct` specializations, the
`StreamFifo` and the top), 46 lint warnings, build 5.3 s.

## Recorded results

`bin/compare jpeg-idct2d spinalhdl` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | spinalhdl | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 2,404 / 689 / None / 2,593 / 2,645 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 468,125 / 9,569 | 457,304 / 9,577 |
| Logic depth | 34 | 35 |
| Power / tool-gated power (mW) | 52.7323 / 13.6679 | 55.2358 / 16.7777 |

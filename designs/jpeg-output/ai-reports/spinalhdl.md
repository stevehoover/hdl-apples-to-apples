# jpeg-output in SpinalHDL

## What was built

`designs/jpeg-output/spinalhdl/JpegOutput.scala`: one `gen/jpeg_output.v` from `Main`; no adapter, no build changes.

- `JpegOutput` is a `Component` named `jpeg_output` by `setDefinitionName`, ports its own vals, clock/reset renamed
  `clk_i`/`rst_i` (synchronous), as in jpeg-input. `img_mode_i` is a port of a `Mode` `SpinalEnum`
  (`binarySequential`, so its encoding is the host's 2 bits), and the id is cast to a `BlockId` bundle (`x`, `y`,
  `kind: Kind`) with `inport_id_i.as(BlockId())`.
- `OutputBuffer(blocks, chroma)`: one case-class component specialized for Y (8 blocks) and Cb/Cr (4 blocks, read
  while more than one sample is counted, 4:2:0 read order computed). A `Mem` written by position at the write count's
  block, `readSync` every cycle (the output can show a read not taken), a skid register (`RegNextWhen`), a 32-bit
  level. Its interface: `flush`, `upsample`, a `Flow` of `Sample` (index, data) pushed, `pop`, and `data`/`level`
  out.
- The id FIFO is spinal.lib's `StreamFifo(BlockId(), 8, latency = 1)` (drops pushes when full, flushed by the image
  start, head readable when empty), as the spec allows.
- Control, color conversion, the output register and `idle` are in the top, as SV's.

## Reuse and stitching

279 of 1,514 core tokens (SV: 490 of 1,967). Stitching is the `Sample` bundle and the buffer's io bundle, a Scala
`def buffer(blocks, chroma, kind)` that instantiates and connects a buffer (called three times), and the
`StreamFifo`'s instantiation and payload/flush connections. It's smaller than SV's because the FIFO is a library
component (no module header to write) and one function connects all three buffers, where SV repeats three port
lists. No jpeg component of an earlier design was reusable here.

## Deviations from the SV reference

- None in the microarchitecture; Yosys's flop inference matches SV's (451 flop bits vs 453, reset 227 vs 229,
  enable 348 vs 350), the difference being the FIFO: `StreamFifo`'s wrap-bit pointers where SV's has pointers and a
  count.
- The image start (`flush`) is applied in the buffer by a final `when(io.flush)` overriding the updates, rather than a
  `ResetArea` as in jpeg-idct2d, because the 4:2:0 read address (`upAddr`) must survive it while being reset by
  `rst_i`.
- `StreamFifo` writes on a push even while flushed, so the id push is gated with `!img_start_i`.

## Memories and library code

No `BEGIN-LIBRARY` regions: nothing is hand-built. Each buffer's RAM is a `spinal.core` `Mem` (the language's memory
primitive, like SV's array), and the id FIFO is spinal.lib's `StreamFifo(BlockId(), 8, latency = 1)` (standard
library), its instantiation and connections stitching. That spares SV's `jpeg_output_fifo` module (library code,
header included). The rest of `OutputBuffer` (level, pointers, 4:2:0 addressing, skid stage) is design logic, as in
SV.

Already aligned, so nothing changed: the `Mem` is written whenever a sample comes and read every cycle by `readSync`
with no enable, as SV's unconditional `rd_data <= ram[rd_addr]`; no memory reset. Differences kept, both from the
library: `StreamFifo` keeps wrap-bit pointers where SV's FIFO keeps pointers and a count (same behavior: pushes
dropped when full, head readable when empty, `pop.valid` when not empty; 2 fewer flop bits), and its `flush` doesn't
stop a same-cycle push from writing, so the id push is gated with `!img_start_i` (commented in the code). The FIFO is
generic in its payload (`HardType`, here the `BlockId` bundle) and depth, which is what lets a library provide it at
no cost to the design, as SV's `parameter type T` does.

## Difficulties

None blocking. The work was resumed from an interrupted attempt whose code already passed simulation; this run
reviewed alignment (flop inference against SV) and markers. Gotchas are in `toolchains/spinalhdl/README.md`.

## Results

Recorded run (`bin/compare jpeg-output spinalhdl`): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | SpinalHDL | SystemVerilog |
|---|---|---|
| Core / stitch / component / total tokens | 1,514 / 279 / 1,762 / 1,811 | 1,967 / 490 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,276,098 / 33,188 | 1,278,110 / 33,190 |
| Logic depth | 43 | 41 |
| Power / tool-gated power (mW) | 221.0266 / 43.6149 | 237.7357 / 42.1674 |

## Recorded results

`bin/compare jpeg-output spinalhdl` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | spinalhdl | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 1,514 / 279 / None / 1,762 / 1,811 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,336,763 / 33,188 | 1,278,110 / 33,190 |
| Logic depth | 43 | 41 |
| Power / tool-gated power (mW) | 178.7581 / 21.5756 | 237.7357 / 42.1674 |

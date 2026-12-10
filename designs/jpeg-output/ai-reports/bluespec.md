# jpeg-output in bluespec

(Written by the orchestrator: the agent completed and recorded this design but hit a usage limit before writing its report. What follows is the implementation's own header comment, from `JpegOutput.bsv`.)

core_jpeg's jpeg_output (../SPEC.md) in Bluespec SystemVerilog: the decoder's output stage. The 2-D IDCT's samples
(each block's 64 in column order, with the block's id: its kind and position) are written by position into three
block buffers, Y, Cb and Cr (mkBlockBuffer: a BRAMCore RAM, a level count and a one-sample output stage), and each Y
block's id into a FIFO (mkDropFifo). Once a block is buffered in all three (4:2:0: a whole MCU), its pixels are read
out one per cycle in raster order (in 4:2:0, each chroma sample for a 2x2 of pixels), converted to RGB and registered
as the output, with their coordinates from the id. The block buffer's interface, module header and RAM
instantiation, the sub-blocks' instantiation and the rule calling their methods are the stitching; the FIFO, a
generic one, is library code. Behavior is the original's, quirks included (noted "Original:"); reset clears only
control state. The ports are always-enabled methods named like core_jpeg's,
whose arguments reach the rules through wires.

## Memories and library code

- **RAMs**: each block buffer's RAM is bsc's standard-library `BRAMCore` (`mkBRAMCore2(n * 64, False)`, `BRAM2.v`:
  an array with a registered read per port), so there is no library code: its instantiation is marked stitching
  and the `put` calls (a write when a sample is pushed, a read every cycle at the read-out or 4:2:0 address) are
  logic, as SV's array accesses are. It already matches SV's RAM: one RAM of `n` 64-sample blocks, written whenever
  a sample comes, read every cycle (registered, not held), no reset of the contents. Port A's read register and
  port B's write path of the true dual-port `BRAM2.v` are unused and pruned by synthesis.
- **Library code**: `mkDropFifo`, a generic FIFO polymorphic in its depth and element type (SV's
  `jpeg_output_fifo` is parameterized the same way), marked `BEGIN-LIBRARY` as a whole, interface included: 345
  tokens (SV: 232; BSV spends more on its interface: a method per port, each carried to the logic by a wire, and the
  `provisos`). Its instantiation, and the calls and `first` in the connecting rule, are stitching. Its interface
  and module header were marked stitching before; per the library rule they're now library code, so stitch fell
  from 547 to 458 tokens (the RAM instantiation joined it). The block buffers (levels, skid stage, 4:2:0
  addressing) are design logic.
- **Aligned**: nothing needed changing; only markers and comments changed. Sim PASS (`--sim-only`); core and total
  tokens unchanged.
- **Kept**: the FIFO is hand-built, not a bsc FIFO (`mkUGSizedFIFOF(8)`), because the original's head is readable
  when empty as whatever its read pointer addresses, which the `idle` and output logic read, while every bsc FIFO's
  head is a register holding the last value dequeued (the guarded ones block `first` when empty). Commented at the
  FIFO. A trial with `mkUGSizedFIFOF` (enqueue if `notFull`, dequeue if `notEmpty`, `clear` on a start) failed the
  simulation, and bsc also warned of a scheduling conflict (G0010) leaving the read-out rule unable to fire (G0021),
  so it would need its rules restructured as well.

## Recorded results

`bin/compare jpeg-output bluespec` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | bluespec | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 2,064 / 458 / 345 / 2,661 / 2,727 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,336,907 / 33,187 | 1,278,110 / 33,190 |
| Logic depth | 41 | 41 |
| Power / tool-gated power (mW) | 178.9277 / 21.5591 | 237.7357 / 42.1674 |

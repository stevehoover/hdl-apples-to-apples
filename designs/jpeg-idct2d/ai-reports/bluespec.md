# jpeg-idct2d in bluespec

(Written by the orchestrator: the agent completed and recorded this design but hit a usage limit before writing its report. What follows is the implementation's own header comment, from `JpegIdct2d.bsv`.)

core_jpeg's 2-D IDCT, jpeg_idct (../SPEC.md), in Bluespec SystemVerilog. Dequantized coefficients arrive one at a
time, by position in their 8x8 block, and each block's 64 results leave in column-major order with the block's id:
coefficients -> mkBlockBuffer (4 blocks)  -> mkJpegIdct (rows)    -> mkBlockBuffer (2 blocks, read by column) ->
mkJpegIdct (columns)      -> results, with the block's id from a FIFO of eight  One polymorphic module,
mkBlockBuffer, serves as both the input buffer and the transpose buffer: four banks of BRAMCore dual-port memory
(bsc's library RAM: registered read, enabled per cycle), so that a cycle reads four values of a row (or column) in
the order mkJpegIdct takes them. mkJpegIdct is the jpeg-idct design's (JpegIdct.bsv), instantiated for rows and for
columns. The id FIFO is inline. Reset (and an image start) clears only control state. The ports are always-enabled
methods named like core_jpeg's; arguments reach the rules through wires, and each sub-block's methods are called
every cycle (or as their enables), by one connecting rule.

## Memories and library code

- **RAMs**: each block buffer's four banks are bsc's standard-library RAM, `BRAMCore`'s `mkBRAMCore2(size, False)`
  (`BRAM2.v`: an array with a registered read per port), so there is no library code, only its use: the
  instantiation (with the function mapping the banks to their outputs) is marked stitching, and the `put` calls
  that write and read the banks are logic, as SV's array accesses are. They already match SV's banks: the same
  organization (four banks of `n * 16` values), a write enable (the call, when a value is accepted), a synchronous
  read issued a cycle ahead only while a block is read (`readBanks` fires unless `Idle`), the output holding when
  no read is called, and no reset of the contents. `BRAM2.v` is a true dual-port RAM; port A's read register and
  port B's write path are unused and pruned by synthesis.
- **Library code**: the block-id FIFO, inline in `mkJpegIdct2d` as in SV (eight `mkRegU` registers, pointers with a
  wrap bit, the head read combinationally), marked `BEGIN-LIBRARY` around its declarations, rule and head: 193
  tokens (SV: 166). Nothing else is generic: the block buffers' addressing, `complete`/`written` bits, levels and
  control are design logic.
- **Aligned**: nothing needed changing; only markers and comments changed (the bank instantiation moved into a
  stitch region, next to its outputs). Sim PASS (`--sim-only`); core and total tokens unchanged, stitch 873 to 977.
- **Kept**: the FIFO is hand-built rather than a bsc FIFO (`mkUGSizedFIFOF(8)`, `SizedFIFO.v`), because the
  original's head when empty is whatever its read pointer addresses (the slot written eight pushes before), while
  every bsc FIFO's head is a register that holds the last value dequeued (and the guarded FIFOs block `first` when
  empty). Commented at the FIFO. Parameterization isn't the obstacle: bsc's FIFOs are polymorphic in type and depth.

## Recorded results

`bin/compare jpeg-idct2d bluespec` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | bluespec | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 3,253 / 977 / 193 / 3,721 / 3,808 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 447,623 / 9,582 | 457,304 / 9,577 |
| Logic depth | 36 | 35 |
| Power / tool-gated power (mW) | 54.0317 / 17.9512 | 55.2358 / 16.7777 |

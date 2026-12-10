# jpeg-output in chisel

(Written by the orchestrator: the agent completed and recorded this design but hit a usage limit before writing its report. What follows is the implementation's own header comment, from `JpegOutput.scala`.)

core_jpeg's jpeg_output (../SPEC.md) in Chisel: the decoder's output stage. The 2-D IDCT's samples (each block's 64
in column order, with the block's id: its kind and position) are written by position into three block buffers, Y, Cb
and Cr (OutputBuffer: a Mem, a level count and a one-sample output stage), and each Y block's id into a
chisel3.util.Queue. Once a block is buffered in all three (4:2:0: a whole MCU), its pixels are read out one per cycle
in raster order (in 4:2:0, each chroma sample for a 2x2 of pixels), converted to RGB and registered as the output,
with their coordinates from the id. The buffer's interface (separate IO vals, the push a Valid of a Sample bundle),
its instantiation (a Scala function, for all three) and the Queue's are the stitching. Like jpeg-input, the component
is a RawModule with the host's ports, clk_i and rst_i (a Bool: synchronous) its implicit clock and reset. Behavior is
the original's, quirks included (noted "Original:"); reset clears only control state. > using scala 2.13.18 > using
dep org.chipsalliance::chisel:7.17.0 > using plugin org.chipsalliance:::chisel-plugin:7.17.0

## Recorded results

`bin/compare jpeg-output chisel` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | chisel | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 1,416 / 245 / None / 1,679 / 1,733 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,337,112 / 33,187 | 1,278,110 / 33,190 |
| Logic depth | 42 | 41 |
| Power / tool-gated power (mW) | 178.9337 / 21.5658 | 237.7357 / 42.1674 |

## Memories and library code

- **RAMs (primitive).** Each `OutputBuffer`'s storage is a Chisel `Mem(blocks * 64, SInt(32.W))` (a language
  primitive; firtool emits it as its own `ram_<depth>x32` module with a combinational read), written by position
  whenever a sample comes, contents not reset, as SV's `ram`. The read is `RegNext(ram(addr))`, every cycle with no
  enable, as SV's `rd_data <= ram[rd_addr]`. Already aligned; nothing changed.
- **FIFO (standard library).** The id FIFO is `chisel3.util.Queue(ids, 8, flush = Some(img_start_i))` of `BlockId`
  bundles, matching SV's generic `jpeg_output_fifo` in semantics: pushes when full are dropped, the head is readable
  even when empty, pops only when valid, the flush resets the pointers, no reset of contents. `ids.valid` is gated
  with `!img_start_i` since `Queue` would still write its RAM during a flush.
- **Library code marked: none.** SV's FIFO module is library code; Chisel's standard library provides it, and its
  `Queue(...)` instantiation is stitching. The RAMs are primitives. The buffers' level, pointers, 4:2:0 addressing and
  skid stage are design logic, as in SV.
- **Differences kept.** `Queue` keeps fullness in a `maybe_full` flag beside its pointers, where SV's FIFO keeps a
  4-bit count (three flops fewer: 33,187 vs 33,190); it's the library's structure. `SyncReadMem` isn't used even though
  this read has no enable: firtool registers its address, not the data, so a read of an address being written returns
  the new value (read-first can't be requested; `SyncReadMem.ReadFirst` lowers the same), unlike SV's registered read
  (noted at the `Mem`).
- **Parameterization.** `Queue` is generic over the element type and depth, as SV's FIFO (`parameter type T`), so
  the standard library spares the whole FIFO module.

Only comments changed (no hardware); `bin/compare jpeg-output chisel --sim-only --no-record`: Sim=PASS.

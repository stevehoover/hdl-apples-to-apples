# jpeg-output in Spade

(Written by the orchestrator from the code's header comments: the agent completed this design, passing the
testbench, but its session was interrupted before it wrote a report. The recorded results follow.)

`src/main.spade`: the 2-D IDCT's samples are written by position into three block buffers, Y, Cb and Cr
(`output_buffer`: a RAM via `std::mem::clocked_memory`/`read_memory`, a level count and a one-sample output stage),
and each Y block's id into a FIFO (`fifo`). Once a block is buffered in all three (4:2:0: a whole MCU), its pixels
are read out one per cycle in raster order, converted to RGB and registered as the output. As in the SystemVerilog
design, the two sub-blocks are generic entities and their instantiation is the stitching; reset clears only control
state. The mode and the id are typed ports (an enum, a struct), so they need no decoding.

## Memories and library code

- **RAMs (standard-library primitive).** Each `output_buffer` RAM is a `std::mem::clocked_memory` of `BLOCKS * 64`
  samples, written whenever a sample comes (a flush doesn't stop it), contents not reset. Its asynchronous
  `read_memory` goes into an enable-less `reg`, so it's read every cycle, registered, as SV's `rd_data <=
  ram[rd_addr]`. That's the primitive's use, not library code. The levels, pointers, 4:2:0 addressing and skid stage
  are design logic, as in SV. Already aligned: nothing changed.
- **FIFO (hand-built, marked library).** `fifo<T, #uint DEPTH>` has the same structure as SV's generic
  `jpeg_output_fifo`: a `clocked_memory` of `DEPTH`, two pointers and a count. Pushes when full are dropped, pops
  happen only when it's not empty, and the clear (reset or image start) resets the pointers and count and blocks
  the write. Contents aren't reset, and the head can be read when it's empty. The whole entity is now a
  `BEGIN-LIBRARY` region, header included (239 tokens, 12 lines). Its header was stitching before, so stitch
  tokens fell from 310 to 270. Its instantiation stays stitching.
- **Difference kept: Spade's `std::mem::fifo` isn't used.** It's dual-clock: its pointers cross through Gray-code
  synchronizers, so a push reaches the read side cycles later. It's also full at `NumElements - 1`, and its head
  comes through a registered `ReadPort`. That can't match the original's same-cycle behavior or its stale head
  when empty. A comment at `fifo` says so.
- **Parameterization.** `fifo` is generic in its element type and depth (a type parameter and a const generic),
  as generic as SV's `parameter type T`, so a library could provide it. Spade's standard library doesn't with these
  semantics.

Only markers and comments changed (no hardware). `bin/compare jpeg-output spade --sim-only --no-record`: Sim=PASS.

## Recorded results

`bin/compare jpeg-output spade` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | spade | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 1,779 / 270 / 239 / 2,079 / 2,120 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,337,761 / 33,190 | 1,278,110 / 33,190 |
| Logic depth | 40 | 41 |
| Power / tool-gated power (mW) | 178.7956 / 21.5797 | 237.7357 / 42.1674 |

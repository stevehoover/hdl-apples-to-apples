# jpeg-idct2d in PipelineC

## What was built

`designs/jpeg-idct2d/pipelinec/`: `jpeg_idct.c` (the block buffer, the id FIFO and the top), `idct_1d.h` (the
jpeg-idct design's 1-D IDCT, copied) and `pipelinec.args` (`--top jpeg_idct`). One PipelineC build, converted by
GHDL; no adapter, no build changes.

- The top is a `void` MAIN, `jpeg_idct()`, reading and writing `DECL_INPUT`/`DECL_OUTPUT` port globals (as
  jpeg-input's), written clock by clock: its body is a cycle, `static` locals are registers.
- Sub-blocks are functions (every call is an instance with its own `static` registers) taking their inputs and
  returning a struct of outputs. C has no generics, so the parameterized ones are macros declaring a function per
  specialization: `DECL_BLOCK_BUFFER(name, data_t, B, transpose, sparse)` (2^B blocks) declares `blocks` (16-bit,
  4 blocks, unwritten values read 0) and `transpose` (32-bit, 2 blocks, read by column), and `DECL_JPEG_IDCT`
  declares `rows` and `cols`. The address helpers (`bb_bank`, `bb_offset`, `bb_value`) are pure functions taking
  the transpose flag; constant conditions (`sparse`, `transpose`) reduce to one side.
- The four banks per buffer are PipelineC's built-in RAMs (`bank0_RAM_DP_RF_0(rd_blk, rd_off, wr_blk, wr_off,
  data, we)` on a `static data_t bank0[1 << B][16]`: an address per dimension, the read unregistered), read into
  `rd_data` (a `static` array) only while reading a block, as SV's. The written bits are `uint64_t written[1 << B]`.
- The id FIFO is inline in the top, as in SV: eight ids, 4-bit wrap-bit pointers.
- With C's sequential semantics each sub-block computes its outputs from its registers before updating them, and
  none has a combinational input-to-output path, so the top simply calls them in data-flow order
  (blocks, rows, transpose, cols) and then runs the FIFO; inside each body, reads of a register come before its
  update (e.g. the FIFO's full/empty are wires computed first).

## Reuse

`idct_1d.h` is `designs/jpeg-idct/pipelinec/jpeg_idct.h` without its host-module wrapper (`JPEG_IDCT_MODULE`), with
the markers changed (the result type and the macro's function header are stitching) and one adaptation, noted in
its header: each result's sum is cast to 32 bits before its shift. PipelineC widens `int32_t + int32_t` to 33 bits,
so jpeg-idct's results keep the sum's carry, a 22nd significant bit (SV: 21); here that bit would be stored in every
transpose-buffer word (+128 flops). (jpeg-idct's own copy has the same extra bit in its result registers; the same
cast would fix it there.) The two specializations are `DECL_JPEG_IDCT(rows, int16_t, 11, 0)` and
`DECL_JPEG_IDCT(cols, int32_t, 15, 1)`; the buffers' `data_t data[4]` outputs pass directly as the IDCT's
`in_t coef[4]` argument.

## Stitching

418 of 3,081 core tokens (14%; SV 691 of 2,705). It's the two output struct types (`<name>_out_t`, `jpeg_idct_out_t`)
and function headers (macro parameter lists included), the four macro specializations, and the four calls with the
assignments from their result structs to the ports. Cheaper than SV's because a call is positional with no port
declarations or connecting signals to declare: each sub-block's result is one struct-typed local
(`blocks_out_t row = blocks(...)`) whose fields feed the next call (`row.data` is the whole four-value row). The cost
is elsewhere: positional arguments (no names at the call), and every sub-block's interface is a typedef plus a
header, inside a macro wherever it's generic. The core is 14% larger than SV's: the copied IDCT's core is 1,551 tokens
against SV's 1,198 (one statement per register and stage), and the buffer spells out four RAM calls, loops for
array resets and `if` chains for the state machine.

## Deviations from the SV reference

None in the microarchitecture: one buffer definition with the same parameterization, four banks, read-ahead with
hold, written bits cleared at read-out (a word-wide update, `written[wr_blk] | (one << in_idx)`, where SV writes a bit
at a run-time index; same flops and enables after synthesis), wrap-bit id FIFO, reset of control state only (as
ordinary logic: the C front end has no reset). Generic Yosys synthesis (`synth -flatten`) gives 9,574 flops against
SV's 9,577 (and the memories map to the same 4,096 + 2,688 bits). The 1-D IDCTs keep jpeg-idct PipelineC's small
differences (a few more stage bits, `int16_t` constant operands).

## Memories and library code

- **RAMs**: the language's primitive. Each buffer's four banks are `static` arrays used through PipelineC's built-in
  RAM, `<array>_RAM_DP_RF_0` (one per bank, since a built-in RAM has one read port; SV indexes one `mem[4][...]`
  array, which synthesizes to the same four memories). No library code: the RAM is the primitive, its use the
  design's addressing. Storage, write enables (per bank, while the block being written isn't complete), the read
  a cycle ahead only while a block is read and holding otherwise, and no reset of contents all match SV's.
- **Kept difference**: the read register (`rd_data`, loaded while `state != BB_IDLE`) is separate from the RAM
  call, where SV's read is in the memory's own `always_ff`. The built-in RAMs have no read enable (`_RAM_DP_RF_1`'s
  registered read loads every cycle), so the registered, held read is the unregistered read plus a register with an
  enable; same flops after synthesis. `ram.h`'s `DECL_RAM_DP_W_R_1` has a read enable, but it's raw VHDL with one
  flat address that also registers the addresses and valids it's given; the built-in form was kept (and both have
  the same Verilator race, which can't show here).
- **Library code**: the id FIFO (eight ids, 4-bit wrap-bit pointers, inline in the top as in SV), marked
  `BEGIN-LIBRARY`: 150 tokens (SV 166). Structurally the same as SV's. PipelineC's library FIFO (`fifo.h`'s
  `FIFO_FWFT`) can't replace it: it has no reset or flush (this one is cleared by reset and image start), and its
  registered output stage shows an entry two cycles after its push.
- The written bits (sparse) and the buffers' block/pointer control are design logic, not marked.
- Hardware unchanged; `--sim-only` passes.

## Difficulties and tool problems

- Passed `--sim-only` on the first simulation; the build needed one fix (`x[i] |= y` on an array element is
  unsupported).
- The IDCT cast seemed to have no effect at first: PipelineC reuses its parse cache (`work/<file>.c.parsed`) even
  when the source or a header changed. The flow clears `work/`, so only manual rebuilds are affected.
- The built-in RAMs' generated Verilog has a simulation race (GHDL writes the memory with a blocking assignment in one
  `always` block and loads the read register in another, so Verilator returns the new value on a same-address read
  and write; synthesis, the old). It can't show here: a block is written only while it isn't complete, and only
  complete blocks are read. jpeg-output, which reads every cycle at any address, hit it.
- The generated Verilog is 16,551 lines (an entity per operator), and the flow's `sim.vcd` is 2 GB.
- All recorded in `toolchains/pipelinec/README.md`.

## Recorded results

`bin/compare jpeg-idct2d pipelinec` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | pipelinec | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 3,084 / 418 / 150 / 3,325 / 3,332 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 459,653 / 9,576 | 457,304 / 9,577 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 57.2258 / 16.0492 | 55.2358 / 16.7777 |

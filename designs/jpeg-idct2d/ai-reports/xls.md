# jpeg-idct2d in XLS (DSLX): report

## What I built

`xls/jpeg_idct.x` (the 2-D IDCT) and `xls/idct.x` (the 1-D IDCT, copied from `designs/jpeg-idct/xls`), compiled
by `toolchains/xls/build.sh` with `codegen.flags` (one pipeline stage, no I/O flops, reset `rst_i`) into
`jpeg_idct_xls`, which `adapter.sv` gives `jpeg_idct`'s ports. It is a network of procs joined by channels, XLS's
own means of composition, laid out like the SystemVerilog design:

```
coefficients -> Buffer<16, 4, false, true> -> Idct<16, 11, false> (rows) -> Buffer<32, 2, true, false> (transpose)
             -> Idct<32, 15, true> (columns) -> jpeg_idct: results, with the block's id from its inline FIFO of eight
```

- `Buffer<W, BLOCKS, TRANSPOSE, SPARSE>` is one parametric proc for both buffers: four banks as one state array
  `sN[W][BLOCKS*16][4]`, the IDLE/SETUP/ACTIVE read-out FSM, the registered read loaded only while reading a block,
  and with `SPARSE` a written bit per coefficient (`bool[64][BLOCKS]`) read alongside. The input buffer refuses
  coefficients while full through its receive's predicate, so the channel's ready is `inport_accept_o`.
- The top proc `jpeg_idct` spawns the four procs (channels declared with `#[channel(depth=0)]`) and holds the id
  FIFO in its own state, as the SystemVerilog design inlines it.
- Each proc is one stage with no I/O flops, so each activation is one cycle and a depth-0 channel passes a value
  within the cycle: the network behaves as modules joined by wires. Codegen leaves internal channels' FIFOs to an
  external `xls_fifo_wrapper`, which `adapter.sv` provides (depth 0 with bypass: wires).

## Reuse

`idct.x` is jpeg-idct's `Idct<W, OUT_SHIFT, TRANSPOSED>` proc, minus the two host top procs, spawned twice. One
adaptation (noted in its header): `Sample` became `Sample<W>`, so that the buffer's input channel has one type for
the host's 16-bit coefficients and the row IDCT's 32-bit results (DSLX structs are nominal, so a buffer couldn't
take both otherwise). Its `Coefs<W>` is the buffers' output type as it was.

## Stitching

845 of 3,660 core tokens (SystemVerilog: 691 of 2,705). In XLS a sub-block's interface is its channels, and each
appears four times: as a proc member, a `new` parameter, a field of its `Self { ... }` initializer, and in its
`recv`/`send` (which also carries the predicate and default value). In the parent, a connection is a channel
declared with both ends named (`let (rows_out, rows) = #[channel(depth=0)] chan<...>("rows")`) plus a `spawn`.
Three more costs come from channel semantics: a channel has one receiver, so the image start arrives on a channel
array of five (one per proc; the adapter drives all five from `img_start_i`) and the end of block on two; and a
proc's channels are fixed, so the transpose buffer, which (like the original's) completes a block at its value 63
and doesn't wait for `ready`, still takes `last` and `ready` channels, receives them with a constant-false predicate,
and is passed two declared channels with no sender.

## Deviations from the SystemVerilog design

- **All state resets**, the two buffers' 8,192 bits of memory, the read registers and the IDCTs' data included:
  XLS has no way to leave state unreset. Yosys infers 11,746 flip-flop bits (SystemVerilog 11,666), all but 690 with
  reset and enable (`$sdffe`) where SystemVerilog's are mostly enable-only; the 80 extra bits are the 1-D IDCT's
  (its products and constant multiplicands, as in jpeg-idct). Nothing observable differs here: unwritten
  coefficients read as 0 and a reset clears every valid.
- **The transpose buffer takes every value** (dropping one if full, as the original does; it never fills) rather
  than refusing it: a refused receive stalls the sender's whole activation, so with backpressure every register of
  the row IDCT and the input buffer waited on the transpose buffer's readiness (in Yosys, 347 more flop bits with a
  load enable, the products and pipeline valids, and a further term in every other enable).
- The id FIFO's full test, pointers and image-start flush are the SystemVerilog design's.

## Difficulties and tool problems

- One bug of mine: a `let` rebinding the `complete` bits for their next value shadowed the current value, which the
  FSM's IDLE test then read, starting each read-out a cycle early (two cycles at the output).
- A plain `for` in a parametric proc's `next` crashed the IR converter (no channel operations inside); `unroll_for!`
  works. A top proc's channel array whose elements go both to spawned procs and to its own `next` crashed it too,
  until the top stored the whole array. Both are internal errors, not diagnostics.
- Recorded in `toolchains/xls/README.md`: the external FIFO module (and the reset slot of registers that
  `--materialize_internal_fifos` gives even depth-0 channels), the rule that a cycle-exact proc network must be a
  DAG (readies form combinational loops otherwise), backpressure's load enables, sender-less channels, the channel
  array crash, and that `--ram_configurations` (XLS's external RAMs) can't be used in a one-stage design.
- Only `--sim-only` was run (PASS); the testbench has no seed option.

## Memories and library code

- **RAMs: the language's arrays, no library code.** Each buffer's four banks are one state array
  `sN[W][BLOCKS*16][4]`, written with `update` and read by index into the registered `rd_data`, as the
  SystemVerilog design's arrays are; the SPARSE written bits likewise (`bool[64][BLOCKS]`, read into `rd_written`).
  The buffer's addressing, FSM and block bookkeeping are design logic.
- **The id FIFO is hand-built, inline in the top, and marked library** as SystemVerilog's is: its three state
  fields, their initializers in `new` and its update and head read in `next` (219 tokens; SystemVerilog 166: XLS
  declares, initializes, reads and writes each state element separately). XLS's FIFOs are channels, which can't
  be flushed (an image start empties this one) or read without popping or when empty (its head is every result's
  id), and its stdlib has no FIFO.
- **Aligned already**: the banks' organization, writes, and reads a cycle ahead loaded only while a block is read
  (in SETUP and ACTIVE), the written bits' clearing, and the FIFO's pointers with a wrap bit, full test and flush
  are the SystemVerilog design's; nothing changed.
- **Kept: every memory resets** (8,192 bank bits, the read registers, the FIFO's entries): proc state always resets
  in XLS (`--reset_data_path=false` only affects pipeline registers), and its external RAMs need a second stage
  (Deviations). Not observable here.

## Write enables

Since the recorded results below, the buffers' `complete` and SPARSE `written` flags, which are written every
cycle, are cleared and set with `update(a, !we ++ i, v)`, whose index is out of range (a no-op) when not writing,
rather than `if we { update(a, i, v) } else { a }`, which XLS's optimizer turns into a write every cycle of
`if we { v } else { a[i] }` (in the Verilog, `_last_vld | ____complete[____wr_blk]`): a second read of the array, at
the write address, which hides the write enable from synthesis. The 1-D IDCT (`idct.x`, and jpeg-idct's, its
original) wrote its results in a `match` of updates, which became an AND-OR one-hot select hiding the hold paths;
each result is now written with its own step's condition. The banks and the id FIFO, written with a predicated
state `write`, had no read-back. The generated Verilog now has none, and Sim PASS (both designs); the logic is
otherwise unchanged. The fix came from jpeg-decoder's copy (its `jpeg_core.x` "Write enables").

## Recorded results

`bin/compare jpeg-idct2d xls` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | xls | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 3,679 / 845 / 219 / 3,904 / 4,449 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 481,611 / 9,680 | 457,304 / 9,577 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 51.2852 / 22.7065 | 55.2358 / 16.7777 |

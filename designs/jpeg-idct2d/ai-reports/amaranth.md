# jpeg-idct2d in Amaranth

## What was built

`designs/jpeg-idct2d/amaranth/`: `jpeg_idct2d.py` (the top, `jpeg_idct`, and the block buffer) and `jpeg_idct.py`
(the jpeg-idct design's 1-D IDCT, copied). `build.sh` runs `jpeg_idct2d.py`'s `__main__`, which converts the top
to one `gen/jpeg_idct.v`; no adapter, no build changes.

- `JpegIdct2d` is a `wiring.Component` with flat annotated members for the host's ports, `clk_i`/`rst_i` driving a
  locally defined `sync` domain (as in jpeg-input), converted with `name="jpeg_idct"`.
- `BlockBuffer(width, blocks, transposed=False, sparse=False)`: one component class for both the input buffer (16
  bits, 4 blocks, unwritten values read 0) and the transpose buffer (32 bits, 2 blocks, read by column), as the SV
  reference's parameterized `block_buffer`; its constructor's Python arguments specialize it at elaboration. Its
  interface is built in `__init__`: a `lib.stream` input of a `StructLayout` (data, index), `last`, `out_ready`, and
  an `always_ready` stream output of four values (`ArrayLayout`) and an index. The four banks are `lib.memory`
  `Memory`s with synchronous read ports enabled only while reading (so the read registers hold). The FSM is
  `m.FSM`. Each block's written bits are one 64-bit `Signal` (an `Array` of them), set by OR-ing in a one-hot
  (`w | (1 << idx)`) rather than `bit_select(idx, 1).eq(1)`, so each word keeps one enable, like SV's
  `written[wr_blk][in_idx_i] <= 1` (the UART lesson in ANALYSIS.md).
- An image start empties both buffers and the id FIFO by `ResetInserter(img_start_i)` around their instances: it
  resets exactly their resettable signals (states, pointers, complete and written bits), not memories or the
  `reset_less` read registers, so the buffer needs no flush port.
- The id FIFO is `lib.fifo.SyncFIFO(width=32, depth=8)`: drops pushes when full, its head (`r_data`, an
  asynchronous read of its storage) readable when empty, as the original's.

## Reuse

The 1-D IDCT is `designs/jpeg-idct/amaranth/jpeg_idct.py`'s `JpegIdct(in_width, out_shift, transposed)`, copied
with three changes, noted in its header: no `clk_i`/`rst_i` members and no domain of its own (as a submodule it uses
the parent's `sync` domain; the original made them so it could be its own drop-in top), no `__main__` (which
specialized it into `jpeg_idct_x`/`jpeg_idct_y`), and the markers (its signature is stitching now). The top
instantiates it twice, `JpegIdct(in_width=16, out_shift=11, transposed=False)` and `(32, 15, True)`, and connects
each from a buffer's output stream through a small Python function (`feed`).

## Stitching

742 of 2,804 core tokens (26%; SV 691 of 2,705). It is the `BlockBuffer` signature (the `__init__` building it and
the `elaborate` header), the 1-D IDCT's signature, the five `m.submodules` instantiations, `feed`, and the
connections. Amaranth's `wiring.connect` would connect whole interfaces in one call, but none of the connections
here is between matching interfaces: the producers are the top's flat host ports and the 1-D IDCT's flat
host-shaped ports (`inport_data0_i`..`3_i`), so every field is an `.eq` line, slightly more than SV's named port
lists (`.clk_i, .rst_i` implicit connections have no equivalent cost here, but neither do Amaranth's: the domain is
implicit). A 1-D IDCT designed with a stream input matching the buffer's output would make two of those blocks
one `connect` each. `ResetInserter` saves the flush ports and their connections.

## Deviations from the SV reference

- **Id FIFO**: `SyncFIFO` keeps a level count with its read and write indexes (3 + 3 + 4 bits) where SV's has wrap-bit
  pointers (4 + 4): two more flops, for the library FIFO the spec allows (same cycle behavior). Its writes aren't
  stopped by a reset or the `ResetInserter` (memory writes aren't reset), so `w_en` is masked by `rst_i` and
  `img_start_i` (SV writes none then either).
- **Memories** have initial contents in Amaranth (zeros): no effect on the flops or behavior the host sees.
- Inherited from jpeg-idct: its 1-D IDCT's constant multiplier operands are 12-bit registers where SV's are
  32-bit (Yosys trims SV's constant bits only partly before synthesis: 75 RTL flop bits per instance; 16 flops
  each after synthesis in jpeg-idct). Otherwise the RTL flop structure matches SV's (Yosys `proc; opt`: 11,518
  bits against 11,666; 343 with reset against 326: the FIFO's two bits, and Yosys reading the input buffer's
  zero-for-unwritten mux as a sync reset of 15 operand bits in the row IDCT).

## Memories and library code

- **RAMs (standard library).** Each `BlockBuffer`'s four banks are `lib.memory.Memory`s (Amaranth's memory
  construct), organized as SV's `mem[4][BLOCKS*16]`, one write port each, enabled for the bank of an accepted value,
  and a synchronous, non-transparent read port enabled while a block is read (`~fsm.ongoing("IDLE")`, SV's
  `state != IDLE`): a cycle ahead, holding otherwise. Read data isn't reset, nor are contents, as SV's. Already aligned.
- **FIFO (standard library).** The id FIFO is `lib.fifo.SyncFIFO(width=32, depth=8)` under the image start's
  `ResetInserter`: pushes dropped when full, pops only when non-empty, its head an asynchronous read at the read index
  (shown when empty), as SV's inline FIFO.
- **Library code marked: none.** RAMs and FIFO come from Amaranth's standard library, so there are no `BEGIN-LIBRARY`
  regions; the `SyncFIFO(...)` instantiation is stitching (SV marks its inline FIFO as library). The
  written-coefficient bits and the buffers' addressing and control are design logic, as in SV.
- **Aligned.** `SyncFIFO` writes its storage during the domain's reset (memory writes ignore resets), where SV's
  FIFO writes only outside reset; `w_en` was already masked by `img_start_i` for the same reason and is now also
  masked by `rst_i` (one gate; it was visible only as `outport_id_o` after a reset during which `inport_eob_i` was
  high).
- **Differences kept.** `SyncFIFO`'s structure: a level count beside 3-bit indexes (two more flops than SV's 4-bit
  wrap-bit pointers), the library's choice, with matching cycle behavior. Memories always have initial contents in
  Amaranth (zeros; `init=[]`), which the host can't see.
- **Parameterization.** `BlockBuffer` is one Python-parameterized class (width, block count, transpose, sparse);
  `Memory` takes any shape and `SyncFIFO` a width and depth (a `data.Layout` payload goes through `w_data`/`r_data`
  as bits, as `BlockId` does in jpeg-output), so the library covers both blocks fully.

`bin/compare jpeg-idct2d amaranth --sim-only --no-record`: Sim=PASS (core 2,810 tokens, from 2,804).

## Difficulties and tool problems

This run continued an interrupted attempt whose code was complete; it passed `--sim-only` as found, and the review
against the SV reference (flop, reset and enable bits from the RTL) found nothing to align. Gotchas added to
`toolchains/amaranth/README.md`: `ResetInserter` doesn't stop memory (and so `SyncFIFO`) writes; a register reset
by the domain's reset but not the inserted one needs `reset_less` plus `m.If(ResetSignal())` (used in jpeg-output);
signature members can't be `reset_less`; `build.sh` runs every `*.py`, so a copied component has no `__main__`.

## Recorded results

`bin/compare jpeg-idct2d amaranth` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | amaranth | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 2,810 / 742 / None / 3,069 / 3,189 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 454,889 / 9,560 | 457,304 / 9,577 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 55.3443 / 16.7966 | 55.2358 / 16.7777 |

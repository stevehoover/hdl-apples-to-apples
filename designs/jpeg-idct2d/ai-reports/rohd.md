# jpeg-idct2d in ROHD

## What was built

`designs/jpeg-idct2d/rohd/`: `jpeg_idct.dart` (the top, `jpeg_idct`, the block buffer and a memory helper) and
`lib/idct_1d.dart` (the jpeg-idct design's 1-D IDCT, copied). `main` writes one `gen/jpeg_idct.sv`; no adapter, no
build changes (`build.sh` runs every top-level `*.dart`, so the copy lives in `lib/`, imported as
`package:jpeg_idct2d/idct_1d.dart`).

- `JpegIdct2d` is a `Module` with `definitionName: 'jpeg_idct'` and the host's port names (`addInput`/`addOutput`),
  as in jpeg-input.
- `BlockBuffer(..., blocks:, transposed:, sparse:)`: one `Module` class for both the input buffer (16 bits, 4 blocks,
  unwritten values read 0) and the transpose buffer (32 bits from the data's width, 2 blocks, read by column), as SV's
  parameterized `block_buffer`. Dart closures give the bank/offset/value address functions; the state is a
  `LogicEnum` (emitted as an SV enum); `if (sparse)` in Dart builds the written bits or not.
- Memories: ROHD has none, so `memory()` builds one (see "Memories and library code"). Four banks per buffer, read a
  cycle ahead into registers held while idle.
- The id FIFO is inline in the top, as SV's: wrap-bit pointers, `(wr ^ rd).eq(8)` for full, its storage from
  `memory()`.

## Reuse

The 1-D IDCT is `designs/jpeg-idct/rohd/jpeg_idct.dart`'s `JpegIdct` class, copied unchanged but for the markers (its
constructor and port declarations are now stitching) and dropping its `main` (which specialized it as
`jpeg_idct_x`/`jpeg_idct_y`). The top constructs it twice, `inWidth: 16, outShift: 11` and `inWidth: 32, outShift:
15, transposed: true`, with `definitionName`s `idct_rows`/`idct_cols` (required by its constructor). Its interface is
still the host's flat ports, so `img_end_i` is given `Const(0)` and the four data inputs take the buffer's
`List<Logic>` directly; its outputs are read by name (`rows.output('outport_data_o')`).

## Stitching

840 of 3,325 core tokens (SV: 691 of 2,705), including the banks' `memory()` instantiations. It is the 1-D IDCT's constructor signature and `addInput`/`addOutput`
lines, the same for `BlockBuffer` plus a getter per output (ROHD reads a sub-module's outputs by name, so a reusable
module adds getters), and the top's four constructions with their output reads. Connecting is cheap (signals are
constructor arguments: no separate connection lines), but every port is written several times: a constructor
parameter, `x = addInput('x', x, width: ...)` (ROHD makes ports from the sources a module is given, and each port
needs a string name), and for outputs `addOutput` plus a getter. Interfaces (`PairInterface`) could group the
buffer's ports, but for two instances of one buffer they wouldn't pay off.

## Deviations from the SV reference

- Microarchitecture as SV's. Yosys's word-level flop inference (proc, opt, memory_map) matches SV's per module:
  11,470 bits vs SV's 11,479; the 9-bit difference is SV-only 3-bit copies of read pointers that Yosys's memory pass
  makes for SV's arrays (`res[ptr]`, `ids[id_rd]`), absent where ROHD emits a `case`.
- The written bits are set by rewriting a block's 64-bit word (`w | Const(1, width: 64) << idx`): ROHD can't assign
  one bit at a run-time index (SV: `written[wr_blk][in_idx_i] <= 1`). Same flops, with a word enable.
- The `complete` bits are a list of 1-bit signals, each set and cleared by an `If` on `wrBlk.eq(i)` (likewise).

## Memories and library code

- **RAMs** (the block buffers' four banks, the id FIFO's storage) are hand-built: ROHD has no memory primitive, and
  ROHD-HCL's (not otherwise used here) don't fit: `RegisterFile` resets every entry on reset (SV resets no memory
  contents), and `InferredSram` (an SV array emitted verbatim) does a read or a write per cycle, where the banks are
  written while being read. `memory()` makes a list of registers (not reset) written by a `Case` on the address
  under an enable, and returns a read function. Storage organization, enables and read timing are SV's (four banks
  of `blocks * 16` words; written when a value is accepted; read into registers a cycle ahead while a block is
  read, held otherwise).
- **Marked library** (350 tokens; SV: 166): `memory()` (storage, write, read and its interface), and the inline id
  FIFO (pointers with a wrap bit, full/empty, its storage), as SV's inline FIFO is. The banks' `memory()` calls are
  their instantiation, so stitching; the reads (`banks[k](rdAddr)`) and the addressing are design logic.
- **Aligned**: the RAM read. It was `selectIndex`, which ROHD emits as a `unique case` that Yosys maps to a one-hot
  AND-OR (an address decoder gating every word), not the binary mux tree an SV array's read becomes; on a 64x16 RAM
  that is 7% less area, and the recorded power (below, measured with it) is well under SV's. ROHD has no array-read
  construct (a `LogicArray` can't be indexed by a signal; `Logic[i]` with a signal index selects one bit), so
  `memory()`'s read is now an explicit mux tree on the address bits (`mux(addr[bit], odd, even)`, level by level:
  four lines of Dart), which synthesizes like SV's (64x16: 39,532 vs 39,488 µm², the same `mux4`/`mux2i` cells). Being inside the
  library helper, the choice costs the design code nothing. A wide shift (`words.rswizzle() >>> addr * width`)
  lowers the same way but reads worse. Smaller selections that aren't RAMs (`complete`/`written` by block, the 1-D
  IDCT's result read) still use `selectIndex`.
- **Kept**: the written bits are rewritten whole (ROHD can't assign a bit at a run-time index), as noted above; the
  FIFO is hand-built because ROHD has no standard FIFO and ROHD-HCL's `Fifo` stores in a resetting `RegisterFile`
  and doesn't drop pushes when full. A RAM library is easy to write in ROHD: a Dart function parameterized by
  width and depth (from its arguments), returning a read function to call per read port; as a function rather than
  a `Module`, it's inlined in the generated SV.

## Difficulties and tool notes

None blocking; it passed simulation on the first build. The generated SV is 2,737 lines (each memory word declared
and written in a `case` of 64, 32 or 8 items, each read a tree of `assign`ed muxes), against 278 for the SV
reference.
Gotchas recorded in `toolchains/rohd/README.md`: no memory primitive, no partial assignment, outputs read by name,
`lib/` for shared code, a mux of constants via `cases`.

## Recorded results

`bin/compare jpeg-idct2d rohd` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | rohd | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 3,325 / 840 / 350 / 3,676 / 3,804 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 455,919 / 9,580 | 457,304 / 9,577 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 55.1603 / 14.9871 | 55.2358 / 16.7777 |

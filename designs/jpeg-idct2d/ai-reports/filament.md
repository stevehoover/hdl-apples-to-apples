# jpeg-idct2d in Filament

## What was built

`designs/jpeg-idct2d/filament/`: `jpeg_idct2d.fil` (the top `JpegIdct2d` and its sub-blocks), `lib/jpeg_idct.fil`
(the reused 1-D IDCT) and `adapter.sv` (core_jpeg's names for the clock and reset, which Filament always calls `clk`
and `reset`). No build changes: `build.sh` compiles the one top-level `.fil`, whose import of `lib/jpeg_idct.fil`
resolves relative to it.

- `BlockBuffer[W, B, TRANSPOSE, SPARSE]`: one parameterized component for the input buffer (16-bit, 4 blocks, sparse)
  and the transpose buffer (32-bit, 2 blocks, read by column), as the SV's `block_buffer`: the idle/setup/active
  state, block pointers, a complete flag per block, four banks read a cycle ahead into read registers only while
  reading, and (with `SPARSE`, a compile-time `if`) a written flag per value, cleared at the block's read-out. The
  `TRANSPOSE` address mapping is a compile-time `if` assigning scalar bundles.
- Helpers for what SV writes as operators, declarations and arrays: `DataReg` (an enabled register, not reset),
  `CtlReg` (enabled, cleared by an image start and reset), `Count`, `Decode[K]` (a recursive one-hot decoder) and
  `Ram[W, K]` (a bundle of `DataReg`s, written through `Decode`, read through the 1-D IDCT's `Pick` mux tree).
  Filament has no memories, so `Ram` is the memory: it serves the eight banks and the id FIFO's eight entries.
- The id FIFO is inline in the top, as in the SV: wrap-bit pointers (`Count[4]`), pushes dropped when full, a
  `Ram[32, 3]` whose head shows when empty.

## Reuse

`lib/jpeg_idct.fil` is `designs/jpeg-idct/filament/jpeg_idct.fil` copied, with three changes (stated in its header):
`JpegIdct` is no longer `#[toplevel]`, its unused `img_end_i` port is dropped (it existed only for the host's port
list), and the markers (its header and the two output assignments are stitching). The 2-D top instantiates
`JpegIdct[16, 11, 0]` and `JpegIdct[32, 15, 1]` directly, so the bindings files and the 1-D adapter aren't needed;
the 2-D file also reuses the copy's `Is` and `Pick`.

## Stitching

711 of 6,851 core tokens (SV: 691 of 2,705); without the 1-D IDCT, 478 of 2,861 for the 2-D file (SV `jpeg_idct.sv`:
576 of 1,507), including the two `Ram` instantiations (uses of library code, below). Instantiation is cheap: arguments are positional and an instance's outputs are read as
`inst.port`, so no connecting signals are declared. The costs are the sub-blocks' headers, whose every port carries
an interval (`in_idx: ['G, 'G+1] 6`), and the 1-D IDCT's four data ports, passed element by element
(`blocks.out_data{0}`, ...), since its ports (kept from the jpeg-idct design, where the top's ports can't be
bundles) aren't a bundle. Output-port assignments in a sub-block (`in_accept = accept.out`) are marked stitching.
The core as a whole is 2.5x SV's, as in Filament's other designs: every operator is an instance with a name.

## Timeline types

As in this repo's other Filament designs, state is in `ContPrev` registers typed with no latency, so the types check
widths and structure, not the buffers' timing. But the reused `JpegIdct` types its outputs, and the image start that
resets its output sequencing, at `'G+2` relative to its inputs, so the transpose buffer and column IDCT are
invoked at `'G+2` and the id FIFO, beside the results, at `'G+4`. The image start (needed at `'G`, `'G+2` and
`'G+4`) and the end of block (at `'G` and `'G+4`) are each one wire, but a port has one interval, it can't outlast the
event's delay of 1, and Filament has no cast from one invocation's `'G+2` to a later one's `'G`. So `JpegIdct2d` has
a port per offset (`img_start_rows`, `img_start_cols`, `inport_eob_ids`) and `adapter.sv` connects each to its
input: the adapter does fan-out besides renaming. `inport_id_i` and the outputs are typed at `'G+4`.

## Deviations from the SV reference

None in the 2-D logic: Yosys (`proc; flatten; opt`, memories kept) infers 488 flop bits for the two buffers and the
FIFO pointers, as SV's (input buffer 340, transpose 140, pointers 8), and the memories' 8,448 bits as enabled flops
(`$dffe`), where SV's are memories, mapped to the same flops at synthesis. The written bits get per-bit enables
(`$sdffe`, set or cleared through a hold mux) where SV's `written[wr_blk][in_idx_i] <= 1` infers plain reset flops
with logic; the same bits and function. The whole design's RTL flops are 11,676 bits against SV's 2,706 plus 8,448 in
memories; the 522-bit difference is the reused 1-D IDCT pair (2,740 bits, all reset, as measured by jpeg-idct).

Language-driven: memories are registers with decoders and mux trees (no memory construct); memories and read
registers are `ContPrev[W, 0]`, whose reset to `'x` synthesis drops (RTL simulation sees it; the testbench passes);
the extra ports above.

## Difficulties and tool problems

It compiled and passed `--sim-only` on the first run (build ~1 s; 22,289 lines of Verilog in 100 modules). The
timing typing took the thought: the type error for a long-lived port and the absence of a cross-invocation cast led
to the adapter fan-out. Gotchas (no memories, one input at several offsets, relative imports, scalar bundles) added
to `toolchains/filament/README.md`.

## Memories and library code

- **RAMs (hand-built, marked library).** Filament has no memory construct, and its library (`primitives/`) has no
  memory or FIFO, so `Ram[W, K]` builds one from registers: a `Decode[K]` write decoder, a `DataReg` per word and a
  `Pick[W, K]` read mux tree, read combinationally. `Ram` (its interface included) is the `BEGIN-LIBRARY` region
  (193 tokens); its instantiations (a bank's, in `BlockBuffer`'s loop, and the id FIFO's storage) are stitching. `Decode`,
  `Pick` and `DataReg` aren't marked: they stand in for SV's indexing and enabled-register idiom and are used by
  design logic too (the complete flags, the written bits, the read registers, the 1-D IDCT).
- **Banks: already aligned.** Four `Ram[W, B+4]` per buffer, as SV's `mem[4][BLOCKS * 16]`, with the same write
  enable (`wr` decoded by bank) and addresses, and SV's synchronous read as the unregistered `Ram` read into a
  `DataReg` enabled while reading (state not idle), its address a cycle ahead (`rd_next`). The sparse buffer's
  written bits are design logic, as in SV (held per bank, the same bits).
- **Id FIFO (inline, marked library).** As SV's: wrap-bit pointers, pushes dropped when full, the head shown when
  empty; its pointers, flags and push/pop are a `BEGIN-LIBRARY` region (319 tokens, SV's 166), its `Ram` stitching.
  **Aligned** (hardware): the `Ram` was written on every push, including during an image start; it now isn't, as
  SV's write is in the non-clearing branch. Unobservable in the test (the FIFO's contents at a flush are dead), and
  the sim passes.
- **Kept, language-driven:** no memory primitive (so registers, decoder and mux tree, which synthesis maps to the
  same flops as SV's arrays); every Filament register has a reset, and `ContPrev[W, 0]`'s is to `'x`, which synthesis
  drops but RTL simulation sees, so a reset clobbers memory contents, where SV's survive (comments in the header and
  at `Ram`); a write isn't blocked during reset, as SV's FIFO's is, since Filament code can't read the implicit reset
  (moot: the reset sets the words to `'x`).
- **Parameterization.** Width and depth (a power of 2, `pow2(K)`, with an `assume` hint for the solver) parameterize
  `Ram` easily, so a standard library could provide it; Filament has no type parameters (bit vectors only), so a
  library block carries widths, not types.

`bin/compare jpeg-idct2d filament --sim-only --no-record`: Sim=PASS.

## Recorded results

`bin/compare jpeg-idct2d filament` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | filament | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 6,851 / 711 / 512 / 7,204 / 7,368 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 462,406 / 9,579 | 457,304 / 9,577 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 56.2238 / 18.4448 | 55.2358 / 16.7777 |

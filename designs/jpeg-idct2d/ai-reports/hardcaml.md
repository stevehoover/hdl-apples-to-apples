# jpeg-idct2d in Hardcaml: report

## What I built

`hardcaml/jpeg_idct2d.ml` (`jpeg_idct`, the 2-D IDCT and its subtree) and `hardcaml/idct_1d.ml` (the 1-D IDCT,
copied from `designs/jpeg-idct/hardcaml`), one dune executable that prints one flat Verilog module. The structure is
the SystemVerilog design's:

```
coefficients -> block_buffer (4 blocks, sparse) -> Rows (rows) -> block_buffer (2 blocks, by column) -> Cols (columns)
             -> results, with the block's id from an 8-entry FIFO
```

- `block_buffer` is an OCaml function with labeled arguments, returning a record (`accept`, `valid`, `data` array,
  `idx`). It builds the buffer's logic in place, so it serves as both the input and the transpose buffer. Its block
  count, read direction and sparseness are OCaml values used during elaboration, and its width is its input's.
- Its four banks are `ram_rbw`s, whose registered read has an enable (`read_enable`: reading a block), so the read
  holds otherwise. Control is an `Always` block with a three-state `State_machine` (Idle, Setup, Active).
- The written bits are one `blocks * 64`-bit register, updated as a word: OR a one-hot mask for a write, AND out
  the block's 64 bits for a read-out.
- The id FIFO is inline: an asynchronous-read `memory` of 8 and 4-bit wrap-bit pointers.

## Reuse

`idct_1d.ml` is jpeg-idct's `Make` functor. Its `Config` sets the input width, the output shift and the output
index function. I copied it unchanged, minus the two applications (`X`, `Y`) and the `main` that printed them, and
moved the markers. It's applied twice at the top level, `Rows` (16, 11, `Fn.id`) and `Cols` (32, 15, `rotl p 3`),
and each application's `create` is called with its `I` record. Its interface (the host's ports, `img_end` included)
is unchanged, so the caller ties `img_end` to `gnd` and spreads the buffer's `data` array into `inport_data0..3`.

## Stitching (710 tokens; SystemVerilog 691)

- Marked as stitching: `block_buffer`'s header and its output record type, the `Config` signature, the 1-D IDCT's
  functor header, `I`/`O` and `create` header (in the copy), the two functor applications, and the four calls with
  their arguments.
- There are no declarations of connecting signals. A sub-block's outputs are an OCaml value bound by `let`, and
  later calls read its fields (`blocks.valid`, `x.outport_data`), so the record field accesses do the wiring.
- What costs tokens:
  - The labeled arguments, repeated at each call (`~clock:i.clk ~clear:flush ...`).
  - The two `I` records for the 1-D IDCTs, which repeat ten fields each, because jpeg-idct's interface has four
    scalar data ports rather than an array.
- Core 3,121 tokens (SV 2,705); component 3,361; total 3,437. The 1-D IDCT accounts for most of the difference: its
  Hardcaml core is 200 tokens larger than SV's in jpeg-idct.

## Deviations from the SystemVerilog design

- **No module hierarchy.** The design elaborates to one flat module. Hardcaml's `Scope`/`hierarchical` would keep
  the sub-blocks as Verilog modules but costs code. The SV's hierarchy is flattened by synthesis anyway.
- **Written bits.** Yosys infers the written bits as one 256-bit register with a single enable (write or read-out
  done). The SV's `written[rd_blk] <= 0; written[wr_blk][idx] <= 1` becomes four 64-bit registers without an enable.
  The logic and the reset are the same.
- **Flops.** Yosys counts 11,473 flop bits after memory mapping, against SV's 11,479. Reset flop bits are 402
  against 326. Both differences are inherited from jpeg-idct's Hardcaml 1-D IDCT (2,124 flops against 2,132, and
  110 reset bits against 34 for the pair). Outside the IDCTs, the buffers' and FIFO's control registers match SV's.
- **The FIFO's write** is gated by reset and image start, as in SV (whose write sits in the not-reset branch).

## Difficulties and tool problems

- Precedence: `&:` and `|:` have the same precedence as `<--`, so `x <-- a &: b` is a type error until the
  right-hand side is parenthesized. Recorded in `toolchains/hardcaml/README.md`, with `ram_rbw` and the flat
  composition.
- No other problems: it passed `--sim-only` on the second build. Generated Verilog is 8,374 lines, mostly the
  numbered nets of the 256-way written-bit muxes.

## Memories and library code

- **RAMs (library primitive).** Each `block_buffer`'s four banks are Hardcaml `ram_rbw`s of `blocks * 16` words:
  the `memory` primitive (a Verilog array) with its read data registered under `read_enable`, organized as SV's
  `mem[4][BLOCKS * 16]`, one bank written per accepted value, contents not reset. `read_enable` is "not Idle", so
  the read runs a cycle ahead while a block is read and holds otherwise, as SV's `if (state != IDLE) rd_data <= ...`
  (and the sparse buffer's written bits are read alongside under the same enable). Already aligned; nothing changed.
- **FIFO (hand-built, marked library).** The id FIFO is inline, as in SV: an asynchronous-read `memory` of 8 and
  4-bit pointers with a wrap bit, the write gated by reset and image start, the head readable when empty. It's now a
  `BEGIN-LIBRARY` region (after the stitching, disjoint from it), from `let open Always` to its `compile`, the same
  extent as SV's. The written bits and the buffers' addressing and control are design logic, as in SV.
- **Difference kept: Hardcaml's `Fifo` isn't used.** `Fifo.create ~showahead:true ~capacity:7` matches the push,
  pop and full timing, but its head `q` is a register that its `clear` zeroes (and its RAM holds seven entries, the
  first bypassing into `q`), so after an image start it can't show the stale entry at the read pointer that the
  original does when results leave with the FIFO empty. Tried: the testbench fails on exactly that (4 mismatches,
  `outport_id_o` 0 instead of a stale id). Noted in the FIFO's comment.
- **Parameterization.** Nothing in the way: an OCaml function of depth and data would make the FIFO generic, as
  jpeg-output's `fifo` is, but it's inline here as in SV.

Only markers and comments changed (no hardware); `bin/compare jpeg-idct2d hardcaml --sim-only --no-record`:
Sim=PASS.

## Recorded results

`bin/compare jpeg-idct2d hardcaml` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | hardcaml | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 3,121 / 710 / 220 / 3,361 / 3,437 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 442,411 / 9,573 | 457,304 / 9,577 |
| Logic depth | 34 | 35 |
| Power / tool-gated power (mW) | 53.4924 / 17.4635 | 55.2358 / 16.7777 |

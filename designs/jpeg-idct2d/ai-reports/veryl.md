# jpeg-idct2d in Veryl

## What was built

`designs/jpeg-idct2d/veryl/`: `Veryl.toml` (as jpeg-idct's: no project prefix, `sync_high` reset; and a bundle
target, so the standard library's FIFO is emitted with the design) and two sources, `src/jpeg_idct.veryl` (the top,
`jpeg_idct`, and the block buffer) and `src/idct_1d.veryl` (the jpeg-idct design's 1-D IDCT, copied). `veryl build`
emits one `jpeg_idct.sv`; no adapter, no build changes.

- `jpeg_idct` is the component itself, its ports the host's (Veryl's `clock`/`reset` port types, polarity from
  `Veryl.toml`), as the SV reference.
- `block_buffer #(W, BLOCKS, TRANSPOSE, SPARSE)`: one module with value parameters for both the input buffer (16 bits,
  4 blocks, unwritten values read 0) and the transpose buffer (32 bits, 2 blocks, read by column). Bank/offset/value
  mapping as three Veryl `function`s, the read-out FSM as an `enum State`, the four banks as one
  `signed logic<W> [4, BLOCKS * 16]` array read a cycle ahead under `state != State::Idle` (held otherwise), and the
  written bits in a generate `if SPARSE :sparse { ... } else :dense { ... }`.
- The id FIFO is the standard library's `$std::fifo #(WIDTH: 32, DEPTH: 8, FLAG_FF_OUT: false, DATA_FF_OUT:
  false)` (see "Memories and library code").

## Reuse

`idct_1d` is `designs/jpeg-idct/veryl/src/jpeg_idct_xy.veryl`'s parameterized module, copied unchanged except the
header comment and markers (its interface is now stitching); the host wrappers `jpeg_idct_x`/`jpeg_idct_y` are
dropped. The top instantiates it twice, `idct_1d #(INPUT_WIDTH: 16, OUT_SHIFT: 11)` and `#(INPUT_WIDTH: 32,
OUT_SHIFT: 15, TRANSPOSE: 1)`. Its `signed logic<W> [4]` input takes the buffer's `[4]` output array directly, so no
adaptation was needed.

## Stitching

856 of 2,760 core tokens (SV: 691 of 2,705, its id FIFO inline; 735 of 2,818 with Veryl's inline too). Veryl composes as
SV does: module headers with ANSI-style port lists (`name: input type,`), one `var` per connecting signal (no comma
lists), and named port connections (`name: expr,`, with `name,` for same-named signals like SV's `.clk_i`; `o: _` for
the unused output). There's no wildcard connection, and `veryl fmt` puts each instance parameter and port on its own
line with column padding, so the cost is SV's plus a little: the formatter's layout and the explicit `var` per signal.

## Deviations from the SV reference

None in the microarchitecture but the id FIFO's (see "Memories and library code"). Before that change, Yosys's flop
inference (`proc; flatten; opt; memory -nomap; opt_dff`, by cell type and width) was identical to SV's, as were the
five memories. A Veryl-specific choice:

- The banks' read is a whole-array assignment pattern (`rd_data = '{mem[0][rd_addr], ...}`): the first version's
  `for k in 0..4 { rd_data[k] = mem[k][rd_addr]; }` made yosys-slang infer `rd_data` as a memory (noted in the
  toolchain README).

## Memories and library code

- **RAMs**: the block buffers' four banks are one `signed logic<W> [4, BLOCKS * 16]` array, Veryl's (SV's) memory
  primitive, so there is no library code: as in SV, written under the write enable, read synchronously a cycle ahead
  under `state != State::Idle` (held otherwise), with no reset. The written bits (SPARSE) are the buffer's own
  control, as in SV. (`$std::ram` would give the same memory with more code.)
- **FIFO**: the block-id FIFO, inline in SV (library code there), is now the standard library's `$std::fifo`, an
  instance (stitching), so the design has no library code. It was inline before (wrap-bit pointers, as SV's); the
  standard FIFO's behavior is the same (eight entries, pushes when full dropped, pops when empty ignored, cleared by
  the image start, head read combinationally), so the brief's "use the library" applies. Differences kept, from
  the library:
  - It keeps a word counter beside 3-bit pointers (about two more flops than SV's 4-bit wrap-bit pointers).
  - Its head when empty: after a pop empties it, it shows the id popped (both pointers stay on that slot), and a
    push during the image start is written; SV's shows the slot after the last popped. Not observable in practice:
    the checker reads `outport_id_o` only with a valid result, and a block's id is queued from its end of input to
    its last result (unless ids were dropped when full).
- Cost: core tokens 2,818 to 2,760; stitching 735 to 856 (the instance's full port list, four unused outputs `_`).
  The library's `TYPE`/`WIDTH` and `DEPTH` parameters fit this use directly.

## Difficulties

None: it passed on the first simulation. Only a syntax slip (`for k: u32 in`, a type on the loop variable, which
Veryl rejects with a helpful message). Gotchas added to `toolchains/veryl/README.md`.

## Recorded results

`bin/compare jpeg-idct2d veryl` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | veryl | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 2,760 / 856 / None / 2,897 / 2,963 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 476,058 / 9,579 | 475,801 / 9,577 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 52.8284 / 13.9548 | 52.7377 / 14.0381 |

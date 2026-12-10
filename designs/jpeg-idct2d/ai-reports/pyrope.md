# jpeg-idct2d in Pyrope

## What was built

`designs/jpeg-idct2d/pyrope/jpeg_idct.prp`, one file: `lhd` emits `module jpeg_idct` with the host's ports directly
(`clk_i:Clock`, `rst_i:Reset`), so no adapter and no build changes.

- `pub mod jpeg_idct` is the component, its ports the host's; the id FIFO is inline (eight entries in a register
  array with `ordering="old"`, 4-bit wrap-bit pointers, pushes dropped when full, flushed by the image start, head
  readable when empty), as in the SV.
- `mod block_buffer<D, BLOCKS, TRANSPOSE, SPARSE>`: one generic `mod` for both buffers (S16, 4 blocks, sparse; S32,
  2 blocks, read by column). Bank/offset/value mapping as nested `comb`s whose `if TRANSPOSE` folds at compile time,
  the read-out FSM as `enum State:U2` (numbered, as the SV's 2-bit encoding; Pyrope enums are one-hot by default),
  the four banks as one `reg mem:[4][BLOCKS * 16]D` memory read a cycle ahead into `rd_data` only while reading, and
  the written bits (`reg written:[BLOCKS]U64`, flattened to 256 flops by lhd) under a compile-time `if SPARSE`.

## Reuse

`idct` is `designs/jpeg-idct/pyrope/jpeg_idct.prp`'s generic `mod idct<D, SHIFT, TRANSPOSED>`, copied unchanged
except its markers (its header is now stitching); the `pub mod` host wrappers `jpeg_idct_x`/`jpeg_idct_y` are
dropped and the top calls `idct<D=S16, SHIFT=11, TRANSPOSED=false>` and `idct<D=S32, SHIFT=15, TRANSPOSED=true>`.
Its `[4]D` input takes the buffer's `[4]D` output field directly. It's copied into the same file rather than kept
in its own and imported: `build.sh` compiles each `.prp` separately, and a file holding only a generic `mod` fails
("no synthesizable modules to emit").

## Stitching

426 of 2,520 core tokens (SV: 576 of 2,705, as currently marked). Cheaper than SV's for two reasons: a call returns a
named tuple, so each sub-block is one `const blocks = block_buffer<...>(...)` whose outputs are read as fields
(`blocks.out_valid`) with no connecting-signal declarations; and port types are short (`[4]D`, `U6`). Costs: generic
arguments must be named (`D=S16`), and because the top declares `Clock`/`Reset` inputs, every call passes `clock=clk_i,
reset=rst_i` explicitly (the toolchain README's implicit-forwarding limitation), which is about 40 tokens across the
four calls. The four output-port assignments from `cols` are also stitching.

## Deviations from the SV reference

None in the buffers or FIFO: Yosys infers the same flops there (input buffer 340 bits: 64 read data with enables, 256
written bits, the FSM, pointers and 4 read written-bits; transpose buffer 140; FIFO pointers 8). The design total is
3,022 flop bits against SV's 2,706. All of the difference is in the reused 1-D IDCT pair: 2,534 bits here, the
same as in Pyrope's jpeg-idct measurement, against 2,218 for the SV reference's `idct_1d` pair. In lhd's netlist,
some of the IDCT's register arrays appear as two copies (`m`), and some lose their enables (`y`, an 8-write-port
memory wrapper). The IDCT is reused here as written, without adaptation.

Language-driven details:

- Register arrays are memories that read in program order, so a read after a write in the source sees the new
  value. `rd_data`, the banks and the FIFO declare `ordering="old"` to keep register timing. The first simulation
  failed only on data until `rd_data` had it.
- In the sparse buffer, indexing `rd_data[k]` inside the output loop made lhd emit `rd_data` as a
  `cgen_memory_4rd_4wr_nofwd` instance, whose words Yosys infers without enables (64 `$dff`). Reading it whole first
  (`const data = rd_data`) gives inline registers with enables, as SV.
- Addresses are arithmetic (`rd_blk * 16 + offset(...)`) rather than concatenations, because a `comb` call's result
  can't be a concat lane ("has no declared bit width").

## Difficulties

The design compiled after one fix (the concat above) and passed after the `ordering` fix. lhd's output has
netlist-style names and emits a `for` loop over runtime state as its own module (`__loop0`). Gotchas were added to
`toolchains/pyrope/README.md`.

## Memories and library code

- **RAMs (language primitive).** Each block buffer's four banks are one register array, `reg mem:[4][BLOCKS *
  16]D = nil`, as SV's `mem[4][BLOCKS * 16]`: Pyrope's memory primitive (lhd emits one `cgen_memory_4rd_1wr`
  instance, 4 read ports over the flattened banks). It's written on an accepted value, its contents aren't reset,
  and it's read a cycle ahead into `rd_data` only while a block is read (`if state != State.Idle`), holding
  otherwise, as SV. `ordering="old"` gives the register timing SV has (register arrays otherwise read in program
  order). That's the primitive's use, not library code. The bank mapping, written bits, pointers and read-out FSM
  are design logic, as in SV. Already aligned; the buffers' flops match SV's (Deviations, above).
- **FIFO (hand-built, marked library).** The id FIFO is inline, as SV's: a register array of eight `U32` (not
  reset, `ordering="old"`), 4-bit pointers with a wrap bit, pushes when full dropped, flushed by the image start
  (and reset), head read combinationally even when empty. Pyrope's `std` has no FIFO (only builtins such as
  `std.clog2`), so it's now a `BEGIN-LIBRARY` region from its storage to its pointer updates, after the stitching
  (149 tokens; SV's 166). No stitching changed.
- **Differences kept: none.** Inline, the FIFO has no parameters; as a generic `mod<T, DEPTH>` (as jpeg-output's)
  a library could provide it, for non-tuple element types.

Only markers changed (no hardware). `bin/compare jpeg-idct2d pyrope --sim-only --no-record`: Sim=PASS.

## Recorded results

`bin/compare jpeg-idct2d pyrope` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | pyrope | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 2,520 / 426 / 149 / 2,643 / 2,643 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 455,906 / 9,575 | 457,304 / 9,577 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 56.6674 / 19.0549 | 55.2358 / 16.7777 |

# jpeg-idct2d in MyHDL

## What was built

`designs/jpeg-idct2d/myhdl/`: `jpeg_idct2d.py` (the top and the block buffer) and `jpeg_idct.py` (the jpeg-idct
design's 1-D IDCT, copied). `build.sh` runs both; only `jpeg_idct2d.py` has a `__main__`, which converts the
`jpeg_idct2d` block to one flat `gen/jpeg_idct.v` (`convert(name="jpeg_idct")`). No adapter, no build changes.

- `jpeg_idct2d` is a `@block` whose arguments are the host's ports (`inport_data_i` converted signed, so the 1-D
  IDCT sign-extends it).
- `block_buffer(..., blocks, transposed=False, sparse=False)`: one `@block` for the input buffer (4 blocks, unwritten
  values read 0) and the transpose buffer (2 blocks, read by column), as the SV reference's parameterized
  `block_buffer`. Its width is its signals'; the Python arguments choose the address layouts at elaboration
  (`ConcatSignal`s and shadow slices), so the generators are the same for both. The FSM is a MyHDL `enum`.
- The four banks are an inner `@block bank(k)` closing over the buffer's signals, replicated by
  `[bank(k) for k in range(4)]`: MyHDL's way of writing a generate loop (generators can't be built in a plain
  Python loop). Each has a list-of-signals memory (Yosys infers four RAMs), written by its bank select and read
  (registered) only while a block is being read. With `sparse`, the bank also reads its value's written bit and
  zeroes its output.
- The written bits are a 64-bit signal per block, each updated by another inner block (`written_word(b)`) as one
  word (`bits | (1 << in_idx)`, cleared at the block's read-out or a flush); the banks index their concatenation.
- The id FIFO is inline in the top, as in SV: eight entries, wrap-bit pointers, pushes dropped when full.

## Reuse

The 1-D IDCT is `designs/jpeg-idct/myhdl/jpeg_idct.py`'s `jpeg_idct` block, instantiated for rows
(`out_shift=11, transposed=False`) and columns (`15, True`), its data inputs the buffers' four output signals
(`*row_data`). The copy differs only in its header comment, no `__main__` and the markers; nothing in its logic or
interface needed adapting, since a MyHDL block is generic in its signals' widths and the host wrappers were only
the `__main__`'s two conversions.

## Stitching

702 of 3,199 core tokens (22%; SV 691 of 2,705). 401 are in `jpeg_idct2d.py`: the buffer's header and `return`,
the top's connecting signals (the four-signal row and column lists), the four instantiations, and the transpose
buffer's `in_last` (a one-line `@always_comb`, since MyHDL can't pass an expression as a port; SV writes it in the
port list). 301 are in the copied 1-D IDCT: its 15-argument header and docstring, plus its own sub-blocks
(`multiplier`, `butterfly`: headers, `return`s and instantiations), which jpeg-idct didn't mark. Ports are positional
argument lists, so connections cost one name each, about as much as SV's `.a(b)` minus the port names; every block
also ends in a `return` listing its generators and instances, counted as stitching for sub-blocks. The inner bank
and written-word blocks are counted as core: they have no ports, and play the part of SV's arrays and `foreach`.

## Deviations from the SV reference

- Inherited from MyHDL jpeg-idct: constant multiplier operands are 12-bit registers (SV's are 32-bit), each
  multiplier is its own two-register sub-block, and its result registers are a list Yosys turns into flops, where
  SV's `res` is an 8-write-port memory. Otherwise the RTL flop structure (Yosys `proc; flatten; opt; memory
  -nomap`) matches SV's: the same RAM bits, read registers held while not reading, 256 reset written bits and the
  same control registers; Yosys merges the banks' read registers into their RAMs here (SV's 2-D bank array keeps
  them as flops).
- Yosys splits the written-bit words into per-bit enables (`bits | (1 << in_idx)` recognized as set-one-bit); SV's
  `written[wr_blk][in_idx_i] <= 1` gives the same bits without an extracted enable. Same logic either way.

## Difficulties and tool problems

Passed `--sim-only` at the first run after one conversion fix: a `ConcatSignal` nested inside another converted
as a constant (the bank's written-bit index), with only a "not driven" warning; flattening the parts fixed it.
Added to `toolchains/myhdl/README.md`: that, inner blocks as generate loops, Python constants as block inputs,
and docstrings counting as code.

## Memories and library code

- **RAMs (language primitive).** Each of a `block_buffer`'s four banks is a list of `blocks * 16` signals (MyHDL's
  memory, a Verilog array), in its inner `bank(k)` block: written when its bank is selected, and read a cycle ahead
  into a register only while a block is read (`reading`: state not IDLE), holding otherwise, as SV's
  `if (state != IDLE) rd_data <= ...`; the sparse buffer's written bits are read alongside under the same enable.
  Contents aren't reset (`@always`). No library code; the addressing, written bits and control are design logic.
  Already aligned; nothing changed.
- **Difference kept (language).** SV's banks are one 2-D array `mem[4][BLOCKS * 16]`; MyHDL converts only 1-D lists
  of signals, so they are four lists, one per inner block. Same storage; Yosys merges each bank's read register into
  its RAM here, where SV's 2-D array keeps them as flops (see Deviations).
- **FIFO (hand-built, marked library).** The id FIFO is inline, as in SV: eight list-of-signals entries, 4-bit
  pointers with a wrap bit, the write gated by reset and image start in an `@always` generator (so the entries
  aren't reset), the head readable when empty. It's now a `BEGIN-LIBRARY` region, from its declarations to its
  generator, the same extent as SV's (library 201 tokens, SV 166; stitching unchanged). MyHDL has no component
  library, so there's no FIFO to use instead.
- **Parameterization.** Nothing in the way: as a `@block` it would be generic in width (its signals') and depth
  (a Python argument), as jpeg-output's `fifo` is; it's inline here as in SV.

Only markers changed (no hardware); `bin/compare jpeg-idct2d myhdl --sim-only --no-record`: Sim=PASS.

## Recorded results

`bin/compare jpeg-idct2d myhdl` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | myhdl | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 3,199 / 702 / 201 / 3,363 / 3,500 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 452,891 / 9,579 | 457,304 / 9,577 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 58.5696 / 16.2548 | 55.2358 / 16.7777 |

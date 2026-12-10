# jpeg-decoder in MyHDL

## What was built

`designs/jpeg-decoder/myhdl/`: the whole decoder, `jpeg_core`, converted by `jpeg_core.py`'s `__main__` to one
flat `gen/jpeg_core.v` (MyHDL always flattens; 2,398 lines). No adapter, no build changes (`build.sh` runs every
`.py`; only `jpeg_core.py` has a `__main__`). Seven Python files of `@block` functions:

- `jpeg_core.py`: the `jpeg_core` block, whose arguments are the host's ports (widths from the signals `__main__`
  converts it with). It declares the connecting signals and instantiates the six stages, positionally: pure
  stitching.
- `jpeg_huffman.py` (new): `bit_buffer` (jpeg_bitbuffer), `jpeg_dht` (the standard tables), `mcu_proc`
  (jpeg_mcu_proc), which instantiates `mcu_id` (jpeg_mcu_id), as SV does. The state is a MyHDL `enum` (binary, in
  order: SV's encoding); kinds and modes are jpeg-output's integer constants, imported.
- `jpeg_dqt.py` (new): `jpeg_dqt`, the tables in a list-of-signals RAM and the two-stage dequantize/de-zig-zag
  pipeline; the zig-zag order is a Python comprehension, used as a tuple ROM.
- `jpeg_input.py`, `jpeg_idct2d.py` + `jpeg_idct.py`, `jpeg_output.py`: the jpeg-input, jpeg-idct2d and jpeg-output
  designs' blocks, copied.

Control registers are in `@always_seq` generators (which reset everything they drive, here with an
`if img_start:` branch for image starts); data registers are in `@always` generators, so they aren't reset. The bit
buffer has one `@always` with an explicit `if rst or flush:`, as SV, so neither writes its RAM.

## Reuse

The four copied files differ only in their header comment, their `__main__` (and its imports) removed, and markers: as
sub-blocks, `jpeg_input`'s, `jpeg_idct2d`'s and `jpeg_output`'s headers and closing `return`s are stitching inside
the core, as are jpeg_input's and jpeg_output's output-wiring generators, as in the SV reference. `jpeg_idct.py` is
unchanged (already a sub-block in jpeg-idct2d). No logic changed and nothing needed adapting: a MyHDL block is
generic in its signals' widths, the constant accepts are Python `True`s, and the signed IDCT input is the dequantizer's
output signal, declared signed in the top.

## Huffman tables

Generated at elaboration from T.81 Annex K's BITS and HUFFVAL, with the SV's compact listing (`bytes.fromhex`
strings; the AC tables' 16-bit codes' symbols are every other run/size symbol in order). `codes()`, a 9-line Python
generator, applies Annex C's code assignment, and `ENTRIES` packs every table's codes into constants
{table, length, code, symbol}. The lookup is one `@always_comb` loop over the 348 entries comparing the table and the
input's leading bits with each, which MyHDL converts to a Verilog `for` loop around a `case` (MyHDL's tuple ROM). A
tuple converts only as a whole right-hand side, so each entry is copied into a local `intbv` first. Checked
exhaustively against the SV `jpeg_dht` (all 4 x 65,536 inputs, a scratch Verilator bench comparing registered
widths and symbols: 0 mismatches; one changed symbol gave 512), scratch since deleted.

## Stitching

2,678 of 11,346 core tokens (24%; SV 3,873 of 11,975, 32%). The top is 790 (SV 1,216): six instantiations with
positional argument lists, so each connection is one name rather than `.port(signal)`, and the declarations of the
signals between them (`bit()`/`bits(n)` helpers). It pays for clock and reset on every stage, and for a declared
signal for every connection, even unused outputs (jpeg_input's DHT stream). The new blocks' stitching is 372 tokens
(SV 956): their headers are argument names only, since widths come from the signals they're called with, so port
declarations cost little (their descriptions are comments); plus each block's `return` listing its generators and
sub-blocks, mcu_proc's instantiation of mcu_id, and a one-line `@always_comb` for its `end_of_block` input (MyHDL
can't pass an expression as a port). The reused files keep their own (1,516).

## Memories and library code

- **Bit buffer**: a list of eight byte signals (MyHDL's memory, a Verilog array), written at the write pointer in
  the explicit-reset generator's non-reset branch, and read asynchronously at five addresses (`% 8`) in a loop
  that builds the 40-bit window (shifts, not part-selects, which MyHDL can't emit with a loop variable).
- **DQT tables**: a list of 256 byte signals, written by the DQT stream and read registered into `entry1` when a
  coefficient comes, SV's `dqt` and `entry1` exactly. DC predictions: a list of three, cleared at an image start.
  The zig-zag order: a tuple of ints, converted to a `case` ROM (Yosys infers a 64 x 6 ROM, as for SV).
- **Library code**: none new. Reused: jpeg-idct2d's id FIFO and jpeg-output's `fifo` (487 tokens; SV 398). MyHDL
  has no component library.

## Deviations from the SV reference

The new blocks follow SV's microarchitecture register for register: Yosys (`read_slang --no-implicit-memories;
proc; flatten; opt; memory -nomap`) gives the same flops for the bit buffer (20 reset, 64 not), Dht (1 reset, 13
not), mcu_proc with mcu_id (130 reset, 61 not) and Dqt (12 reset, 2,160 not) as for SV's modules. Specifics:

- **Huffman lookup**: one loop over all four tables' codes, each entry carrying its table number, where SV has four
  table instances and a mux by table. The function is the same (the registered width and symbol for every table and
  input). A list of the four instances' outputs indexed in a generator would convert to one array written from four
  `always` blocks. Yosys sees the lookup's no-match zero as a synchronous-clear pattern on the 13 result flops
  (`$sdffce`; no reset involved).
- **Bit count**: `count + added - removed`, with `added` and `removed` (SV's `push ? 8 : 0`, `pop ? pop : 0`) as
  `@always_comb` signals: a conditional expression inside an operation crashes conversion.
- Inherited from the reused MyHDL designs, unchanged here: jpeg-input resets its segment length and index and the
  scan data byte (30 bits SV doesn't reset), and jpeg-idct2d registers its constant multiplier operands (120 bits
  that SV's don't need). The design's RTL flop total is 47,605 bits (SV 47,725).

## Difficulties and tool problems

Passed `--sim-only` at the first run (143,877 cycles). Conversion problems met on the way, each found in a small
scratch conversion and added to `toolchains/myhdl/README.md`: a tuple of ints indexed inside an expression is
emitted verbatim (an undeclared `W[i]`); a signal defined after the generator that uses it converts as a garbled
constant with no error; a list of sub-block outputs indexed in a generator becomes a multiply-driven array; and
`table` (a Verilog keyword, the lookup's table-select port at first) is only safe inside a sub-block, whose names
get a prefix. MyHDL's `@always_comb` can't read a signal it drives, so chained combinational values (the bit
buffer's push, pop and amounts; mcu_id's sums and ends) take a generator each. The 348-iteration lookup loop makes
the generated Verilog compact but slow to simulate in the scratch bench (about 35 s for 262,144 cycles).

## Recorded results

`bin/compare jpeg-decoder myhdl` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | myhdl | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 11,346 / 2,678 / 487 / 11,723 / 11,849 | 11,975 / 3,873 / 398 / 12,123 / 12,123 |
| sky130 area (µm²) / flops | 1,248,521 / 30,138 | 1,262,318 / 30,116 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 168.7552 / 34.8196 | 174.978 / 47.338 |

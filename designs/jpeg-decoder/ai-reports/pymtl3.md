# jpeg-decoder in PyMTL3

## What was built

`designs/jpeg-decoder/pymtl3/` holds the whole decoder. `jpeg_core.py`'s `__main__` translates `JpegCore` and its
whole hierarchy into one `JpegCore_noparam__pickled.v`, and `adapter.sv` gives it the name `jpeg_core` and the ports
`clk_i`/`rst_i` (PyMTL3 always names them `clk`/`reset`), as in the reused designs. `build.sh` is unchanged: the
other `.py` files have no `__main__`, so running them only imports them.

- `jpeg_core.py`: `JpegCore` instantiates the seven stages and connects them: pure stitching.
- `jpeg_huffman.py` (new):
  - `BitBuffer` (jpeg_bitbuffer), `Dht` with four `HuffmanTable(bits, huffval)` instances (jpeg_dht), and
    `McuProc`, which instantiates `McuId` (jpeg_mcu_proc, jpeg_mcu_id).
  - The links between them and to the dequantizer are three PyMTL3 `Interface`s: `BitsIfc`, `LookupIfc` and
    `CoeffIfc`. Each takes its direction as a `construct()` parameter (`producer=True` swaps `OutPort`/`InPort`), so
    one class serves both ends, and each link is one `//=`.
- `jpeg_dqt.py` (new): `Dqt` (jpeg_dqt). The tables are a list of byte wires (a memory, written in `@update_ff`,
  read into `entry1`), followed by the two-stage dequantize and de-zig-zag pipeline.
- `jpeg_input.py`, `jpeg_idct2d.py` + `jpeg_idct.py`, `jpeg_output.py`: copies of the jpeg-input, jpeg-idct2d and
  jpeg-output components.

The hierarchy is the SV reference's, as Python classes. The new blocks share one file because they share their
interfaces.

Sim PASS on the first complete build (`bin/compare jpeg-decoder pymtl3 --sim-only`: 5 images, 7,296 pixels, 46
streams, 143,877 cycles).

## Reuse

The four copied files differ from their designs only in header notes and markers:
- no `__main__`, and so no translation-pass imports;
- as sub-blocks, the class headers and port declarations of `JpegInput`, `JpegIdct2d` and `JpegOutput` move into the
  core as stitching. So do the output wiring of `JpegInput` (`dqt_cfg_data_o //= in_byte`, ...) and `JpegOutput`
  (`outport_width_o //= img_width_i`), as in the SV reference;
- `jpeg_idct.py` was already the sub-block copy from jpeg-idct2d.

No logic changed. The new blocks import jpeg-output's `BlockId` bitstruct (kind, y, x) for block ids, so `McuId`,
`McuProc` and `Dqt` read `id.kind`. `JpegIdct2d`'s id ports are plain 32 bits (the host's), and `//=` won't join a
bitstruct to `Bits32` ("Bitwidth mismatch"). So the top connects the IDCT's id ports through two lambda connections
(`idct.inport_id_i //= lambda: s.dqt.out_id_o`), each translated to a one-line `always_comb`.

## Huffman tables

The tables are generated at elaboration from T.81 Annex K's BITS and HUFFVAL, with the SV's compact listing: the AC
tables' HUFFVAL leaves out the 16-bit codes' symbols. `TABLES` lists them with `bytes.fromhex` strings.
`huffman_codes()` is an 8-line Python function. It applies Annex C's code assignment and appends the unlisted
run/size symbols. `HuffmanTable(bits, huffval)` is one component, specialized per table (translation emits four
modules). As in SV, a lookup compares the 16 input bits with every code and takes the match.

One language limit applies. Update blocks take Python constants (ints, `Bits`) but not lists of them: translation
crashes on a list free variable. So each table is a list of wires tied to constants, a `Code` bitstruct each
(mask, left-aligned code, width, symbol, via `w //= Code(...)`), and the lookup's `for` loop reads them. Yosys folds
them to constants. The zig-zag order in `Dqt` uses the same idiom: a Python comprehension, tied to 64 wires.

I checked the tables exhaustively against the original's generated `jpeg_dht_std_*` case statements in a scratch
Python script, since deleted. It parsed the original's codes and compared the lookups of all 4 x 65,536 inputs, with 0
mismatches.

## Stitching

Stitching is 3,059 of 12,905 core tokens (24%). SV's is 3,873 of 11,975 (32%).

- **Top: 644 tokens, against SV's `jpeg_core` 1,216.**
  - The seven instantiations each take one line (`s.dqt = dqt = Dqt()`; the local alias shortens the connections).
  - The three links between new blocks are one `//=` each.
  - The top's ports that share names with the input's and output stages' are connected by two loops over names
    (`connect(getattr(inp, name), getattr(s, name))`).
  - The stage-wide inputs (`img_start`, `img_end`, `img_mode`, `img_width`) are connected by loops over the stages
    that take them.
  - The rest is one `//=` per reused port.
  - Compared with SV: there is nothing for clocks and resets, which are implicit, and no connecting wires are
    declared, since sub-component ports are referenced directly.
- **The new blocks' stitching (702 tokens) is mostly their interfaces:**
  - the three `Interface` classes;
  - each component's class header and ports;
  - `McuId`'s instantiation in `McuProc`;
  - the four `HuffmanTable` instances in `Dht`, a list comprehension.
- **The new blocks overall:** 4,117 core tokens, against SV's 4,156 for the bit buffer, DHT, MCU id, MCU proc and
  DQT.

## Memories and library code

- **DQT tables:** a list of 256 byte wires, written in `@update_ff` and read into `entry1` when a coefficient comes.
  That is SV's `dqt[256]` and its registered read. yosys-slang infers a memory from it, as from SV's array.
- **Bit buffer:** eight byte wires, written at the write pointer and read combinationally at five addresses. This is
  SV's `ram[8]`, and also a memory in both.
- **Reused:** jpeg-idct2d's block buffers (the stdlib's `RegisterFile`) and id FIFO, and jpeg-output's RAMs
  (`RegisterFile`) and `Fifo`, unchanged. Their library code (452 tokens) is the inline id FIFO and `Fifo`, which
  were already marked. The stdlib queues can't be flushed by an image start.
- **The new blocks have no library code.**

## Deviations from the SV reference

The new blocks follow SV's microarchitecture register for register. Yosys (the flow's `read_slang; proc; flatten;
opt`) gives the same flops for the bit buffer, Dht, McuProc/McuId and Dqt as for SV's modules: the same widths,
enables, and which flops are reset.

- **Whole design:** 2,239 RTL flop bits against SV's 3,635, with 809 reset bits in both. The difference, 1,396 bits,
  is exactly jpeg-idct2d's: its 1-D IDCT's register lists are inferred as memories (see its report). That is
  inherited, and the copies change only what composition requires.
- **DC predictors:** these are three wires (`dc_y`, `dc_cb`, `dc_cr`) with an explicit select, not a list indexed by
  the block kind as SV's `dc_pred[3]` is. A list written in `@update_ff` is inferred as a memory, even with a
  per-entry `for` loop at constant indexes; it then has extra write ports for the image-start clear. SV clears its
  array with one whole-array assignment, which yosys-slang keeps as flops. With three wires, the flops are SV's three
  16-bit registers with reset and enable.
- **Names:** SystemVerilog keywords are rejected as signal and instance names. So `LookupIfc`'s table select is
  `sel` (not `table`), Dqt's is `table_sel`, and the top's stages are `s.inp`/`s.out` (not `input`/`output`).
- **Signed arithmetic:** EXTEND's shifts and subtractions are unsigned `Bits` arithmetic. `16 - size` is widened to
  5 bits before it's zero-extended into a shift amount, since PyMTL3 shift amounts take the operand's width.

## Difficulties and tool problems

No functional bugs: the simulation passed as soon as it translated. Getting it to translate took a few rounds of
gotchas, all now in `toolchains/pymtl3/README.md`:
- lists of constants and `range(len(...))` aren't translatable in update blocks;
- SystemVerilog keywords (`table`, `input`, `output`) are rejected as signal and instance names;
- a lambda connection must name signals through `s.`, not a local alias ("Component s.dqt is not a sub-component of
  s");
- bitstruct-to-`Bits` connections need a lambda;
- a list's constant-index writes still infer a memory.

## Recorded results

`bin/compare jpeg-decoder pymtl3` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | pymtl3 | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 12,905 / 3,059 / 452 / 13,424 / 13,631 | 11,975 / 3,873 / 398 / 12,123 / 12,123 |
| sky130 area (µm²) / flops | 1,264,918 / 30,118 | 1,262,318 / 30,116 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 179.5256 / 35.8445 | 174.978 / 47.338 |

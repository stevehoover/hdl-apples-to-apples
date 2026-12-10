# jpeg-decoder in DFHDL

## What was built

`designs/jpeg-decoder/dfhdl/`: the whole decoder, `jpeg_core`, as RT designs in nine Scala files (DFHDL 0.23.3),
built by the unchanged `toolchains/dfhdl/build.sh` (one `//> using mainClass JpegCore`); DFHDL emits one `.sv` per
design plus `jpeg_core_defs.svh` (enums, the `BlockId` struct). No adapter.

- `JpegCore.scala` (new): the top, named `jpeg_core` by `@hw.annotation.setName`, clock and reset `clk_i`/`rst_i`
  by `@timing` annotations (the sub-designs inherit them), with the host's ports; it holds the `//> using`
  directives. Its core is all stitching: seven instantiations and port-by-port `<>` connections, a child's ports
  referenced directly (`mcu.inport_pop_o`), so there are no connecting signals.
- New, one RT design per SV module: `JpegBitBuffer`, `JpegDht` (with the Scala-side `HuffmanTable` generator),
  `JpegMcuProc` and its child `McuId` (one file, as SV's pair), `JpegDqt`. The decoder state is an `Encoded` enum
  (`McuState`, SV's order), block ids are jpeg-output's `BlockId` struct (`kind: BlockKind`, `y`, `x`) through the
  new stages, flattened with `.bits` only into the reused IDCT's `Bits(32)` port; coefficients are `UInt(16)`
  (modulo arithmetic as SV's), viewed `.bits.sint` at the IDCT. Image-start clears are explicit `if (img_start_i)`
  branches in the reset domain (SV's `rst_i || img_start_i`).
- Copied: `JpegInput.scala` (jpeg-input), `JpegIdct2d.scala` and `JpegIdct.scala` (jpeg-idct2d), `JpegOutput.scala`
  (jpeg-output).

`Sim=PASS` (143,877 cycles) on the first build that compiled (two compiles: one shift-width error).

## Reuse

No logic changed. Changes for composition (each file's header says which):

- **Directives and names**: scala-cli compiles the directory as one package, so the `//> using` lines are only in
  `JpegCore.scala`, and top-level names had to be unique: jpeg-output's `Mode` enum, identical to jpeg-input's, is
  dropped (shared), and jpeg-output's block `Kind` is renamed `BlockKind` (jpeg-input's `Kind` is a segment's).
- **Markers**: as in the SV reference, the reused designs' annotations, class headers and port declarations, and
  their outputs' wiring (jpeg-input's four `dqt_cfg_*`/`dht_cfg_*` and final nine, jpeg-output's two), move into
  the core as stitching; jpeg-idct2d's are likewise. `JpegIdct.scala` is jpeg-idct2d's copy (header note only).
- The reused designs keep their `setName` (`jpeg_input`, `jpeg_idct`, `jpeg_output`) and `@timing` annotations,
  which are harmless on children.

## Huffman tables

Generated at elaboration in Scala from T.81 Annex K's BITS and HUFFVAL, with the SV's compact listing (the AC
tables' 16-bit codes' symbols left out, appended as every other run/size symbol in increasing order). `HuffmanTable`
is a plain Scala class: `bits.scanLeft(0)((code, n) => (code + n) * 2)` gives each length's first code, a `for`
comprehension the (length, code) pairs, zipped with the symbols. `JpegDht` then loops over the four tables at
elaboration, each driving one element of a `width`/`value` wire vector: a default of 0, then per code
`if (lookup_input_i(15, 16 - len).uint == code)` assigns its length and symbol (an `always_comb` like SV's
`foreach`). That needs no per-table module: SV's `jpeg_dht_table` exists because SV computes tables with constant
functions over module parameters; here Scala computes them, so one design and no table stitching. Checked
exhaustively against the original's `jpeg_dht_std_{y,cx}_{dc,ac}` (4 x 65,536 inputs, registered width and symbol
compared, in a scratch Verilator bench on the generated `JpegDht.sv`): 0 mismatches; with tables swapped, 180,220.
Scratch deleted.

## Stitching

3,454 of 11,888 core tokens (29%; SV 3,873 of 11,975, 32%). The top is 879 (SV 1,216): no signal declarations,
since connections go child port to child port, but each is a line (`dqt.cfg_valid_i <> input.dqt_cfg_valid_o`);
DFHDL has no connect-by-name, and the reused designs' flat ports leave nothing to bundle. The new designs' stitching
is 770 (SV 956): their port declarations (one `val` per port or group, about SV's port lists) and `McuId`'s
instantiation; there are no table instances. The reused designs' stitching (jpeg-idct2d's two block buffers and two
IDCTs, jpeg-output's buffers and FIFO, their port lists) is their reports'. New-block core overall: 4,036 tokens
(SV 4,156), the `noReset` domain declarations included.

## Memories and library code

No new library code (the reused jpeg-idct2d id FIFO and jpeg-output `IdFifo` keep their `BEGIN-LIBRARY` marks).
Memories are register vectors, with SV's timing:

- **DQT tables**: `Bits(8) X 256 <> VAR.REG`, written from the configuration stream, read into `entry1` when a
  coefficient arrives (synchronous read with enable), in a region of a domain without the reset.
- **Bit buffer**: `Bits(8) X 8 <> VAR.REG` in the reset domain without `init`: as the toolchain README notes, that
  holds it during a reset, exactly SV's write in the reset's `else`; read combinationally at five addresses into a
  40-bit window (a tuple `.toBits`).
- **Zig-zag order**: a `UInt[6] X 64 <> CONST` from a Scala `Vector` computed by a `for` comprehension (emitted as a
  `localparam` array), where SV uses a constant function.
- `dc_pred` is `UInt(16) X 3`, indexed by the 2-bit block kind (as SV's `[3]`).

## Deviations from the SV reference

None. Yosys's flops per module (`read_slang --keep-hierarchy --no-implicit-memories; proc; opt`) match SV's exactly
for every new design: bit buffer 84 (20 reset, 84 enable), Huffman lookup 14 (1, 13), Huffman decoding 121 (60, 120),
block ids 70 (70, 70), dequantizer 2,178 (12, 2,174). Whole design 47,579 vs SV 47,731; the differences are all in the
reused, unchanged designs (each 1-D IDCT 76 bits fewer, the block buffers 10 fewer enables). Yosys reports
six more reset bits in jpeg_input: its `index` register's constant-0 load (`if (phase == LengthHigh)`) inferred as a
synchronous clear, not a real reset. Data registers (lookup result, code, coefficient, DC predictions, DQT stages and
outputs, DQT RAM) are written from regions of a related domain without the reset, the toolchain's idiom; control
state (states, pointers, valids, counts) is reset.

## Difficulties and tool problems

Few. One compile error (a shift amount must be exactly `clog2` of the shifted width), then a PASS. Noted in the
toolchain README: one set of `//> using` directives and unique top-level names across files; shift-amount widths;
`d"8'$symbol".bits` for a `Bits` constant from a Scala `Int`, and constant vectors from Scala collections; instances
named `input`/`output` emitted as `input_0`/`output_0`. Every parameterless design class gets its own `main`
(harmless; `mainClass` picks the top). A build is ~90 s in the flow (Scala compile of nine files plus elaboration).

## Recorded results

`bin/compare jpeg-decoder dfhdl` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | dfhdl | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 11,888 / 3,454 / 437 / 12,173 / 12,173 | 11,975 / 3,873 / 398 / 12,123 / 12,123 |
| sky130 area (µm²) / flops | 1,305,269 / 30,114 | 1,262,318 / 30,116 |
| Logic depth | 34 | 35 |
| Power / tool-gated power (mW) | 153.3626 / 24.0178 | 174.978 / 47.338 |

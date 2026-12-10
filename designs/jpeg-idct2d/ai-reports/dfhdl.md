# jpeg-idct2d in DFHDL

## What was built

`designs/jpeg-idct2d/dfhdl/`: `JpegIdct2d.scala` (the top, `jpeg_idct`, and the block buffer) and `JpegIdct.scala`
(the jpeg-idct design's 1-D IDCT, copied). `toolchains/dfhdl/build.sh` unchanged; no adapter. DFHDL emits
`jpeg_idct.sv`, `BlockBuffer.sv` (`BlockBuffer_0`, `_1`), `JpegIdct.sv` (`JpegIdct_0`, `_1`) and a
`jpeg_idct_defs.svh` (the buffer's state enum).

- `JpegIdct2d` is an RT design named `jpeg_idct` by `@hw.annotation.setName`, its ports its own vals, clock and reset
  named `clk_i`/`rst_i` by `@timing` annotations (as jpeg-input). The children inherit the domain.
- `BlockBuffer(w, blocks, transposed, sparse)`: one RT design with Scala generator parameters for both the input
  buffer (16 bits, 4 blocks, unwritten values read 0) and the transpose buffer (32 bits, 2 blocks, read by column),
  as SV's `block_buffer`. Four banks are one register vector of vectors written at a run-time index; the read
  registers load only while reading. Bank, offset and read-order helpers are Scala function values and a `def` over a
  Scala `Int` (inlined; a `def` with a hardware argument would become a module per call). The written bits are under
  a Scala `if (sparse)`.
- The id FIFO is inline in the top, as in SV (DFHDL has no FIFO library): an 8-entry register vector and wrap-bit
  pointers.
- Reset: control state only. The banks and read registers are written from a region of a related domain without
  the reset (`@timing.related(this, includeReset = false)`, the toolchain's established idiom); the FIFO's entries
  are in the reset domain without `init`, so they're held during reset, exactly as SV's (written in the `else` of
  `rst_i || img_start_i`). An image start is an explicit `if (flush)` branch, as SV's `rst_i || flush_i`.

## Reuse

`designs/jpeg-idct/dfhdl/JpegIdct.scala`'s `JpegIdct(inWidth, outShift, transposed)` (design parameters,
`<> CONST`) is copied unchanged apart from the markers (its port vals are now stitching), dropping the
`jpeg_idct_x`/`jpeg_idct_y` subclasses, their `Main` and the `//> using` directives (kept once, in
`JpegIdct2d.scala`). The top instantiates it as `JpegIdct(inWidth = 16, outShift = 11, transposed = false)` and
`(32, 15, true)`; DFHDL emits two modules, each keeping the SV parameters and checking `transposed` with a `$fatal`.

## Stitching

700 of 2,862 core tokens (SV: 691 of 2,705). It is the buffer's port declarations, the 1-D IDCT's, and the four
instantiations with their port-by-port `<>` connections (no connecting-signal declarations: a child's ports are
referenced directly, `rows.inport_valid_i <> blocks.out_valid`). DFHDL has interfaces/structs that could bundle
ports, but the reused 1-D IDCT keeps the host's flat ports (`inport_data0_i`..`3_i`, `img_end_i`), so each is a line,
much as SV's named port lists. Generated SV is 929 lines.

## Deviations from the SV reference

None in the microarchitecture. The generated buffers and FIFO match SV statement for statement (same state enum,
complete bits, pointers, read-ahead with hold, written bits cleared at read-out and set per coefficient, wrap-bit
FIFO), and Yosys's control flops match: reset bits 326 vs 326. Yosys's total RTL `flop_bits` is lower (1,570 vs
2,706, enables 612 vs 1,762) only because, with this design's `memories = true`, Yosys infers small `$mem`s from
DFHDL's unpacked-array register vectors (the reused 1-D IDCT's `operand`, `cosine`, `t`, `result`, and the input
buffer's `rd_data`), which the count omits; synthesis maps them back to flops. The buffers' and FIFO's flops are
otherwise bit for bit SV's.

## Memories and library code

- **RAMs**: the BlockBuffer banks are a register vector (`SInt(w) X (blocks * 16) X 4 <> VAR.REG`) written at a
  run-time index: DFHDL's memory primitive, emitted as an SV unpacked array, as SV's array (the written bits, packed
  in SV, come out packed too). No library code, as in SV.
- **Library code**: the inline 8-entry id FIFO in the top (its entry vector, wrap-bit pointers, full/empty, push/pop
  and head read), 182 tokens (SV: 166, the same inline FIFO). DFHDL's library (`dfhdl.lib`: a ROM, constant
  dividers, matrix algebra) has no FIFO to use instead.
- **Aligned already, nothing changed in hardware**: the banks are SV's (four banks, synchronous read a cycle ahead
  with read enable `state != Idle`, holding otherwise; write enable `in_valid && accept`; no reset of contents), as
  are the written bits' read alongside them and the FIFO (same pointers, same no-reset entries, head read
  combinationally). The only change was the markers.
- **Differences kept**: none in the memories. Contents without reset need a related domain without the reset
  (`@timing.related(this, includeReset = false)`) and a region written from it: a register merely lacking `init`
  is held during reset (an enable), which suits the FIFO's entries (SV writes them only outside reset too) but not
  the banks. That's a language cost of a few lines, not a hardware difference. The block buffer's Scala parameters
  (width, block count, read direction, sparse) would let it be a library component, but its bank layout and read
  order are the IDCT's, so it's design logic.

## Difficulties and tool problems

Passed simulation on the first build that compiled (two iterations):

- Scala generator parameters used in port types must be `val`s ("non-private value ... refers to private value").
- Otherwise smooth: dynamic 2-D vector writes (`mem(bank)(addr).din := ...`), per-bit dynamic writes
  (`written(wr_blk)(in_idx).din := 1`) and Scala-level `if (transposed)`/`if (sparse)` generation all worked, and the
  output is readable SV close to the reference. Notes recorded in `toolchains/dfhdl/README.md`.

## Recorded results

`bin/compare jpeg-idct2d dfhdl` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | dfhdl | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 2,862 / 700 / 182 / 3,086 / 3,086 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 451,677 / 9,579 | 457,304 / 9,577 |
| Logic depth | 34 | 35 |
| Power / tool-gated power (mW) | 55.2132 / 17.5162 | 55.2358 / 16.7777 |

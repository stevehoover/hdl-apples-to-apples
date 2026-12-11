# jpeg-idct2d in VHDL

## What was built

`designs/jpeg-idct2d/vhdl/`: `idct_1d.vhd` (the jpeg-idct design's 1-D IDCT, copied) and `jpeg_idct.vhd` (the
block buffer and the top). `build.sh` synthesizes both files with GHDL, `jpeg_idct` being the one entity nothing
instantiates, into one `gen/idct_1d.v` (named for the first file); no adapter, no build changes.

- `jpeg_idct` is the drop-in entity itself (`std_logic_vector` ports, as the host's), so component and total are the
  same, as for SystemVerilog. Its architecture instantiates four sub-blocks by direct entity instantiation
  (`entity work.block_buffer`, `entity work.idct_1d`), and holds the id FIFO inline: an array of eight ids with
  wrap-bit `unsigned(3 downto 0)` pointers, as the SV.
- `block_buffer` is one entity specialized by generics (`W`, `BLOCKS`, `TRANSPOSE`, `SPARSE`), for the input buffer
  (16 bits, 4 blocks, unwritten values read 0) and the transpose buffer (32 bits, 2 blocks, read by column). The four
  banks are a `for ... generate` with a memory signal declared per bank (GHDL reports each as a RAM, emitted as a
  Verilog memory array), read into `rd_data(k)` only while reading; the written bits and the zeroing are an
  `if SPARSE generate ... else generate` (VHDL-2008). The address helpers (`bank`, `offset`, `value`) are functions
  reading the `TRANSPOSE` generic; VHDL-2008 has no conditional expression, so each is an `if ... return`. Block
  pointers are `unsigned` of `ceil(log2(BLOCKS))` bits (`ieee.math_real`) so that addresses are concatenations, as
  in the SV.
- Port types do the conversions: `signed`/`unsigned` inside, converted at the top's port map (`signed(inport_data_i)`
  as an input's actual, `std_logic_vector(outport_data_o) => outport_data_o` on the formal side for outputs).

## Reuse

`idct_1d.vhd` is `designs/jpeg-idct/vhdl/jpeg_idct_xy.vhd` less its two host wrapper entities (`jpeg_idct_x`,
`jpeg_idct_y`), with only the markers changed: its `idct_types` package (the `signed_array` port type) and its
entity declaration are stitching now. The top instantiates the generic entity twice, `(16, 11)` and
`(32, 15, TRANSPOSE => true)`; GHDL emits each specialization as its own module. `block_buffer` reuses the same
`signed_array` type for its four-value output, so buffer and IDCT connect with one signal per stream field.

## Stitching

864 of 3,520 core tokens (25%; SV 691 of 2,705). It's the `block_buffer` entity declaration (VHDL repeats a
sub-block's interface as a separate entity, with `architecture rtl of ... is`), the copied IDCT's package and entity,
the six connecting signal declarations, and four instantiations with named port maps (`generic map`/`port map`; no
`.name` shorthand as SV's `.clk_i`, so clock, reset and image start go positionally first, the rest by name, since
mixing is allowed). VHDL's type strictness adds the port-map conversions. Overall the core is 30% larger than SV's,
mostly not stitching: the copied 1-D IDCT's core is 1,410 tokens against SV's 1,083, and in the buffer, `if/return`
functions, `to_integer` at every array index and `(others => '0')` resets.

## Deviations from the SV reference

None in the microarchitecture: same buffer parameterization, banks, read-ahead with hold, written bits cleared at
read-out, wrap-bit id FIFO, and reset of control state only. RTL flops as Yosys infers them (`proc; flatten; opt`):
11,506 bits (326 with reset, 10,574 with enable) against SV's 11,666 (326, 10,722); the whole difference, 160 bits,
is inherited from jpeg-idct (its constant multiplier operands are 12-bit `natural` registers where SV's are 32-bit;
the jpeg-idct VHDL has the same 160 fewer). The id FIFO, like SV's, is an array written in a clocked process and read
combinationally (a GHDL "RAM").

## Difficulties and tool problems

Passed `--sim-only` on the second build. The first failed on case-insensitivity: a generate label `sparse` collides
with the generic `SPARSE` (renamed `zeros`). GHDL expands the written bits' single-bit write at two run-time indexes
(`written(wr_blk)(in_idx_i) <= '1'`) into a per-bit decoder, about 2,900 of the 6,800 generated lines, though the
flops and enables match SV's. VHDL-2008's matching relationals (`x_valid and (x_idx ?= 63)`) allowed a logic
expression directly as a port map actual. Both gotchas added to `toolchains/vhdl/README.md`.

## Memories and library code

- **RAMs** (the input and transpose buffers' banks): a language primitive, an array signal per bank, written in a
  clocked process and read (while a block is read, a cycle ahead, holding otherwise) into `rd_data(k)`; GHDL reports
  each as a RAM. Same organization (four banks of `BLOCKS * 16` values), addressing, write enable, read enable and
  timing as SV's, and no memory reset. No library code: the banking, addressing, block levels and written bits are
  design logic.
- **FIFO** (block ids, eight deep, wrap-bit pointers): hand-built inline, as SV's, and marked library: 235 tokens
  (SV 166), in two regions since VHDL declares the storage and pointers before the architecture's `begin`. VHDL has
  no standard FIFO (IEEE's libraries provide none).
- **Aligned**: nothing needed; only the markers and a comment changed.
- **Difference kept**: SV's banks are one two-dimensional array (`mem[4][BLOCKS * 16]`, written at a run-time bank
  index); VHDL's are a `for ... generate` with a memory per bank. GHDL (4.0-dev, here) infers no RAM from an array of arrays
  written at a run-time outer index ("memory uses different depth") and emits it as discrete flops and muxes (12,400
  generated lines against 6,800), so the per-bank form is a toolchain reason, noted in the code. The hardware is the
  same.

## Recorded results

`bin/compare jpeg-idct2d vhdl` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | vhdl | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 3,520 / 864 / 235 / 3,812 / 3,812 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 476,366 / 9,568 | 475,801 / 9,577 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 52.8446 / 14.0038 | 52.7377 / 14.0381 |

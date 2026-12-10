# jpeg-decoder in VHDL

## What was built

`designs/jpeg-decoder/vhdl/`: the whole decoder, `jpeg_core`, as VHDL-2008 entities in ten files, one per SV module
file. `build.sh` synthesizes them all with GHDL; `jpeg_core` is the one entity nothing instantiates, and comes out
as `gen/idct_1d.v` (named for the first file). No adapter, no build changes.

- `jpeg_core.vhd`: the drop-in entity (`std_logic_vector` ports, as the host's), so component and total are the same,
  as for SV. Its architecture declares the connecting signals and instantiates the seven stages by direct entity
  instantiation (`entity work.x`): pure stitching.
- New: `jpeg_bitbuffer.vhd`, `jpeg_dht.vhd`, `jpeg_mcu_proc.vhd` (which instantiates `jpeg_mcu_id.vhd`, as the SV)
  and `jpeg_dqt.vhd`. `jpeg_mcu_id` uses enumerations for the mode and block kind (as jpeg-output does), and
  `jpeg_mcu_proc` one for its state (GHDL encodes it in 3 bits, in order, as SV's enum).
- Copied: `jpeg_input.vhd` (jpeg-input), `jpeg_idct.vhd` and `idct_1d.vhd` (jpeg-idct2d, jpeg-idct),
  `jpeg_output.vhd` (jpeg-output).

Port types: the reused entities' ports are `std_logic_vector` (the hosts'), so the new stages use it where they meet
them (scan bytes, frame fields, the DQT outputs into the IDCT, block ids) and `unsigned` between themselves (bits,
pop count, lookup, coefficients), so that no port map needs a conversion.

## Reuse

The four copied files differ only in markers and a header note: as sub-blocks, `jpeg_input`'s, `jpeg_idct`'s and
`jpeg_output`'s entity declarations move into the core as stitching, and so do jpeg_input's four output assignments
(`dqt_cfg_data_o <= ...`) and jpeg_output's two (`outport_width_o <= img_width_i`), as in the SV reference.
`idct_1d.vhd` is unchanged (already marked as a sub-block in jpeg-idct2d). No logic changed.

## Huffman tables

Built at elaboration from T.81 Annex K's BITS and HUFFVAL, with the SV's compact listing (the AC tables' HUFFVAL
without the 16-bit codes' symbols, which are every other run/size symbol in order). VHDL needs no sub-entity for
this: `build(bits, huffval)` is a function returning an unconstrained array of records (width, code, symbol), sized
by the BITS total, applying Annex C's code assignment, and each table is a `constant ... : table_t := build((0, 1, 5,
...), x"00_01_...")` (an aggregate and a bit-string literal). `lookup(table, bits)` compares the next 16 bits with
every code in a loop and returns the match; a selected signal assignment picks the requested table's, and a process
registers it. Checked exhaustively against the SV `jpeg_dht` (4 x 65,536 inputs, a scratch Verilator bench comparing
registered widths and symbols: 0 mismatches; one HUFFVAL symbol changed gave mismatches), scratch since deleted.

## Stitching

4,529 of 14,996 core tokens (30%; SV 3,873 of 11,975, 32%). The top is 1,389 (SV 1,216): 25 signal declarations and
seven instantiations with named port maps; VHDL has no `.name` shorthand, so only leading ports whose actuals have
the same names go positionally (clock and reset everywhere, and jpeg_input's four stream inputs), and the rest are
`formal => actual` (jpeg_output's ten outputs to the top's own ports, `outport_valid_o => outport_valid_o`, are the
costliest part). The new blocks' stitching (952 tokens; SV 956) is their entity declarations, which VHDL writes
apart from the body (`entity ... end entity; architecture rtl of ... is`), and jpeg_mcu_proc's instantiation of
jpeg_mcu_id. jpeg_dht's is smaller than SV's (100 against 340) because the tables are functions and constants, not
four instances of a table module. Overall the core is 25% larger than SV's, mostly not stitching: the reused designs
(30% larger each, as their reports explain) and, in the new blocks, `if`/`return` functions and conditional
assignments where SV has conditional expressions, `to_integer` at every array index, `std_logic`/`boolean`
mismatches written out (`= '1'`, `when ... else '0'`, or VHDL-2008's `?=`/`?/=`, which return `std_ulogic`), and
`(others => '0')` resets.

## Memories and library code

- **DQT tables**: an array signal of 256 bytes, written in a clocked process and read into `entry1` when a
  coefficient arrives (synchronous read with enable, as SV's); GHDL reports it as a RAM.
- **Bit buffer**: an array of eight bytes, read combinationally at five addresses (a `for ... generate` builds the
  40-bit window), as SV's `ram[8]`.
- Reused, unchanged: jpeg-idct2d's banks (an array per bank) and inline id FIFO, jpeg-output's RAMs and generic-type
  id FIFO.
- **Library code**: only the reused FIFOs' (546 tokens; SV 398). The new blocks need none: VHDL arrays are the
  memories.

## Deviations from the SV reference

None in the microarchitecture. RTL flops as Yosys infers them (`proc; flatten; opt`, per module): the bit buffer,
jpeg_dht, jpeg_mcu_proc with jpeg_mcu_id, and jpeg_dqt have exactly SV's flops (20, 14, 191 and 130 bits plus their
RAMs; the same enables and the same reset bits). Whole design: 47,571 flop bits against SV's 47,731 (3,635 flop bits
plus 44,096 in memories, which yosys-slang keeps as memories for SV but sees as flops in GHDL's Verilog); the 160
fewer are inherited from jpeg-idct (its constant multiplier operands are 12-bit registers). Reset bits: 782 against
809, also inherited: jpeg-output's saturated colors (24 bits that Yosys reads as set/reset flops in SV, as muxes
before plain flops in VHDL) and jpeg-input's (3 bits, likewise). Smaller differences in form, same hardware:

- The zig-zag order is a constant array computed by a function and indexed at run time, which GHDL emits as an
  initialized ROM (SV's becomes a `$shiftx`); no flops either way.
- A 4:2:0 Y block's column is a concatenation (`'0' & y_count(15 downto 2) & mcu_idx(0)`) where SV adds the MCU
  half to a value whose low bit is 0: VHDL's `+` on the 15-bit concatenation would need a resize, and the sum is the
  concatenation.
- The DC predictions are indexed by the block kind (0-3) in an array of three, as in SV; the out-of-range EOI kind
  never reads or writes them.

## Difficulties and tool problems

It passed `--sim-only` at its first simulation, after three rounds of compile errors, all naming: VHDL-2008 reserves
PSL's `sequence` (a process label), and case-insensitivity made process labels `lookup` and `output` collide with
the states `LOOKUP` and `OUTPUT`, and a signal `end_block` with the state `END_BLOCK`. A first draft sliced
`shift_left` of an ascending vector ascending; numeric_std returns a descending one. GHDL's `--synth` resolves
direct entity instantiation across files in any order, so files need no ordering beyond the package. These went into
`toolchains/vhdl/README.md`. GHDL's output is 14,183 lines (Verilator takes about 70 s to build the testbench
against SV's 19 s).

## Recorded results

`bin/compare jpeg-decoder vhdl` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | vhdl | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 14,996 / 4,529 / 546 / 15,477 / 15,477 | 11,975 / 3,873 / 398 / 12,123 / 12,123 |
| sky130 area (µm²) / flops | 1,326,307 / 30,101 | 1,323,307 / 30,116 |
| Logic depth | 34 | 35 |
| Power / tool-gated power (mW) | 154.1975 / 24.4389 | 154.1794 / 24.6805 |

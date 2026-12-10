# jpeg-output in VHDL

## What was built

`designs/jpeg-output/vhdl/jpeg_output.vhd`: three entities, synthesized by GHDL (`build.sh` finds `jpeg_output` as
the entity nothing instantiates) into `gen/jpeg_output.v`; no adapter, no build changes.

- `jpeg_output` is the drop-in entity (`std_logic_vector` ports), so component and total are the same, as for SV.
  It holds the control, color conversion and output, as the SV: the image mode and block kind are enumerations
  (`mode_t`, `kind_t`), the block id a record (`block_id_t`: kind, y, x) decoded from `inport_id_i` by a function
  (`kind_t'val` of its top bits), the color products a `scale` function (product sliced to 32 bits, as the original
  wraps, then shifted), and `saturate` a function.
- `jpeg_output_buffer` (generics `BLOCKS`, `CHROMA`) is the one block-buffer definition, instantiated for Y (eight
  blocks) and Cb, Cr (four, read while more than one sample is counted, 4:2:0 order computed by `chroma_pos`): a RAM
  array read every cycle into a register, a skid register loaded only when it takes a sample, a 32-bit level.
- `jpeg_output_fifo` is generic in its element type (VHDL-2008 `generic (type T; DEPTH)`), instantiated with
  `T => block_id_t`, so the ids travel as the record; pushes when full are dropped and its head is readable when
  empty. Its pointers are `natural range 0 to DEPTH - 1` (wrapping by `mod DEPTH`), its count `0 to DEPTH`: the
  SV's 3, 3 and 4 bits.

## Reuse

The buffer is one entity specialized by generics and a `upsample_i` port (tied `'0'` for Y), as SV's module
parameters. The FIFO is generic in its type as SV's (`parameter type T`); GHDL emits the record port as escaped
nets `\data_i.kind`, etc. (after `build.sh`'s rename).

## Stitching

518 of 2,612 core tokens (20%; SV 433 of 1,967): the buffer's entity declaration (entity, ports and the
`architecture ... is` line), the four connecting signal declarations, and four instantiations with named port maps
(clock and reset positionally first). (The FIFO's declaration is library code: see below.) VHDL's separate entity declaration and type conversions in port maps
(`unsigned(inport_idx_i)`) cost a little more than SV's module headers; there is no `.name` shorthand. The core is
33% larger than SV's: `if`/`return` functions (no conditional expressions), `(others => '0')` resets, explicit
type conversions (`signed(...)`, `to_integer`, `'val`), and `std_logic`/`boolean` mismatches written out
(`push_y <= inport_valid_i when ... else '0'`, or VHDL-2008's `?>=` returning `std_ulogic`).

## Deviations from the SV reference

None in the microarchitecture. RTL flops as Yosys infers them (`proc; flatten; opt`): 33,477 bits with 33,374 with
enable, exactly SV's; 205 with reset against SV's 229: Yosys reads SV's saturating ternaries into the pixel color
registers as sync set/reset with enable (`$sdffce`, 24 bits) but VHDL's `saturate` function's as muxes before plain
enable flops (`$dffe`); the same registers, loaded at the same times.

Naming: VHDL is case-insensitive, so the SV's samples `cb`, `cr` would collide with the kind literals `CB`, `CR`;
the conversion uses `signed(cb_data)` inline instead.

## Difficulties and tool problems

It passed `--sim-only` at its first build (the `cb`/`cr` collision above was avoided beforehand). VHDL-2008 features
used, all synthesized by GHDL: a generic type with a record, matching relationals (`?>`, `?/=`, `?>=`) with
`std_ulogic` results, conditional assignments in processes (`count <= count + 1 when push else count - 1`), and
reading `out` ports (`level_o`, `outport_valid_o`, `idle_o`). The README's gotchas covered the rest (record port
names, `math_real` for the address width); the new ones are added to `toolchains/vhdl/README.md`.

## Memories and library code

- **RAMs** (the three block buffers): a language primitive, an array signal (`ram_t`, `BLOCKS * 64` words of 32
  bits) written in a clocked process and read every cycle into a register; GHDL reports it as a RAM and emits a
  Verilog memory array. No library code: the buffer's addressing, level and skid stage are design logic.
- **FIFO** (`jpeg_output_fifo`, the Y block ids): hand-built, marked library, its entity declaration included (a
  library block's interface; its instantiation stays stitching): 311 tokens (SV 232). VHDL has no standard FIFO
  (IEEE's libraries provide none; OSVVM's queues are for testbenches, open-logic/PoC are third-party). VHDL-2008's
  generic types (`generic (type T)`) make it as reusable as SV's `parameter type T`, so a library FIFO would be no
  harder to provide in VHDL than in SV.
- **Aligned**: nothing needed. Storage, write enable (every push, a flush not stopping it), unconditional
  registered read, no memory reset, and the FIFO's structure (count, pointers, drop when full, head readable when
  empty) were already the SV's.
- **Differences kept**: none in hardware. The FIFO's pointers are `natural range 0 to DEPTH - 1` wrapping by
  `mod DEPTH` rather than `$clog2`-wide vectors wrapping naturally: the same 3 bits.

## Recorded results

`bin/compare jpeg-output vhdl` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | vhdl | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 2,612 / 518 / 311 / 2,932 / 2,932 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,277,034 / 33,187 | 1,278,110 / 33,190 |
| Logic depth | 41 | 41 |
| Power / tool-gated power (mW) | 221.8363 / 44.4409 | 237.7357 / 42.1674 |

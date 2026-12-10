# jpeg-output in Silice

## What was built

`designs/jpeg-output/silice/`: `jpeg_output.si` and `jpeg_output.framework.v` (the host framework: the module's pins
and the `jpeg_output` module instantiating `main`, as in jpeg-input). No adapter, no build changes.

- `output_buffer`: one unit specialized at instantiation for Y (`<BLOCKS=8, CHROMA=0>`) and Cb/Cr (`<BLOCKS=4,
  CHROMA=1>`): a `simple_dualport_bram` of 32-bit samples read every cycle (registered, as SV's and the original's), a
  skid register loaded only when it takes a sample, the 4:2:0 read order computed (`up_addr`, `mcu`, `pix`), and a
  32-bit level as a registered `output` (the unit's own register, read by the parent). `$$if CHROMA` selects the read
  condition; `$$AW = clog2(BLOCKS * 64)` sizes the pointers.
- `id_fifo<DEPTH=8>`: pointers and a count, pushes dropped when full, flushed by the image start, the head read
  combinationally from a table (so readable when empty); its width from the binding (`auto`/`sameas`).
- `main` (the component) holds the routing, the read-out control, the color conversion and the output registers, as
  SV's top: Lua constants for modes and kinds, a `bitfield block_id { uint2 kind, uint14 y, uint16 x }` for the id,
  a `circuitry saturate`, registered outputs (`output uint1 outport_valid_o = 0`, `output uint1 idle_o = 1`, pixel
  outputs `= uninitialized`) and `output!` for `inport_accept_o`. `outport_width_o := img_width_i` (and height) are
  the only wiring outside the core.

## Reuse and stitching

385 of 1,913 core tokens (SV: 433 of 1,967, by the same measure). Stitching is the buffer's unit header (no clock
or reset ports; the FIFO's is library code), the connecting variables (each `= uninitialized`) and the four instantiations with their bindings. The signals the
instances take from `main`'s own logic (`push_y`, `pop`, ...) are expression trackers, which count as core logic, as
SV's `wire` assignments do. Bindings to `main`'s inputs (`flush_i <: img_start_i`, `push_data_i <: inport_data_i`)
need no variable. The Y buffer's `upsample_i` is left unbound, which Silice ties to 0. No jpeg component of an earlier
design was reusable.

## Deviations from the SV reference

None in the microarchitecture: Yosys's flop inference after mapping memories is identical to SV's (33,480 bits, 232
with a reset, 33,374 with an enable). One Silice-specific point: `pop` and `pop_id` are trackers declared with `<::`
(reading the registers' values at the cycle's start), since a plain `<:` tracker reads them as updated by the always
block (Verilog `_d_` values), which would let the output register's update feed back into the cycle's pop.

## Difficulties

Passed on the first simulation. One compile error: a local `cb` clashed with the instance first named `cb` (instance
names share the variables' namespace; the instances are now `y_buffer`, `cb_buffer`, `cr_buffer`). The tracker
timing above needed checking in the generated Verilog. Gotchas recorded in `toolchains/silice/README.md`.

## Memories and library code

- **RAMs**: each block buffer's storage is Silice's memory primitive, `simple_dualport_bram` (no library code), as
  SV's is an array: written at `{block, idx}` when a sample comes (write enable `push_i`, a flush doesn't stop it),
  read every cycle into the BRAM's read register (SV's `rd_data`), no reset of the contents. That's SV's form
  exactly: its read has no enable either, so Silice's enable-less BRAM matches. The buffers' pointers, levels, 4:2:0
  addressing and skid stage are design logic.
- **Library code**: `id_fifo`, a generic unit (data width from its binding, `auto`/`sameas`; depth an
  instantiation parameter), marked `BEGIN-LIBRARY` whole, header included, as SV's `jpeg_output_fifo`; its header
  was previously marked stitching, which it no longer is (its instantiation still is). 239 tokens (SV: 232). Its
  structure is SV's: a table of DEPTH (flops, unreset), pointers and a count reset by reset and flushed by the image
  start, pushes dropped when full, the head read combinationally (so readable when empty). Silice has no standard
  FIFO (its install ships only `memory_ports.si` and a RISC-V library; the example projects' `common/` has none), so
  hand-building it is the only option.
- **Aligned / kept**: nothing to align; no differences kept. Only markers and comments changed (Sim PASS,
  `--sim-only`). Parameterization makes a library FIFO as feasible as in SV: `auto` ports stand in for SV's type
  parameter (a `bitfield` is just a width, so the FIFO carries `uint32`, read back as `block_id(id)`).

## Recorded results

`bin/compare jpeg-output silice` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | silice | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 1,913 / 385 / 239 / 2,119 / 2,345 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,275,991 / 33,190 | 1,278,110 / 33,190 |
| Logic depth | 41 | 41 |
| Power / tool-gated power (mW) | 222.3359 / 42.5042 | 237.7357 / 42.1674 |

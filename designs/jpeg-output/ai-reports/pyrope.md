# jpeg-output in Pyrope

## What was built

`designs/jpeg-output/pyrope/jpeg_output.prp`, one file: `pub mod jpeg_output` with the host's ports (`clk_i:Clock`,
`rst_i:Reset`, `img_mode_i` typed as the `Mode` enum, 2 bits), so no adapter and no build changes. Structure as the SV
reference:

- `mod buffer<BLOCKS, CHROMA>`, one generic block buffer for Y (8 blocks) and each chroma buffer (4 blocks, read
  while its level is above 1, with the 4:2:0 read order computed by a `comb chroma_pos`, not tabulated). It holds a
  `reg ram:[BLOCKS * 64]U32` (`ordering="old"`, read every cycle into a registered `rd_data`), the write and read
  pointers, the 4:2:0 pixel/MCU counters and `up_addr` (reset only by `rst_i`, as the original), the skid register,
  and a 32-bit `level` declared as a `reg` in the output list.
- `mod fifo<T, DEPTH>`, the id FIFO (pointers plus a count; drops pushes when full, flushed by the image start, head
  readable when empty), instantiated with `T=U32` because tuple-typed register arrays can't be scalarized (toolchain
  README). The id's fields are slices, and `const kind:Kind = id#[30..<32]` gives an enum.
- The top holds the routing, read-out control (`active`, `pix`, `quad`), color conversion with a `comb saturate`,
  and the output registers (`reg` outputs `outport_valid_o`, pixel and coordinate registers loaded only on `pop`,
  and `idle_o`).

## Reuse

The two sub-blocks are generic `mod`s specialized by their generics, three `buffer` calls and one `fifo` call. Each
specialization becomes its own Verilog module.

## Stitching

288 of 1,673 core tokens (SV: 433 of 1,967), counting the FIFO's header as library code (below). The buffer's header is
compact (generics plus typed inputs, outputs with `@[0]`), and calls return named tuples (`y_buf.level`, `ids.dout`), so
no connecting signals are declared. Arguments pun by name (`pop`, `upsample`). The overhead is `clock=clk_i,
reset=rst_i` on each of the four calls, because the top declares its own `Clock`/`Reset`. The FIFO's push and pop
conditions are written inline as arguments.

## Deviations from the SV reference

None in the microarchitecture. Yosys infers 453 flop bits, as for SV, with the same reset and enable split except that
`active` gets an enable. The four RAMs are the same memories. Color conversion uses Pyrope's unbounded integers
instead of SV's 32-bit arithmetic. The results are identical because samples are within ±2^16, so no product
reaches 2^31.

## Difficulties

It passed on the first simulation. Only lint-level issues came up: lhd warns when a variable and an enum entry differ
only in case (`cb` and `Kind.Cb`), so the instances are `y_buf`/`cb_buf`/`cr_buf` and the chroma values `cb_val`/
`cr_val`. Also, the nested `comb chroma_pos` is emitted as a top-level Verilog module named `chroma_pos`. Global
plain names like this could collide in a larger design.

## Memories and library code

- **RAMs (language primitive).** Each buffer's RAM is a register array, `reg ram:[BLOCKS * 64]U32 = nil`: Pyrope's
  memory primitive (lhd emits it as an instance of LiveHD's `cgen_memory_1rd_1wr` wrapper). It's written whenever a
  sample comes, its contents aren't reset, and it's read every cycle into the registered `rd_data`, as SV's
  `rd_data <= ram[rd_addr]`. `ordering="old"` gives the register timing SV has (register arrays otherwise read in
  program order: a read after a write sees the new value). That's the primitive's use, not library code; the
  levels, pointers, 4:2:0 addressing and skid stage are design logic, as in SV. Already aligned.
- **FIFO (hand-built, marked library).** `mod fifo<T, DEPTH>` is SV's `jpeg_output_fifo`: a register array, two
  pointers and a count, pushes when full dropped, flushed by the image start, contents not reset, head read
  combinationally even when empty. Pyrope's `std` has no FIFO (only builtins such as `std.clog2`, `std.readmemh`),
  so it's library code: the whole `mod`, header included, is now a `BEGIN-LIBRARY` region (220 tokens; SV's 232).
  Its header was stitching before, so stitch tokens fell from 324 to 288. Its call stays stitching.
- **Difference kept: the FIFO holds ids as `U32`, not a tuple of their fields (SV: `T = block_id_t`, a packed
  struct).** A tuple-typed register array can't be scalarized in lhd (toolchain README), so the top slices the
  fields out of `ids.dout`. A comment at the call says so. Same bits, same hardware.
- **Parameterization.** `fifo` is generic in its element type and depth, as SV's `parameter type T`, so a library
  could provide it, except that a tuple element type fails (above), and a library would need its own file, which
  `build.sh` can't compile alone (a file of only generic `mod`s has "no synthesizable modules to emit").

Only markers and comments changed (no hardware). `bin/compare jpeg-output pyrope --sim-only --no-record`: Sim=PASS.

## Recorded results

`bin/compare jpeg-output pyrope` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | pyrope | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 1,673 / 288 / 220 / 1,907 / 1,907 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,333,446 / 33,448 | 1,278,110 / 33,190 |
| Logic depth | 45 | 41 |
| Power / tool-gated power (mW) | 178.7215 / 21.8859 | 237.7357 / 42.1674 |

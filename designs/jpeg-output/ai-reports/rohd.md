# jpeg-output in ROHD

## What was built

`designs/jpeg-output/rohd/jpeg_output.dart`: `main` writes one `gen/jpeg_output.sv`; no adapter, no build changes.

- `JpegOutput` is a `Module` with `definitionName: 'jpeg_output'` and the host's port names, as in jpeg-input.
  `img_mode_i` and the ids' kind bits are viewed as `LogicEnum`s (`Mode`, `Kind`) by `LogicEnum(...)..gets(raw)`, so
  comparisons read `mode.eq(Mode.ycbcr420)`; the id's x and y are plain slices (a `LogicStructure` would need a
  subclass with a `clone` override, and the FIFO would have to carry it).
- `OutputBuffer(..., blocks:, chroma:)`: one `Module` class for Y (8 blocks) and Cb/Cr (4 blocks, read while more than
  one sample is counted, 4:2:0 read order computed). A RAM from `memory()` (see "Memories and library code"), read
  every cycle through `flop`, a skid register loaded only when it takes a value, a 32-bit level. The two chroma instances share one generated module.
- `IdFifo(..., depth:)`: a small `Module` (pointers and a count, as SV's `jpeg_output_fifo`), dropping pushes when
  full, flushed by the image start, head readable when empty. ROHD-HCL's `Fifo` doesn't fit (it doesn't gate push and
  pop, and resets its storage).
- Control, color conversion, the output register and `idle_o` are in the top, as SV's.

## Reuse and stitching

384 of 2,028 core tokens (SV: 433 of 1,967). Stitching is the buffer's constructor signature, `addInput`/`addOutput`
lines and output getters, its RAM's `memory()` call, and the top's four constructions (the FIFO's interface is
library code). As in jpeg-idct2d, connecting
costs little (signals are constructor arguments; outputs are read as `y.level`, `cr.data` in the logic), but each port
is written as a parameter, an `addInput` with its string name, and for outputs an `addOutput` and a getter, so ROHD's
stitching is SV-sized here, about twice Chisel's or SpinalHDL's (whose FIFO is a library component). Nothing from an
earlier ROHD design was reusable; `memory()` is the same helper as jpeg-idct2d's.

## Deviations from the SV reference

- None in the microarchitecture. Yosys's word-level flop inference matches SV's module by module: 33,494 bits vs
  33,497; the difference is a 3-bit copy of the FIFO's read pointer that Yosys's memory pass makes for SV's array.
- The level's increment (0, 1 or 4) is `cases([push, upsample].concat(), {2: 1, 3: 4}, ...)`: ROHD's `mux` rejects two
  constants.
- Saturation tests the sign bit and the bits above 8, since ROHD has no signed comparisons.

## Memories and library code

- **RAMs** (the three buffers' RAMs, the FIFO's storage) are hand-built: ROHD has no memory primitive, and ROHD-HCL's
  don't fit: `RegisterFile` resets every entry on reset (SV resets no memory contents), and `InferredSram` (an SV
  array emitted verbatim) does a read or a write per cycle, where a buffer's RAM is written and read in the same
  cycle. `memory()` makes a list of registers (not reset) written by a `Case` on the address under an enable, and
  returns a read function. Storage organization, enables and read timing are SV's: `blocks * 64` words, written on
  every push (a flush doesn't stop it), read every cycle into a register; the FIFO's written on accepted pushes,
  read combinationally at the read pointer.
- **Marked library** (496 tokens; SV: 232): `memory()` (storage, write, read and its interface), and `IdFifo` whole
  (interface, pointers and count, storage), as SV marks `jpeg_output_fifo`. The RAM's `memory()` call in
  `OutputBuffer` is its instantiation, so stitching, as is the FIFO's construction in the top.
- **Aligned**: the RAM read. It was `selectIndex`, which ROHD emits as a `unique case` that Yosys maps to a one-hot
  AND-OR (an address decoder gating every word), not the binary mux tree an SV array's read becomes: 7% less area
  on a 64x16 RAM, and the recorded power (below, measured with it) was about two thirds of SV's.
  ROHD has no array-read construct (a `LogicArray` can't be indexed by a signal; `Logic[i]` with a signal index
  selects one bit), so `memory()`'s read is now an explicit mux tree on the address bits (`mux(addr[bit], odd,
  even)`, level by level: four lines of Dart), which synthesizes like SV's (64x16: 39,532 vs 39,488 µm², the same
  `mux4`/`mux2i` cells). Being inside the library helper, it costs the design code nothing.
- **Kept**: the FIFO is hand-built because ROHD has no standard FIFO and ROHD-HCL's `Fifo` stores in a resetting
  `RegisterFile` (with a single reset, so every image start would clear it too) and doesn't drop pushes when full.
  A RAM library is easy to write in ROHD: a Dart function parameterized by width and depth (from its arguments),
  returning a read function to call per read port; as a function rather than a `Module`, it's inlined in the
  generated SV. The FIFO is a `Module` taking its width from its data and a `depth:` argument, so it is already a
  generic library component in all but packaging.

## Difficulties and tool notes

None blocking; it passed simulation on the first build. The generated SV is 3,574 lines (each of the 1,024 RAM words
declared and written in a `case`; reads are trees of `assign`ed muxes), against 250 for the SV reference. Gotchas recorded in
`toolchains/rohd/README.md`.

## Recorded results

`bin/compare jpeg-output rohd` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | rohd | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 2,028 / 384 / 496 / 2,480 / 2,611 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,276,150 / 33,187 | 1,278,110 / 33,190 |
| Logic depth | 42 | 41 |
| Power / tool-gated power (mW) | 221.9326 / 43.4334 | 237.7357 / 42.1674 |

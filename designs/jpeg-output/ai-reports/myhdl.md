# jpeg-output in MyHDL

## What was built

`designs/jpeg-output/myhdl/jpeg_output.py`: the top, `jpeg_output`, and its sub-blocks, converted by its `__main__`
to one flat `gen/jpeg_output.v`; no adapter, no build changes.

- `jpeg_output` is a `@block` whose arguments are the host's ports (`inport_data_i` converted signed, as the
  samples are). Modes and block kinds are integer constants; the block id's fields are shadow slices of the FIFO's
  32-bit head (MyHDL has no records).
- `block_buffer(..., blocks, chroma=False)`: one `@block` for the Y buffer (eight blocks) and both chroma buffers
  (four, read while more than one sample is counted, 4:2:0 order computed by a `ConcatSignal` of the next pixel
  count's bits), as the SV reference's `jpeg_output_buffer`. Its RAM is a list-of-signals memory read (registered)
  every cycle; the level, pointers and skid register have hold paths. The Y buffer gets `False` for `upsample`, as
  SV ties it to 0.
- `fifo(..., depth=8)`: SV's FIFO (read and write pointers and a count, pushes dropped when full, head readable
  when empty). MyHDL has no library FIFO.
- `saturate(v, q)`: a three-instance `@block` for the 0-255 clamp, where SV uses a function (see below).
- Control, color conversion, output registers and `idle_o` are generators in the top. Reset is explicit where SV's
  is: `@always_seq` (which resets every signal it drives) only groups control registers, and the pixel, RAM and skid
  registers are in `@always` generators; the 4:2:0 read address is in a generator of its own, reset but not
  flushed.

## Reuse

Within the design: one `block_buffer`, instantiated three times, specialized by Python arguments. No earlier design's
component applied (the uart's MyHDL FIFO has no flush).

## Stitching

349 of 2,072 core tokens (17%; SV 433 of 1,967). It is the headers and `return`s of the two design sub-blocks (the
FIFO's are library code, below), the
signals connecting them (data, levels, the FIFO's head and valid, the saturated colors) and their instantiations.
Positional argument lists keep each connection to a name, and the shared inputs (clock, reset, image start, the
sample) are repeated per buffer as in SV. `saturate` adds about 70 tokens over SV's function, since a block needs
connecting signals.

## Deviations from the SV reference

None in hardware: the RTL flop structure (Yosys `proc; flatten; opt; memory -nomap`) is SV's exactly: the same four
memories and 357 flop bits outside them, in the same groups of widths and types (198 `$sdffe`, 24 `$sdffce`, 7
`$sdff`, 128 `$dffe`).

## Difficulties and tool problems

- Saturation was first a convertible function (MyHDL turns it into a Verilog function), which hit two problems:
  returning `v[8:]` beside `intbv` constants failed ("Return type mismatch"), and the function's `disable`-based
  return, once written with a local variable, was rejected by yosys-slang in the flow's port check ("unsupported
  language feature"). A small `@block` replaced it.
- Passed `--sim-only` once saturation was a block. Gotchas added to `toolchains/myhdl/README.md`.

## Memories and library code

- **RAMs (language primitive).** Each `block_buffer`'s RAM is a list of `blocks * 64` signals, MyHDL's memory
  (converted to a Verilog array), written whenever a sample comes (flush or not) and read every cycle into a
  register in an `@always` generator, so it isn't reset: SV's `ram` and `rd_data` exactly. No library code; the
  levels, pointers, 4:2:0 addressing and skid stage are design logic, as in SV. Already aligned; nothing changed.
- **FIFO (hand-built, marked library).** `fifo` has SV's `jpeg_output_fifo` structure: a list-of-signals memory,
  two pointers and a count, pushes when full dropped, pops only when not empty, reset and image start clearing the
  pointers and count and gating the write, contents not reset, the head readable when empty. The whole `@block`,
  its header and `return` included, is now a `BEGIN-LIBRARY` region (they were stitching: stitch tokens 381 to 349;
  library 286, SV 232); its instantiation stays stitching. MyHDL has no component library (the package is the
  simulator and converter only), so there's nothing to use instead.
- **Differences kept (language).** The memory write is its own `@always` generator with an explicit
  `not (rst or flush)`, because `@always_seq` resets every signal it drives (noted in the code); SV writes it in the
  pointers' `always_ff`. Same hardware.
- **Parameterization.** `fifo` is generic as SV's (`parameter type T`): its width is its `din` signal's and its
  depth a Python argument, so a library could provide it as is.

Only markers and a comment changed (no hardware); `bin/compare jpeg-output myhdl --sim-only --no-record`: Sim=PASS.

## Recorded results

`bin/compare jpeg-output myhdl` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | myhdl | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 2,072 / 349 / 286 / 2,278 / 2,416 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,337,510 / 33,190 | 1,278,110 / 33,190 |
| Logic depth | 42 | 41 |
| Power / tool-gated power (mW) | 178.9057 / 21.5662 | 237.7357 / 42.1674 |

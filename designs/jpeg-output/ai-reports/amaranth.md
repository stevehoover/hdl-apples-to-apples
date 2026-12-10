# jpeg-output in Amaranth

## What was built

`designs/jpeg-output/amaranth/jpeg_output.py`: the top, `jpeg_output`, and its block buffer, converted by its
`__main__` to one `gen/jpeg_output.v`; no adapter, no build changes.

- `JpegOutput` is a `wiring.Component` with flat annotated members for the host's ports (`img_mode_i` typed by a
  `Mode` enum and `inport_id_i` by a `BlockId` `StructLayout`, both still plain 2- and 32-bit ports), `clk_i`/`rst_i`
  driving a locally defined `sync` domain, converted with `name="jpeg_output"`.
- `OutputBuffer(blocks, chroma=False)`: one component class for the Y buffer (eight blocks) and both chroma buffers
  (four, read while more than one sample is counted, with the 4:2:0 read order computed by `chroma_pos`, not
  tabulated), as the SV reference's parameterized `jpeg_output_buffer`. Its RAM is a `lib.memory.Memory` with a
  synchronous read port read every cycle; the level, pointers, skid register and (chroma) MCU counter have hold
  paths; the 4:2:0 logic is generated only for chroma buffers (a Python `if`), where SV ties `upsample_i` to 0 for Y.
- An image start flushes the three buffers and the id FIFO by `ResetInserter(img_start_i)`. The one register it
  mustn't clear, the 4:2:0 read address (the original keeps it across an image start), is `reset_less` and cleared
  by `with m.If(ResetSignal())`, the domain's reset only.
- The id FIFO is `lib.fifo.SyncFIFO(width=32, depth=8)`: its read and write indexes and level count are exactly SV's
  hand-written FIFO's, its head (an asynchronous read) visible when empty, pushes dropped when full. Its `w_en` is
  masked during a reset or image start, since neither stops memory writes.
- Control, color conversion (Amaranth's `*` widens, so products are truncated to 32 bits explicitly, as the
  original's wrap), output registers and `idle_o` are in the top's `elaborate`. The pixel registers are `reset_less`
  `Signal`s wired to the ports, since signature members can't be `reset_less`.

## Reuse

Within the design: one `OutputBuffer` class, instantiated three times (a Python loop connects them), and one
`SyncFIFO` from the standard library. No earlier design's component applied.

## Stitching

267 of 1,605 core tokens (17%; SV 490 of 1,967). It is the `OutputBuffer` interface (annotated members, `__init__`,
the `elaborate` header), the four instantiations under the `ResetInserter`, a loop connecting the three buffers'
shared inputs, the chroma buffers' `upsample`, the FIFO's data, and a `BlockId` view of the FIFO's output. Less than
SV's because Python loops over the buffers rather than three port lists, `ResetInserter` replaces the flush ports,
the domain needs no clock and reset connections, and the library FIFO has no interface to declare (SV's FIFO module
header is stitching).

## Deviations from the SV reference

None in hardware: the RTL flop structure (Yosys `proc; flatten; opt`) is SV's exactly: 33,477 flop bits, 229 with
reset, 33,374 with an enable, in the same groups of widths and types. Amaranth's memories have initial contents
(zeros), which the host can't see. The core is 18% fewer tokens than SV's, mostly the library FIFO and the loop.

## Memories and library code

- **RAMs (standard library).** Each `OutputBuffer`'s RAM is a `lib.memory.Memory` of `blocks * 64` 32-bit words, as
  SV's `ram[BLOCKS * 64]`: written on every push (an image start doesn't stop it, as in SV), and a synchronous,
  non-transparent read port with no enable, read every cycle, as SV's `rd_data <= ram[rd_addr]`. Neither its contents
  nor its read data are reset, as SV's. Already aligned.
- **FIFO (standard library).** The id FIFO is `lib.fifo.SyncFIFO(width=32, depth=8)`, structurally SV's
  `jpeg_output_fifo`: 3-bit write and read indexes and a level count, pushes dropped when full, pops only when
  non-empty, an asynchronous read of the head (shown when empty). `BlockId` views its 32-bit `r_data`.
- **Library code marked: none.** RAM and FIFO come from Amaranth's standard library, so there are no `BEGIN-LIBRARY`
  regions; the `SyncFIFO(...)` instantiation is stitching (SV's `jpeg_output_fifo` module is library). The skid
  register, levels and 4:2:0 addressing are design logic, as in SV.
- **Aligned.** SV's FIFO writes only outside reset and flush; `SyncFIFO` writes its storage during either (memory
  writes ignore resets). `w_en` was masked by `img_start_i` and is now also masked by `rst_i` (one gate; not visible
  at the ports, since `active` and `idle_o` ignore the head until it's valid).
- **Differences kept.** Memories always have initial contents in Amaranth (zeros; `init=[]`), which the host can't
  see.
- **Parameterization.** `OutputBuffer` is one Python-parameterized class (block count, chroma). `SyncFIFO` takes a
  width, not a type, so the `BlockId` layout is cast on the way out (SV's FIFO is generic over `T`); a
  `stream`-interfaced FIFO would carry the layout but isn't in `lib.fifo`.

`bin/compare jpeg-output amaranth --sim-only --no-record`: Sim=PASS (core 1,611 tokens, from 1,605).

## Difficulties and tool problems

This run continued an interrupted attempt whose code was complete; it passed `--sim-only` as found. The only
points needing care were the two `ResetInserter` interactions above (a register it must not clear, and FIFO writes it
doesn't stop), recorded in `toolchains/amaranth/README.md`.

## Recorded results

`bin/compare jpeg-output amaranth` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | amaranth | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 1,611 / 267 / None / 1,958 / 2,073 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,278,360 / 33,187 | 1,278,110 / 33,190 |
| Logic depth | 40 | 41 |
| Power / tool-gated power (mW) | 230.5945 / 42.5541 | 237.7357 / 42.1674 |

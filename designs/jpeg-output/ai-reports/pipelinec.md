# jpeg-output in PipelineC

## What was built

`designs/jpeg-output/pipelinec/`: `jpeg_output.c` (the whole stage) and `pipelinec.args` (`--top jpeg_output`).
One PipelineC build, converted by GHDL; no adapter, no build changes.

- The top is a `void` MAIN, `jpeg_output()`, reading and writing `DECL_INPUT`/`DECL_OUTPUT` port globals, written
  clock by clock: its body is a cycle, `static` locals are registers (the output pixel, `active`, `pix`, `quad`,
  `idle`). The output registers are assigned to the ports first (outside the core, as pure wiring), since C's
  sequential semantics would otherwise show their updated values.
- `DECL_OUTPUT_BUFFER(name, B, AW, chroma)`: one block-buffer definition, a macro declaring a function per
  specialization (C has no generics), as SV's `jpeg_output_buffer`: `y_buffer` (8 blocks) and `cx_buffer` (4 blocks,
  read while more than one sample is counted, 4:2:0 order computed by `chroma_pos`). `cx_buffer` is called twice,
  for Cb and Cr: each call is an instance with its own registers. It returns a struct `{data, level}`.
- `id_fifo`: a plain function (one instance), SV's FIFO for the block ids (`block_id_t` struct: kind, y, x),
  pushes dropped when full, head readable when empty.
- Modes and kinds are `#define`s (an enum compared with an integer crashes PipelineC); color conversion and
  saturation (a pure function, three instances) are in the top. Each product is cast to 32 bits, as the original's
  (PipelineC widens products).
- The top computes the buffers' inputs (pushes, `pop`), calls the sub-blocks, then uses their outputs, which come
  from their registers only.

## Reuse

Within the design: one buffer definition, specialized twice and instantiated three times. No earlier PipelineC
component applied (the UART's FIFO has no flush; PipelineC's `fifo.h` FIFO has a registered output stage, so a
different timing).

## Stitching

255 of 1,881 core tokens (14%; SV 433 of 1,967). It's the buffer's output struct and function header (the macro's
parameter list included), the two specializations, and the four calls with the FIFO head's alias. (The FIFO's
struct and header are its library code's.) Calls are positional, with no port declarations or connecting signals to declare: each result is one
struct-typed local. As in SV, shared inputs (reset, image start, the sample) are repeated per buffer. The core is
4% smaller than SV's overall.

## Deviations from the SV reference

- **The RAMs are plain arrays** (`static int32_t ram[1 << B][64]`, read every cycle into `rd_data`, then written,
  in C order), not PipelineC RAMs. The built-in RAMs (`ram_RAM_DP_RF_0`/`_1`) and `ram.h`'s `DECL_RAM_DP_W_R_1`
  were tried first: GHDL's Verilog for them writes the memory with a blocking assignment in one `always` block and
  loads the read register in another, so in Verilator (the RTL simulation) a read of the address written in the same
  cycle returns the new sample where the original returns the old, which this design shows (a block's first sample
  is written at the address being read; 4 pixel mismatches in phase 2). Synthesis would have been right. A plain
  array is registers plus an array-wide write decoder and read mux in PipelineC's VHDL, which Yosys infers as the same
  flops (it doesn't see a memory): generic Yosys synthesis (`synth -flatten`) gives 33,187 flops against SV's 33,190.
  The cost is the build: about 4 minutes of PipelineC elaboration, 74,758 lines of generated Verilog (against about
  12,000 with RAMs), a Verilator build of several minutes and a 6.8 GB `sim.vcd`.
- Otherwise none: registered RAM reads every cycle, skid and pixel registers with hold paths, 32-bit levels, reset of
  control state only (as ordinary logic: the C front end has no reset), the 4:2:0 read address reset but not flushed.

## Memories and library code

- **RAMs**: the language's primitive, a `static` array per buffer (`ram[1 << B][64]`; SV a flat
  `ram[BLOCKS * 64]`, the same addresses), read every cycle into the `rd_data` register and written on each push,
  with no reset of contents: SV's form. No library code. The kept difference is the one above (Deviations): not
  PipelineC's built-in or `ram.h` RAM, whose Verilog would read the new sample on a same-address write, so it's
  registers and muxes in PipelineC's VHDL, not an inferred memory (same flops after synthesis). The skid register,
  levels and read addressing are design logic.
- **Library code**: `id_fifo`, its output struct and function header (its interface, formerly marked stitching)
  included, marked `BEGIN-LIBRARY`: 217 tokens (SV 232). Structurally SV's: eight entries, 3-bit pointers and a
  count, pushes dropped when full, the head readable when empty, pointers and count cleared by reset and flush.
  PipelineC's library FIFO (`fifo.h`'s `FIFO_FWFT`) can't replace it: it has no reset or flush, and its registered
  output stage shows an entry two cycles after its push and holds DEPTH+1.
- **Kept difference**: SV's FIFO is generic (`T`, `DEPTH`); this one is fixed to `block_id_t` and eight. C has no
  generics, so a reusable one would be a `DECL_` macro declaring a function per specialization (as the buffer and
  PipelineC's own library FIFOs are), with `/* */` comments and line continuations; for one use, the plain
  function is simpler. That makes a library more costly to write in the C front end, not less feasible.
- Hardware unchanged (markers and comments only).

## Difficulties and tool problems

- The RAM race above took a VCD comparison against the original's buffers to find; recorded in
  `toolchains/pipelinec/README.md`, with the other gotchas (the parse cache reused after source changes, signed
  narrowing as VHDL `resize`).
- Otherwise the design built and simulated as written.

## Recorded results

`bin/compare jpeg-output pipelinec` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | pipelinec | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 1,881 / 255 / 217 / 2,240 / 2,245 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,340,397 / 33,187 | 1,278,110 / 33,190 |
| Logic depth | 41 | 41 |
| Power / tool-gated power (mW) | 179.1145 / 23.2192 | 237.7357 / 42.1674 |

# jpeg-output in Hardcaml: report

## What I built

`hardcaml/jpeg_output.ml`: `jpeg_output` and its subtree, one dune executable that prints one flat Verilog module.
The structure is the SystemVerilog design's:

- **`block_buffer`**: an OCaml function (labeled arguments in, a `(data, level)` tuple out), called for Y (8 blocks)
  and for Cb and Cr (4 blocks, `~chroma:true`). Its parts:
  - A `ram_rbw` with `read_enable = vdd`, so the read is registered every cycle, as in the original.
  - Write and read pointers, a 32-bit level, and the skid register, loaded only when it takes a sample.
  - The 4:2:0 read order computed by `chroma_pos`: `up_addr` is reset only by `rst`, so it survives an image start.
- **`fifo`**: a FIFO of `depth` with a count. Pushes when full are dropped, and its head is an asynchronous-read
  `memory`, readable when empty.
- **The top**: routes samples by kind, starts read-outs, converts colors with saturation, and has the output
  registers (`reg ~enable:pop`), `idle` and `inport_accept`. The block id is a `Block_id` interface, unpacked from
  the 32-bit id.

## Reuse

The three buffers come from one `block_buffer` definition. A local `buffer` closure fixes the arguments they share
(clock, resets, sample, pop), so each instantiation is one line.

## Stitching (218 tokens; SystemVerilog 490)

- Marked as stitching:
  - `block_buffer`'s header (a `let` with labeled arguments; the FIFO's is library code, as in SV);
  - the `buffer` closure;
  - the four calls.
- Two features of OCaml make it cheap:
  - **No signal declarations.** A sub-block's outputs are bound by a tuple pattern (`let y_data, y_level = ...`).
  - **Shared connections stated once.** Partial application (the closure) gives them once, not three times.
- Core 1,893 tokens (SV 1,967); component 2,230; total 2,302.

## Deviations from the SystemVerilog design

- **No module hierarchy.** The sub-blocks elaborate inline into one module. `Scope`/`hierarchical` would keep them
  as separate Verilog modules, at a cost in code.
- **Flops match SV's exactly** by Yosys type and width, memories included (`proc; flatten; opt; memory -nomap`).
- **Mode values.** Only two of the four `img_mode_i` values are named constants, since a `mux` on the mode repeats
  its last case for 4:2:0 and unsupported. The dev profile rejects unused constants.

## Difficulties and tool problems

- **Unused constants fail the build.** dune's dev profile makes an unused constant (`ycbcr444`) a build error.
- **Output registers.** I first wrote them as a list of 16-bit `Always` variables. That would have left constant
  high bits on the 8-bit colors, so I made them plain `reg ~enable:pop` per output.
- Otherwise it passed `--sim-only` on the first run. Generated Verilog is 1,088 lines.

## Memories and library code

- **RAMs (library primitive).** Each buffer's storage is one Hardcaml `ram_rbw` of `blocks * 64` words: the
  `memory` primitive (a Verilog array) with its read data registered, `read_enable = vdd`, as SV's
  `rd_data <= ram[rd_addr]` (read-before-write, contents not reset). Written whenever a sample comes, flush or not.
  Already aligned; nothing changed.
- **FIFO (hand-built, marked library).** `fifo` is an asynchronous-read `memory` of `depth`, two pointers and a
  count, the same structure as SV's generic `jpeg_output_fifo`: pushes when full dropped, pops only when not empty,
  the clear (reset or image start) resets the pointers and count and gates the write, contents not reset, the head
  readable when empty. The whole function, its header included, is now a `BEGIN-LIBRARY` region (its header was
  stitching: stitch tokens 233 to 218); its call stays stitching. The buffers' levels, pointers, 4:2:0 addressing
  and skid stage are design logic, as in SV.
- **Difference kept: Hardcaml's `Fifo` isn't used.** `Fifo.create ~showahead:true` has the right push/pop/full
  timing, but its head `q` is a register that its `clear` zeroes (and its RAM holds one entry fewer, the first
  bypassing into `q`), so an emptied FIFO's head isn't the stale entry at the read pointer that the original shows
  (SPEC: "the FIFO's head is read ... even when it's empty"). The same swap in jpeg-idct2d fails its testbench on
  exactly that (`outport_id_o` 0 instead of a stale id after an image start). Noted at `fifo`.
- **Parameterization.** `fifo` is an OCaml function of its depth whose width is its data's, so it's as generic as
  SV's (`parameter type T`); a library could provide it, but Hardcaml's doesn't with these semantics.

Only markers and comments changed (no hardware); `bin/compare jpeg-output hardcaml --sim-only --no-record`:
Sim=PASS.

## Recorded results

`bin/compare jpeg-output hardcaml` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | hardcaml | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 1,893 / 218 / 238 / 2,230 / 2,302 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,338,461 / 33,190 | 1,278,110 / 33,190 |
| Logic depth | 41 | 41 |
| Power / tool-gated power (mW) | 178.9258 / 21.5824 | 237.7357 / 42.1674 |

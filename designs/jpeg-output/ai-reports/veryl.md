# jpeg-output in Veryl

## What was built

`designs/jpeg-output/veryl/`: `Veryl.toml` (no project prefix, `sync_high` reset, and a bundle target, so the
standard library's FIFO is emitted into the same `jpeg_output.sv`) and `src/jpeg_output.veryl`. No adapter, no build
changes.

- `jpeg_output_buffer #(BLOCKS, CHROMA)`: one module with value parameters, for Y (8 blocks) and Cb/Cr (4 blocks,
  read while more than one sample is counted, the 4:2:0 read order computed by a `function chroma_pos`). A
  `logic<32> [BLOCKS * 64]` RAM written at the write count's block, read every cycle into a register (the output can
  show a read not taken), a skid register loaded only when it takes a sample, a 32-bit level.
- The id FIFO is the standard library's `$std::fifo #(TYPE: BlockId, DEPTH: 8, FLAG_FF_OUT: false,
  DATA_FF_OUT: false)`: pointers plus a word count, as SV's, push dropped when full, `i_clear` from the image start,
  head read combinationally (so readable when empty).
- The top, `jpeg_output`, has the host's ports and holds the control, conversion and output, as SV's: `enum Mode`,
  `enum Kind` and a `struct BlockId` (the id port is assigned to it), `inside` for routing, a `case` on the mode for
  starting a read-out, a `saturate` function, and the output register.

## Reuse and stitching

522 of 1,872 core tokens (SV: 490 of 1,967). Stitching is the buffer's module header, the connecting `var`s (one per
signal), the three buffer instances and the `$std::fifo` instance. As in SV, each instance lists its ports; Veryl has
no wildcard or bundle-connection shorthand for flat ports (interfaces with modports would need both sides designed
for them), and `veryl fmt` puts each parameter and port on its own line. The library FIFO saves a module header but
costs its full port list (three unused outputs connected to `_`). No jpeg component of an earlier design was
reusable here.

## Deviations from the SV reference

- None in the microarchitecture: Yosys's flop inference (by cell type and width, after `memory -nomap` and
  `opt_dff`) is identical to SV's, with the same four memories (the FIFO's under `u_ids.g_ram.u_ram`).
- `$std::fifo` writes its memory on a push during `i_clear`, where SV's FIFO (and the original's) gives the flush
  priority; since the FIFO's head is read even when empty, the push is gated with `!img_start_i` (in the instance's
  connection).
- Data registers that SV loads in the same `always_ff` as a reset register (the pixel outputs beside
  `outport_valid_o`, the skid register beside its valid) are in their own `always_ff` blocks, as `veryl check`
  expects of unreset data; the hardware is the same.

## Memories and library code

No library code: the RAMs are arrays (Veryl's, as SV's, memory primitive) and the FIFO is the standard library's.

- **RAMs**: each block buffer's `logic<32> [BLOCKS * 64]` array, as SV's: written whenever a sample comes, read every
  cycle into a register (no read enable), no reset. Already aligned; unchanged. Its addressing, level, skid register
  and output stage are the buffer's design logic. (`$std::ram` would give the same memory with more code.)
- **FIFO**: `$std::fifo` (an instance: stitching), where SV hand-writes a generic FIFO module (library code there).
  Same structure as SV's (pointers and a word count, head read combinationally with `FLAG_FF_OUT`/`DATA_FF_OUT`
  false, pushes when full dropped, cleared by the image start); its `TYPE` parameter takes the `BlockId` struct, as
  SV's `parameter type T`. Differences kept, from the library: it writes a push during its clear (gated in the
  connection, `push_id && !img_start_i`), and after a pop empties it, both pointers stay on the popped slot, so its
  head when empty is the id popped rather than the next slot's (noted in a comment; not seen by the testbench).
- No hardware change in this pass, only the comment on the FIFO's empty head; Sim PASS.

## Difficulties

None: it built cleanly (`veryl check` too) and passed on the first simulation. The FIFO gotcha is recorded in
`toolchains/veryl/README.md`.

## Recorded results

`bin/compare jpeg-output veryl` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | veryl | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 1,872 / 522 / None / 2,100 / 2,162 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,338,317 / 33,190 | 1,338,407 / 33,190 |
| Logic depth | 40 | 41 |
| Power / tool-gated power (mW) | 178.9581 / 21.5676 | 178.9006 / 21.5596 |

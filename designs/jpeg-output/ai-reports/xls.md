# jpeg-output in XLS (DSLX): report

## What I built

`xls/jpeg_output.x`, compiled by `toolchains/xls/build.sh` with `codegen.flags` (one pipeline stage, no I/O flops,
reset `rst_i`) into `jpeg_output_xls`, which `adapter.sv` gives `jpeg_output`'s ports. It is one proc whose
sub-blocks are pure step functions over state structs, as in this repo's XLS uart and riscv:

- `Buffer<AW>` (the RAM, pointers, 32-bit level, 4:2:0 read position, registered read and skid register) with
  `buffer_next<BLOCKS, CHROMA>(b, flush, upsample, push, push_idx, push_data, pop) -> Buffer` and `data(b)`; the
  proc holds three, `Buffer<9>` for Y and `Buffer<8>` for Cb and Cr. The 4:2:0 order is computed (`chroma_pos`), not
  tabulated.
- `Fifo<T>` (a type-generic struct, `#![feature(generics)]`) of eight block ids with `fifo_next`.
- The control, color conversion, output pixel register and `idle` in the proc's `next`, as in the SystemVerilog
  design's top.

The ports are two always-valid channels, a struct of all the inputs and one of all the outputs (as for jpeg-input):
the output's valid/accept can't be a channel's handshake (a blocked send stalls the whole stage, where the buffers
must keep taking samples), and `inport_accept_o` isn't a handshake (it means room for more blocks).

## Why not procs

XLS's components are procs joined by channels (as in this HDL's jpeg-idct2d), but here the control decides each
cycle's pop from the buffers' levels and outputs and sends it back to them. In XLS a proc's input readiness is its
outputs' readiness, so procs in a cycle make the readies a combinational loop; only a registered channel FIFO
breaks it, at its registers' cost. So the sub-blocks are functions, DSLX's other means of reuse: a fluent user's
choice for tight same-cycle coupling.

## Reuse and stitching

One `buffer_next` definition, specialized by its parametrics (block count, chroma read rule; the address width
derived) and called three times; one generic FIFO. Stitching is 309 of 2,033 core tokens (SystemVerilog: 433 of
1,967): the buffer's two function signatures (the FIFO's is library code: below), the four state fields holding the
instances and their `zero!` initializers, and the four calls that compute their next state. It's cheaper than modules because a step function
takes and returns its whole state: its "ports" are its signature only, and its outputs are read from the state
struct (`y.level`, `data(y)`) without connecting signals.

## Deviations from the SystemVerilog design

- **All state resets**, the RAMs' 32,768 bits and the FIFO's entries included: XLS has no way to leave state
  unreset. Yosys infers the same 33,477 flip-flop bits as for the SystemVerilog design, but all with a synchronous
  reset (33,375 `$sdffe`), where SystemVerilog's memories and data registers have none. **This is observable**:
  after a reset, the original shows a memory's stale contents (a buffer popped while empty shows its RAM's last
  read; the FIFO's head is read when empty), and this design shows zeros. The testbench passes at its default seed
  but fails at 12 of 40 others (`+seed=1..40`); with the memories' resets deleted from the generated Verilog (a
  diagnostic only), all 40 pass. XLS's external memories (`--ram_configurations`) would avoid the reset, but they
  schedule a read's response at least a stage after its request, which a one-stage, cycle-exact design can't have.
- The FIFO's depth is fixed at eight (its element type is generic); a parametric depth would need derived pointer
  widths in a struct's type.
- The output register is a `Pixel` struct plus `out_valid`, loaded as the SystemVerilog design's (on a pop; valid
  when the output is free).

## Memories and library code

- **RAMs: the language's arrays, no library code.** Each buffer's RAM is a field of its state struct,
  `ram: u32[1 << AW]`, written with `update` on a push and read by index every cycle into the registered `rd_data`,
  as the SystemVerilog design's array is. The rest of the buffer (pointers, level, 4:2:0 addressing, skid register)
  is design logic.
- **The id FIFO is hand-built and marked library**: the `Fifo<T>` struct and `fifo_next`, signature included (220
  tokens; SystemVerilog's `jpeg_output_fifo` module, 232). Its state field, initializer and call stay stitching.
  The control reads its head and fullness from the struct's fields (`ids.items[ids.rd]`, `ids.count != 0`), a few
  tokens outside the library region that SystemVerilog's module has inside (`data_o`, `valid_o`). XLS has no FIFO to
  use instead: its stdlib has none (math, floating and fixed point), and its FIFOs are channels, which join procs
  (this is one proc, for the reasons above), can't be flushed (an image start empties this one), and can't be read
  without popping or when empty (the control reads the head every cycle). Its depth is fixed at eight, where the
  SystemVerilog module takes `DEPTH` (its element type is generic in both).
- **Aligned already**: the RAMs' writes (on every push, flush or not), unconditional registered reads and
  organization, and the FIFO's pointers, count, drop-when-full and flush are the SystemVerilog design's; nothing
  changed.
- **Kept: every memory resets** (the RAMs and FIFO entries, and the read and skid registers), a language
  restriction, observable as described under Deviations (12 of 40 seeds fail). No idiomatic way around it: proc
  state always resets (`--reset_data_path=false`, rechecked at this release, still resets it: it only affects
  pipeline registers), XLS's external RAMs (`--ram_configurations`) need a second stage, and an
  `#[extern_verilog]` function is combinational and would put the RAM in Verilog.

## Difficulties and tool problems

- `out` is a keyword (a state member named `out` fails to parse), recorded in `toolchains/xls/README.md` with the
  proc-network and memory findings above.
- Otherwise straightforward: it passed the testbench at its first run. Only `--sim-only` was run.

## Write enables

Since the recorded results below, the RAMs' and the id FIFO's writes are `update(a, !we ++ i, v)`, whose index is
out of range (a no-op) when not writing, rather than `if we { update(a, i, v) } else { a }`, which XLS's optimizer
had turned into a write every cycle of `if we { v } else { a[i] }` (in the Verilog, `sel = push_y ? i_inport_data :
____y_0[wr_addr]`): a second, full read multiplexer per RAM, at the write address, which hides the write enable from
synthesis. The generated Verilog now has no such read-back, and Sim PASS; the logic is otherwise unchanged. The fix
came from jpeg-decoder's copy of this design (its `jpeg_core.x` "Write enables"), whose synthesis it shrank.

## Recorded results

`bin/compare jpeg-output xls` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | xls | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 2,026 / 309 / 220 / 2,333 / 2,675 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,460,760 / 33,187 | 1,338,407 / 33,190 |
| Logic depth | 39 | 41 |
| Power / tool-gated power (mW) | 154.0056 / 37.5611 | 178.9006 / 21.5596 |

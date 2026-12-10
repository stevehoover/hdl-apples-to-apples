# jpeg-output in Kanagawa

## What was built

`designs/jpeg-output/kanagawa/`: `jpeg_output.k` and `adapter.sv` (the `jpeg_output` wrapper). `build.sh` needed no
change.

As in every Kanagawa design here, the cycle-exact timing is RTL in Kanagawa syntax. Each class has an inline `cycle`
method that computes one clock cycle: the arguments are its inputs, the returned struct is its outputs, and the
members are its registers. A `[[latency(0)]]` method of the exported `JpegOutputModule` calls the top's `cycle`
every cycle. `rst_i` is an argument and Kanagawa's `rst` is tied low (toolchains/kanagawa/README.md). The structure
is the SystemVerilog design's:

- **`Buffer<Blocks, Chroma>`** is a class template, used as `Buffer<8, false>` for Y and `Buffer<4, true>` for Cb and
  Cr. Its parts:
  - a RAM (`int32[Blocks * 64]`) read every cycle into a register, as the original does;
  - write and read pointers and a 32-bit level;
  - a skid register loaded only when it takes a sample;
  - the 4:2:0 read order computed (`chroma_pos`, from the pixel count), with `_up_addr` reset only by reset.

  Its outputs are a `BufferOut` struct (data, level).
- **`Fifo<T, Depth>`** is a class template, used as `Fifo<BlockId, 8>`. Pushes when full are dropped, and it's
  flushed by an image start. Its head is returned as the library's `optional<T>`, valid when not empty but readable
  anyway.
- **The top, `JpegOutput`**, handles the rest:
  - it routes samples by kind;
  - it runs the read-out (`_active`, `_pix`, `_quad`);
  - it converts colors with saturation;
  - it registers the output pixel (a `Pixel` struct, loaded only on a pop), `idle` and `inport_accept`.

  The id is a `BlockId` struct argument (`x`, `y`, `kind`), so the host's 32-bit id maps onto it with no unpacking
  code. `img_mode` is a `Mode` enum argument.

## Reuse

One `Buffer` template serves Y and chroma, through its block-count value parameter and a `Chroma` flag. The flag
selects the read condition (the level above one, or the pointers differing); upsampling is a run-time argument. The
FIFO is a generic template over its element type.

## Stitching

205 of 1,681 core tokens (SystemVerilog: 433 of 1,967). It is marked as:

- the buffer's interface: `BufferOut`, the class template header and its `cycle` header (the FIFO's is library
  code, below);
- the four member declarations;
- the four `cycle` calls.

As in jpeg-idct2d, stitching costs about half of SystemVerilog's:

- no connecting signals are declared: each call's result is one struct value, `y.level` or `id.value.kind`;
- the FIFO's interface is the library's `optional<T>`;
- an instance is one line.

The calls must run in dataflow order, and that works only because the sub-blocks' outputs are registers. Their
inputs (`pop`, the pushes) are computed from the top's registers before the calls.

## Deviations from the SystemVerilog design

None in the microarchitecture. Yosys (`proc; flatten; opt`) infers 33,487 flop bits. That is SystemVerilog's 453
flops plus its 33,024 memory bits (RAMs and the id FIFO), and 10 more (Kanagawa's reset sequencer and the like). Name
by name, the flops are SystemVerilog's: levels, read and skid registers, pointers, `pix`, `mcu`, `up_addr`, the
output registers.

Differences:

- **RAMs are register arrays.** A `[[latency(0)]]` method can't access Kanagawa's `memory`, so there are no `$mem`
  cells. The flow maps SystemVerilog's memories to flops anyway, so the hardware is the same.
- **Kanagawa's register style.** Registers are written when the calling thread passes (`value <= valid ? input :
  value`), so a control register's reset is a mux under the enable, not a synchronous reset (README).
- **Ordering.** Sequential semantics make a read after a write see the new value. So `cycle` snapshots the
  registers it uses and reads the RAM before writing it: a synchronous RAM reads the old data.
- **Arithmetic.** Kanagawa's arithmetic widens, so the color products are narrowed to `int32` before the `>> 12`, and
  the sums by assignment. That reproduces the original's 32-bit wraparound, even though in-range samples never reach
  it.

## Memories and library code

- **RAMs (language primitive).** Each `Buffer`'s RAM is a register array member, `int32[Blocks * 64]`, indexed at
  run time: Kanagawa's array, used as SV uses its `ram[BLOCKS * 64]` array, so there's no library code. Kanagawa's
  memory primitive, `memory<T, N>`, can't be used: a `[[latency(0)]]` method can't access it. Already aligned with
  SV: one RAM per buffer, written whenever a sample comes (a flush doesn't stop it), read every cycle into
  `_rd_data` (registered, before the write, so it reads the old data as SV's does), contents not reset (no
  initializer). The levels, pointers, 4:2:0 addressing and skid stage are design logic, as in SV.
- **FIFO (hand-built, marked library).** `Fifo<T, Depth>` has SV's `jpeg_output_fifo` structure: a register array
  of `Depth`, two pointers and a count; pushes when full dropped, pops only when not empty, the clear (reset or
  image start) resetting the pointers and count, contents not reset, the head readable when empty. The whole class
  template, header and `cycle` header included, is now a `BEGIN-LIBRARY` region (208 tokens, 41 lines; SV 232).
  Its header was stitching, so stitch tokens fell from 239 to 205. Its instantiation and call stay stitching.
- **Difference kept: the library's FIFOs (`data.fifo`'s `FIFO`, `fifo_nb`) aren't used.** They store entries in a
  `memory`, which a `[[latency(0)]]` method can't access, their enqueue/dequeue are non-inline (thread) methods,
  which it can't call, and they have no clear. `data.vector` (a register value with `push_back`, `front`,
  `erase(v, 0)` and `clear`) would work in the method, but as a shifting queue (each pop moves every entry), not SV's
  pointer-addressed storage, and its head when empty would differ (the last entry popped, where SV shows the slot
  its read pointer addresses). A comment at `Fifo` says so.
- **Parameterization.** `Fifo` is generic in its element type and depth (a type and a value template parameter), as
  SV's `parameter type T`, so a library could provide it; Kanagawa's doesn't with RTL-style (per-cycle) semantics.

Only markers and comments changed (no hardware).

## Difficulties and tool problems

It compiled and passed `--sim-only` on the first run. The Kanagawa compile takes about 4 s.

The cost is in generated code: each RAM word becomes its own register module instance and a global input/output
pair. That is 35,600 generated lines (3.4 MB) for 1,024 words (`toolchains/kanagawa/README.md`).

## Measures (`--sim-only`)

| | Kanagawa | SystemVerilog |
|---|---|---|
| Core tokens | 1,681 | 1,967 |
| Stitch tokens | 205 | 433 |
| Component tokens | 1,801 | 2,160 |
| Total tokens | 2,311 | 2,160 |
| Sim | PASS | |

## Recorded results

`bin/compare jpeg-output kanagawa` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | kanagawa | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 1,681 / 205 / 208 / 1,801 / 2,311 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,285,923 / 33,196 | 1,278,110 / 33,190 |
| Logic depth | 39 | 41 |
| Power / tool-gated power (mW) | 230.0491 / 77.5986 | 237.7357 / 42.1674 |

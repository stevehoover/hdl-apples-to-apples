# jpeg-idct2d in Kanagawa

## What was built

`designs/jpeg-idct2d/kanagawa/`: `jpeg_idct.k` (the top and the block buffer), `idct_1d.k` (the jpeg-idct design's 1-D
IDCT, copied) and `adapter.sv` (the `jpeg_idct` wrapper). `build.sh` needed no change.

As in every Kanagawa design here, the cycle-exact timing is RTL in Kanagawa syntax. Each class has an inline `cycle`
method that computes one clock cycle: the arguments are its inputs, the returned struct is its outputs, and the
members are its registers. A `[[latency(0)]]` method of the exported class `JpegIdctModule` calls the top's `cycle`
every cycle. Kanagawa's thread scheduling, FIFOs and flow control aren't used; the toolchain README explains why.

- `BlockBuffer<T, Blocks, Transpose, Sparse>` is a class template with one definition for both buffers:
  - the input buffer is `<int16, 4, false, true>`;
  - the transpose buffer is `<int32, 2, true, false>`;
  - it has the same read-out FSM (`enum State`), four banks (`Bank[4]`, `Bank = T[Blocks * 16]`) read a cycle ahead
    only while reading, written bits per coefficient, and bank/offset/value helpers;
  - its outputs are a template struct, `BufferOut<T>`.
- `Idct<Coef, OutShift, OutIndex>` from jpeg-idct is used twice, at `<int16, 11, row_major>` and
  `<int32, 15, column_major>`.
- The id FIFO is inline in the top, as in SystemVerilog: eight entries, wrap-bit pointers, pushes dropped when full,
  flushed by an image start, and its head shown when empty.
- `rst_i` is a `cycle` argument and Kanagawa's own `rst` is tied low, because its startup sequence doesn't fit the
  spec's reset (README).

## Reuse

`idct_1d.k` is `designs/jpeg-idct/kanagawa/jpeg_idct.k`'s `Idct` template unchanged, with three edits:

- a `module idct_1d { Idct, Result, row_major, column_major }` declaration, so `jpeg_idct.k` can import it;
- the host wrapper `IdctModule` and its two exports dropped;
- the markers: its interface (`Result`, the class header and `cycle`'s header) is now stitching.

Templates are Kanagawa's means of reuse. One more template, `BlockBuffer`, gives both buffers. `static if (Sparse)`
gates the written bits' logic, and `Transpose` picks the address mapping in plain ternaries.

## Stitching

336 of 2,473 core tokens (SystemVerilog: 691 of 2,705). It is marked as:

- the two sub-blocks' interfaces: `BufferOut<T>`, `Result`, the class template headers and the `cycle` headers;
- the four member declarations (the instantiations);
- the four `cycle` calls, each passing one sub-block's result fields to the next.

Kanagawa composes cheaply. A sub-block's outputs are one returned struct value (`const auto row = _blocks.cycle(...)`),
so no connecting signals are declared, and an instance is a one-line member declaration. The price is positional
arguments, and an ordering rule the language doesn't check: the calls must run in dataflow order. That works only
because every sub-block's outputs are registers. A combinational path through a sub-block would need its method split
in two (compute outputs, then update).

## Deviations from the SystemVerilog design

The microarchitecture is the SystemVerilog design's. Yosys (`proc; flatten; opt`) infers flops that match it
structure by structure:

| Structure | Bits |
|---|---|
| Banks | 4,096 + 4,096 |
| Input buffer's written bits | 256 |
| Read registers | 64 + 128 |
| Read written bits | 4 |
| Ids | 256 |

Differences:

- **Memories are register arrays.** A `[[latency(0)]]` method can't access Kanagawa's `memory`. So there are no
  `$mem` cells: SystemVerilog's banks, ids and result registers are memories that the flow maps to flops, and here
  they are flops from the start. Read timing is the same (registered, read a cycle ahead, held while idle).
- **The 1-D IDCT is inherited from jpeg-idct.** It multiplies each coefficient by its constant cosine on arrival
  rather than registering the operands, because a product of two variables can't be in a `[[latency(0)]]` method.
- **Kanagawa's register style.** Every register is `value <= valid ? input : value`, written when the calling thread
  passes, so the control registers' reset is a data mux under an enable rather than a synchronous reset. The
  runtime's reset sequencer adds 9 flops (README).
- **Ordering inside each `cycle`.** A member read after a write sees the new value, so each `cycle` snapshots the
  state it needs (`complete`, the pointers) and reads the banks and written bits before writing them. A synchronous
  RAM reads the old data.

## Memories and library code

- **RAMs (language primitive).** Each `BlockBuffer`'s four banks are a register array member, `Bank[4]` (`Bank =
  T[Blocks * 16]`), indexed at run time: Kanagawa's array, used as SV uses its `mem[4][BLOCKS * 16]` array, so
  there's no library code. Kanagawa's memory primitive, `memory<T, N>`, can't be used: a `[[latency(0)]]` method
  can't access it. Already aligned with SV: one bank written per accepted value, the read registered into
  `_rd_data` a cycle ahead only while a block is read (`state != Idle`) and held otherwise, contents not reset (no
  initializer). The read comes before the write in `cycle`, so it sees the old data, as SV's nonblocking read does.
  The written bits (sparse), banking and block control are design logic, as in SV.
- **Id FIFO (hand-built, marked library).** Inline in the top, as in SV: eight entries, 4-bit wrap-bit pointers,
  the head read combinationally (stale when empty), cleared by reset or an image start. Its storage and pointer
  declarations and its logic (from the pointer snapshots through the pointer updates) are two `BEGIN-LIBRARY`
  regions (170 tokens, 25 lines; SV 166). Structurally the same as SV's.
- **Difference kept: the library's FIFOs (`data.fifo`'s `FIFO`, `fifo_nb`) aren't used.** They store entries in a
  `memory`, which a `[[latency(0)]]` method can't access, their enqueue/dequeue are non-inline (thread) methods,
  which it can't call, and they have no clear. `data.vector` (a register value with `push_back`, `front`,
  `erase(v, 0)` and `clear`) would work in the method, but as a shifting queue (each pop moves every entry), not SV's
  pointer-addressed storage, and its head when empty would differ (the last entry popped, where SV shows the slot
  its read pointer addresses). A comment at the FIFO says so.
- **Parameterization.** The inline FIFO isn't parameterized (as in SV); jpeg-output's `Fifo<T, Depth>` shows the
  same structure as a generic class template, which a library could provide.

Only markers and comments changed (no hardware). `bin/compare jpeg-idct2d kanagawa --sim-only --no-record`:
Sim=PASS.

## Difficulties and tool problems

It passed `--sim-only` on the first run, and the Kanagawa compile takes about 5 s.

- A `static for` inside a `static if`, followed by another `static for` with the same variable name, warns that the
  second shadows the first: the loop variable leaks out of the `static if`. Masking with `Sparse && !_rd_written[k]`
  in a single loop avoided it.
- Register arrays cost generated code. Each element becomes a register module instance plus a global input/output
  pair, so the generated SystemVerilog is 37,600 lines (3.4 MB).
- Both points are added to `toolchains/kanagawa/README.md`.

## Measures (`--sim-only`)

| | Kanagawa | SystemVerilog |
|---|---|---|
| Core tokens | 2,473 | 2,705 |
| Stitch tokens | 336 | 691 |
| Component tokens | 2,586 | 2,844 |
| Total tokens | 3,039 | 2,844 |
| Sim | PASS | |

## Recorded results

`bin/compare jpeg-idct2d kanagawa` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | kanagawa | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 2,473 / 336 / 170 / 2,586 / 3,039 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 502,636 / 9,703 | 457,304 / 9,577 |
| Logic depth | 37 | 35 |
| Power / tool-gated power (mW) | 55.3471 / 16.7536 | 55.2358 / 16.7777 |

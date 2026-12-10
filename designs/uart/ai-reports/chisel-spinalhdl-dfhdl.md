<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-30, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

All three UART implementations pass both Sim and Gate sim. I ran the full `bin/compare uart <hdl> --no-record` flow for each, one at a time, and the clock-gated gate sim also passed. I didn't touch git.

| HDL | Sim | Gate sim | Core tokens | Total tokens | sky130 area (µm²) | Flops | Build (s) |
|---|---|---|---|---|---|---|---|
| chisel | PASS | PASS | 1001 | 1178 | 10500 | 239 | ~6 |
| spinalhdl | PASS | PASS | 966 | 1170 | 10321 | 246 | ~7 |
| dfhdl | PASS | PASS | 1129 | 1464 | 10708 | 250 | ~25 |

Every implementation ended with `PASS sent=1105 received=1045 overruns=20 parity_errors=38 framing_errors=72 false_starts=62`.

**Shared structure.** All three use the same plan, chosen independently from the spec:
- **Prescaler:** one counter produces the ticks.
- **Transmitter:** a state machine with Idle, Start, Data, Parity, Stop and Stop2. `txd` is a register set on each transition. The parity bit is built up as the data bits are sent, starting from "odd".
- **Receiver:** the state is "the bit waiting to be decided", and changes at sample 9. It keeps samples 7 and 8 in a 2-bit register and takes the majority with the live line. Data bits shift in from the top and are right-aligned by `9 - data_bits` when the frame goes into the FIFO.
- **Overrun:** a register of "frame complete while the FIFO is full".

**chisel** (`designs/uart/chisel/Uart.scala`, `adapter.sv`)
- **Style:** `ChiselEnum` types for parity and for the frame position, `switch`/`is` for each state machine, small Scala helpers for transmitter transitions, and `ShiftRegister(rxd, 2, true.B, true.B)` as the synchronizer.
- **Library FIFO:** yes, `chisel3.util.Queue(enq, 8)`. I checked the source: with the defaults (`pipe` and `flow` off) it signals ready when not full, valid when not empty, and reads the oldest entry combinationally. That matches the spec exactly.
- **Easy/hard:** it passed on the first simulation run.
- **Gotcha:** an enum value named `Data`, once imported, is ambiguous with Chisel's own `Data` type. I renamed the values to `StartBit`, `DataBit` and so on.

**spinalhdl** (`designs/uart/spinalhdl/Uart.scala`, `adapter.sv`)
- **Style:** a `spinal.lib.fsm.StateMachine` per direction, plus several library pieces:
  - the library's UART enums for framing (`UartParityType`, `UartStopType`), whose encodings match the spec;
  - `BufferCC(rxd, init = True, bufferDepth = 2)` as the synchronizer;
  - `MajorityVote` for the receiver's sample vote;
  - `Stream.isStall` for the overrun flag.
- **Library FIFO:** yes, `stream.queue(8, latency = 1)`, but only with that setting. The default `latency = 2` reads the RAM synchronously and adds an output stage, so data appears two cycles after a push and the FIFO holds 9 entries. I confirmed the default fails the testbench (mismatches from the first frame), then restored `latency = 1`.
- **State machine library:** after reset it sits in a hidden boot state for one cycle unless you use `makeInstantEntry()`, which I did. Having to write `when(tick)` (or a precomputed `bitDone`) in every state is the main repetition.
- **Easy/hard:** it passed on the first simulation run.

**dfhdl** (`designs/uart/dfhdl/Uart.scala`, `adapter.sv`, which only renames `rst`)
- **Style:** the register-transfer domain's `process:` state machines, with steps written as `def Idle: Step = ...` and jumps via `NextStep`, `ThisStep` or a step's name.
  - `onEntry` blocks set `txd` and load the next frame on the transition into a step.
  - The transmitter's Idle step uses `fallThrough` to start the next frame in the same cycle when a frame ends and the FIFO isn't empty (back-to-back frames).
  - `rxd.reg(2, init = 1)` is the synchronizer.
  - The generated SystemVerilog is very readable: one enum state register and one `case` per machine.
- **Library FIFO:** none exists in DFHDL, so I wrote a small FIFO design that works for any entry type (counter plus head and tail pointers) and instantiated it twice: once for 9-bit data, once for a receive-frame struct.
- **Compiler crash in 0.23.3:** writing `if (decide) (if (vote) Idle else NextStep) else ThisStep` inside a step crashes the compiler (`NoSuchElementException: key not found "OW_..."` in its `MatchToIf` stage). I narrowed it down by trying variants; the branch order is what matters. The same logic written as `if (!vote) NextStep else Idle` compiles, and a source comment notes this.
- **Latch error:** a plain wire that a process sets must get its default value before anything reads it, including a connection to a child module's port. Otherwise it's rejected as a latch.
- **Warning:** `prescaler == divisor - 1` triggers a warning about Int-to-Verilog width semantics. I left it in.
- **Build time:** about 25 s, mostly the Scala 3 compiler. Each compiler-crash bisection step took about 30 s.

**Observations for comparing the HDLs:**
- **Library FIFOs:** Chisel's FIFO had the spec's timing by default. SpinalHDL's needed a non-default latency setting, and the default silently changes both timing and capacity. DFHDL has none, so its FIFO is about 20 core lines of its own.
- **State machines:** all three express them directly, but differently.
  - Chisel uses an enum plus `switch` (plain RTL).
  - SpinalHDL's library handles the state register for you.
  - DFHDL's steps carry transition semantics (`onEntry`, `fallThrough`, cycle-accurate jumps), which made the back-to-back transmit timing expressible without a helper. It is also the least mature of the three: one compiler crash and one non-obvious ordering rule.
- **Code size:** core tokens are similar for Chisel and SpinalHDL; DFHDL is higher mostly because of its own FIFO.
- **Area:** all three land within about 4%. The flop differences come from the FIFO pointer schemes: Chisel uses a "maybe full" bit, SpinalHDL an extra pointer bit, DFHDL a counter.

I added concise gotchas, in their existing "Use" sections, to `toolchains/chisel/README.md`, `toolchains/spinalhdl/README.md` and `toolchains/dfhdl/README.md`. They cover:
- **Chisel:** `Queue`'s timing and the enum name clash.
- **SpinalHDL:** `StreamFifo` latency, its harmless "readAsync write first" warning, and the state machine's boot state.
- **DFHDL:** process state machines, the crash, the latch ordering rule, the missing FIFO library, and the Int conversion warning.

I found nothing wrong with the spec or the testbench.

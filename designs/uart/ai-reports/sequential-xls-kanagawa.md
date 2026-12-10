<!-- The final report of the AI agent (Claude Opus 5.5) that wrote the @sequential variant, 2026-12-01, verbatim (not a controlled round: the agents had the base implementations). The agent finished the work of an earlier one cut off by a usage limit (which wrote xls@sequential and the first kanagawa@sequential). See ANALYSIS.md "State machines, sequential styles and library FIFOs". -->

## Summary

Kanagawa is finished as far as the language allows. It passes RTL simulation and fails gate-level simulation, which Kanagawa can't fix under this spec (reason below, now also in the header and the README). Its flop count fell from 8,501 to 1,463 and its area from 314,460 to 44,983 µm². XLS is unchanged: I found no problems with it.

The final `bin/compare uart kanagawa@sequential --no-record` ran to completion: Sim PASS, Gate sim FAIL. After that run I only reworded comments, which the metrics strip. No git was touched. The repo has no commits (everything is untracked), so I wrote no draft commit message.

**Files changed**
- New: `/home/steve/repos/hdl-apples-to-apples/designs/uart/kanagawa@sequential/device/asic/hardware/config.k` (a target device for standard cells).
- `/home/steve/repos/hdl-apples-to-apples/designs/uart/kanagawa@sequential/uart.k`: transmitter change and header comment.
- `/home/steve/repos/hdl-apples-to-apples/toolchains/kanagawa/build.sh`: a generic change. If an implementation has `device/<name>/`, it passes `--target-device=<name>`, falling back to the mock device's other `hardware.*` modules.
- `/home/steve/repos/hdl-apples-to-apples/toolchains/kanagawa/README.md`: a "Target device" note under Use, and rewritten uart@sequential notes (gate sim, FIFO sizing, back-to-back frames).

## Kanagawa (`kanagawa@sequential`)

**Status:** Sim PASS, Gate sim FAIL.

**Tokens (core / component / total):** 919 / 1,033 / 1,844, against the base's 1,093 / 1,209 / 1,590.
- Before my changes it was 873 / 987 / 1,316.
- About 480 of the total is the device config, which is outside the markers.
- About 46 tokens are the back-to-back transmit change.

**Where the flops came from:** the FIFOs the compiler inserts between basic blocks (loop entries, backward links, internal links). Each holds every variable that stays live across it. Each was at least 32 entries deep, because the mock device sets `min_fifo_depth = 32` (an FPGA LUT RAM's depth) and depths are rounded up to a power of 2. Every device in Kanagawa's library has the same 32 minimum. Those FIFOs were 7,456 of the 8,501 flops.

**What I changed for that:**
- Kanagawa's own way to target hardware is a device definition: `device/<name>/hardware/config.k` in an import directory, selected with `--target-device`. I think a fluent user targeting standard cells would write one.
- `device/asic` is the mock device with three changes: `min_fifo_depth = 1`, `fifo_depth_pow2 = false`, and `min_almost_full_depth = 1`. The last is safe because the behavioral FIFOs raise almost-full with no added latency; 4 is for FPGA FIFOs.
- Most FIFOs now have 1 entry.
- I ran RTL simulation with `verilator --assert`: the 49 FIFO overflow/underflow assertions never fired.
- `min_fifo_depth` alone gets to about 1,500 flops; the other two save about 40 more each. The compiler's FIFO cost-model constants had no effect.
- No attribute or flag works instead: `--stallable-pipelines` is rejected by the backend, `--no-reset-fanout` saves nothing after synthesis, and `--register-ratio=16` saves 6%.
- Gotchas: a device has to copy all of the mock's constants, because it can't import the mock's module of the same name. `memory_resources` with `num_available = 0` (documented as "no limit") crashes the compiler.

**Remaining 1,463 flops:**
- About 216 in the `data.fifo` memories (the 8-entry TX and RX FIFOs).
- About 88 in the `received` callback queue.
- About 73 in reset control.
- The rest in basic-block pipeline registers and the small FIFOs.

**Hardware against the base:**

| | kanagawa@sequential | base kanagawa |
|---|---|---|
| Area | 44,983 µm² (3.9×) | 11,671 µm² |
| Flops | 1,463 | 247 |
| Cells | 3,097 | 842 |
| Critical path | 7.09 ns (was 24.6) | 5.94 ns |
| iCE40 LUTs | 944 | 482 |
| Tool-gated area | 40,254 µm² | — |

The power figure (6.39 mW, base 1.24) is meaningless, because it comes from the failing gate simulation.

**Gate-level simulation — why it can't pass:**
- Everything the compiler schedules (FIFO flags, thread semaphores, the `[[reset]]` trigger that starts the threads) needs Kanagawa's `rst` and then a startup sequence: 18 + 3 cycles here, during which nothing runs, not even the per-cycle method. The testbench starts a frame on rxd one cycle after its 3-cycle reset, so connecting `rst` loses that frame.
- So `rst` stays tied low and the spec's reset is a soft reset (an epoch counter). The design then depends on the runtime's power-up values: its reset chain powers up asserted, so the startup runs at power-up. RTL simulation and FPGAs have those values. An ASIC netlist doesn't: flops start at 0, `_txd` starts at 0 (the first error is "a frame starts with no byte to send" at 45 ns), and the threads never start.
- `--reset-cycles` can only trim the 3 cycles; the 18-cycle hold has a floor of 12.
- The startup logic is in the runtime's SystemVerilog, not in the `.k` library. So there is no Kanagawa-level equivalent of PipelineC's `one_hot.h` override; it would mean editing the compiler's runtime, which I judged not legitimate.
- Only the base's style (a `[[latency(0)]]` method with no compiler-scheduled state) passes gate sim under this spec.

**Constructs:**
- Three `[[async, max_threads(1)]]` threads (transmitter, receiver, delivery) started by a `[[reset]]` function.
- `wait` with lambdas.
- `data.fifo` `FIFO` for TX and `fifo_nb` for RX (`check_and_reserve` inside `atomic` to drop a frame on overrun).
- A `transmit` method and a `[[async]] received` callback queue.

**What stayed RTL:** a `[[latency(0)]] cycle` method the adapter calls every cycle. It holds the prescaler, a tick counter, the rxd synchronizer, timestamps of falling edges, the epoch, and returns txd.

**Bit timing:**
- Threads wait for absolute tick counts rather than counting ticks, so the cycles their code takes don't add up.
- Threads react several cycles late, so the receiver measures from the timestamp of the edge it reacts to.

**Throughput:**
- Now 0 idle cycles between back-to-back frames (101 consecutive frames in the last phase). The transmitter waits for whichever comes first, a byte or the end of the last stop bit.
- Before, it was 8 cycles (4 ticks) idle per frame. Zero idle cost about 150 flops and about 8% area; I kept it so the comparison with XLS is fair.
- The first frame after the line has been idle has a start bit about a cycle short (the thread's reaction latency), well within tolerance.
- With shallow FIFOs the receive side's effective capacity is the 8-entry FIFO plus the roughly 7-entry callback queue. The testbench now reports 10 overruns, where the 32-deep version reported 0.

**Easy:** sequential frame code, `wait` on tick counts, library FIFOs.

**Hard:** the per-cycle I/O stays RTL; the reset and startup contract; the thread and FIFO defaults that size the hardware (`max_threads`, device FIFO minimum); `wait` can't read memories; the callback queue underflows if popped while empty.

## XLS (`xls@sequential`, unchanged; from its last `--no-record` run)

**Status:** Sim PASS, Gate sim PASS (also with tool-inserted clock gates).

**Tokens (core / component / total):** 1,898 / 2,107 / 2,483, against the base's 1,616 / 1,838 / 2,167.

**Constructs:** procs joined by blocking channels; the TX and RX FIFOs are 8-deep channel FIFOs; each proc is scheduled for a 4.5 ns clock; `recv_if`/`send_if`.
- Transmitter: one activation per bit, blocking until the PHY takes it.
- Receiver: one activation per sample (16 per bit), majority of samples 7–9.

**What stayed RTL:** procs activated every cycle with non-blocking receives:
- The PHY: prescaler, synchronizer, and holding each bit on txd for 16 ticks.
- RxGate: counts the RX FIFO's room to drop a frame with an overrun, since a blocking send can't test for room.

**Bit timing:** counted in the per-cycle PHY; the sequential procs only exchange bits and samples.

**Reset:** XLS's reset is the spec's reset directly, with no startup, which is why it passes gate sim.

**Throughput:** 0 idle cycles between back-to-back frames.

**Hardware against the base:**

| | xls@sequential | base xls |
|---|---|---|
| Area | 13,334 µm² (+12%) | 11,933 µm² |
| Flops | 285 | 238 |
| Power | 1.25 mW | 1.03 mW |
| Critical path | 6.04 ns | 4.92 ns |

**Toolchain issues** (already in `toolchains/xls/README.md`):
- Internal channels need a depth, and with `channel_attributes` it must be `#[channel(depth=N)]`.
- Depth-0 channels pass handshakes through combinationally, which made a loop until `register_push_outputs=true` was added.
- Sends in the same pipeline stage can complete out of order.
- Passing one channel end to two procs is accepted, but only one receiver gets its ready signal.
- Scheduling times each proc separately, so the flow's critical path (6.0 ns) exceeds the 4.5 ns target.

## Observations for comparing the styles

- Both languages kept the per-cycle line handling as RTL: XLS in per-cycle procs, Kanagawa in a `[[latency(0)]]` method. Only the frame logic is sequential.
- XLS's sequential code is driven by data on channels and adds little hardware (+12% area).
- Kanagawa's compiler-scheduled threads cost 3.9× the base's area even with right-sized FIFOs. The cost is in live-variable FIFOs and pipeline registers at every basic-block boundary.
- With the library devices' FIFO minimum, Kanagawa's cost was 27× the base.
- Kanagawa's scheduled hardware depends on its reset-plus-startup contract (or FPGA power-up values). XLS's procs reset with the spec's reset and need no startup.

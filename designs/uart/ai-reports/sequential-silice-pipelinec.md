<!-- The final report of the AI agent (Claude Opus 5.5) that wrote the @sequential variant, 2026-12-01, verbatim (not a controlled round: the agents had the base implementations). See ANALYSIS.md "State machines, sequential styles and library FIFOs". -->

Both variants are done. `bin/compare uart <hdl>@sequential --no-record` on the final sources gives Sim PASS and Gate sim PASS for both, and for both clock-gated (cg) gate sims too (build/uart/<hdl>@sequential/result.json). Nothing was recorded and git wasn't touched.

PipelineC needed a workaround to pass gate sim. Its derived FSMs have no reset of any kind (the C front end has none) and start from their one-hot state registers' initial values. ASIC flops don't have initial values, so in the netlist both FSMs started with no state active and never ran. My first full run failed gate sim with 19,909 errors because of this. The fix is a small header that overrides one PipelineC library macro, plus a generic build.sh change; details are in the PipelineC section. The spec and testbench look right to me; I have nothing to report against them.

## Files
- /home/steve/repos/hdl-apples-to-apples/designs/uart/silice@sequential/uart.si and uart_dut.framework.v (the framework is copied from the base).
- /home/steve/repos/hdl-apples-to-apples/designs/uart/pipelinec@sequential/uart.c, one_hot.h and pipelinec.args (copied from the base).
- /home/steve/repos/hdl-apples-to-apples/toolchains/pipelinec/build.sh: copies the implementation's `*.h` into work/. That directory is on PipelineC's include path ahead of its library, so the header can override a library header. Other implementations have no `.h` files and are unaffected; base pipelinec still builds and passes sim.
- /home/steve/repos/hdl-apples-to-apples/toolchains/silice/README.md and toolchains/pipelinec/README.md: short gotcha sections.
- Side effect: to check the build.sh change I ran `bin/compare uart pipelinec --sim-only`, which overwrote the scratch file build/uart/pipelinec/result.json with a sim-only result. The recorded designs/uart/results.json is untouched.

## Common design (both HDLs)
- **Sequencing:** each direction is a sequential process (transmit and receive). Each bit waits for "the tick at which a free-running 4-bit tick count reads `at`", where `at` is captured at the frame's first tick.
- **Why timestamp waits:** in both languages the control flow costs cycles of its own (entering and leaving loops, calls and returns). Counting ticks inside the process would lose ticks that fall in those cycles; at divisor 1 the bits come out too long and drift past the tolerance. With timestamps, overheads only delay a frame's start. PipelineC's own library does the same in `include/uart/uart_fsm_style_w_global_counter.c`.
- **What stayed RTL, and why:**
  - The timebase (prescaler plus tick count), because it must advance every cycle whatever the processes are doing.
  - The rxd 2-flop synchronizer.
  - The FIFOs. Silice has no FIFO library; PipelineC's `FIFO_FWFT` has no reset, which the spec requires.
- **Majority vote:** kept (samples 7, 8 and 9, decided at 9) so the function matches the base.
- **Extra check:** I ran a directed test with a 2-cycle reset mid-frame, sweeping 101 offsets at divisors 1, 2 and 3. Both variants return both directions to idle every time. An earlier PipelineC version failed it, so the test does catch the problem.

## Silice (algorithms)
- **Status:** Sim PASS, Gate sim PASS. PASS line: sent=1153 received=985 overruns=14 parity_errors=29 framing_errors=50 glitches=131 break_frames=6.
- **Tokens:**

  | | Core | Component | Total |
  |---|---|---|---|
  | silice@sequential | 895 | 1204 | 1470 |
  | silice (base) | 941 | 1131 | 1397 |

  Lines are 99 / 129 / 147 against 107 / 125 / 143.
- **Constructs:**
  - A unit holds only one algorithm, so transmit and receive are two units. Each has `algorithm <autorun>` with `while` loops, and always assignments (`pop := 0`, `push := 0`, `rx_overrun := 0`) make the pulses.
  - Transmit: waits idle for a byte, builds the frame as a shift register, then runs a bit loop of `txd = frame[0,1]; …; while (~tick | ticks != at) {}`.
  - Receive: a subroutine `bit(at)` waits for sample 9 while shifting in samples 7 and 8, and returns the majority. It is called for the start, data, parity and stop bits.
  - The always block in `uart` holds the timebase and the synchronizer.
  - Silice's FSM reset restarts the algorithms, so reset came for free.
- **Bit timing:** timestamp waits on the shared tick count, as described above.
- **Throughput:** back-to-back frames are 4 extra cycles (2 ticks) apart at divisor 2, measured from the phase-7 VCD. The base has no gap.
- **Hardware:**

  | | Area (µm²) | Flops | Power (mW) | Crit. path (ns) | sky130 cells | iCE40 LUTs | Tool-gated area / power |
  |---|---|---|---|---|---|---|---|
  | silice@sequential | 11,968 | 280 | 1.346 | 4.65 | 975 | 441 | 10,400 µm² / 0.415 mW |
  | silice (base) | 10,729 | 243 | 1.193 | 4.39 | 829 | 397 | 9,165 µm² / 0.295 mW |

  Power comes from the sequential testbench's last phase, so it is comparable to the base but not identical. Build takes 0.06 s and produces 795 generated lines.
- **Easy / hard:** the code reads naturally and is slightly smaller than the base. The one real bug was Verilog width semantics: `ticks == at + 9` with `uint4 at` compares in 32 bits (Silice emits `at+9` unsized), so it never matched once the sum passed 15. Storing the sum in a `uint4` first fixed it. No toolchain issues.

## PipelineC (derived FSMs, `__clk()`)
- **Status:** Sim PASS, Gate sim PASS, after the reset workaround. PASS line: sent=1162 received=1003 overruns=6 parity_errors=26 framing_errors=45 glitches=110 break_frames=5.
- **Tokens:**

  | | Core | Component | Total |
  |---|---|---|---|
  | pipelinec@sequential | 1278 | 1453 | 1852 |
  | pipelinec (base) | 1244 | 1409 | 1730 |

  The total includes one_hot.h, about 90 tokens. Lines are 153 / 178 / 216 against 170 / 193 / 225.
- **Constructs:**
  - `void uart_tx()` and `void uart_rx()` each handle one frame with `while` loops and `__clk()`.
  - `#include "uart_tx_FSM.h"` (and the rx one) generates the state machines, each run by its own `#pragma MAIN` with `input_valid=1`, which restarts it after every frame.
  - A helper `uint1_t wait_tick(at, ok)` returns 0 on reset, and returns at once once `ok` is 0.
  - Receive makes three `wait_tick` calls per bit, for samples 7, 8 and 9. This works at divisor 1, so inlined helper calls cost no extra cycles.
  - The threads talk to the per-cycle function `uart()` through global wires: tick, ticks, cfg, reset, FIFO head, take pulse, txd level, rx frame stream. FSM arguments are latched only at start, so per-cycle signals can only arrive through globals; the library's UART threads work the same way.
  - `uart()`, called by the MAIN `uart_dut`, keeps the FIFOs, the timebase, the synchronizer and the txd and overrun registers.
- **Reset workaround:**
  - one_hot.h uses `#include_next` and then redefines `ONE_HOT_REG_DECL`, so the FSM state registers reload their initial value on `uart_reset`.
  - The threads write their output levels at start: `tx_line = 1`, `tx_take = 0`, `rx_frame.valid = 0`. Otherwise txd would idle low after power-up until the first frame. The cycle-exact-tolerant testbench masked that, because a byte is always waiting after reset.
  - The waits also watch reset, so a frame is abandoned.
- **Bit timing:** timestamp waits, as above.
- **Throughput:** back-to-back frames are 2 extra cycles (1 tick) apart at divisor 2. The base has no gap.
- **Hardware:**

  | | Area (µm²) | Flops | Power (mW) | Crit. path (ns) | Logic depth | sky130 cells | iCE40 LUTs | Tool-gated area / power |
  |---|---|---|---|---|---|---|---|---|
  | pipelinec@sequential | 15,342 | 354 | 1.622 | 8.32 | 24 | 1,428 | 685 | 14,079 µm² / 0.866 mW |
  | pipelinec (base) | 10,232 | 239 | 1.165 | 5.17 | — | 716 | 331 | 8,640 µm² / 0.279 mW |

  The extra cost comes from one-hot FSM state and return-state registers, every local being a register, and several states chained into one cycle. Build takes about 28 s (base 15.7 s), produces about 15.6k generated lines (base 8.5k), and Verilator takes 34 s.
- **Toolchain issues:**
  - `return;` in a `void` FSM function generates invalid C (`return_output_FSM = ;`).
  - `__io()` is not defined.
  - `1 << n` with a `uint1_t` constant breaks generated operator code (`BIN_OP_SL_uint1_t_uint4_t.c … resized_shift_amount`); shift a wider constant instead.
  - There is no XOR-reduce builtin, so I wrote a small `xor9` loop function.
  - A global written by an FSM holds its value between writes, so each pulse needs an explicit clear after `__clk()`.
  - There is no break or continue, so aborts use an `ok` flag.

## Observations for comparing styles (factual)
- In both languages the sequential style can't count ticks by itself: the bit timebase stays RTL, and the sequential code waits on timestamps. Both languages arrived at the same structure, and PipelineC's library already uses it.
- Code size barely changes: Silice's core is −5%, total +5%; PipelineC's core is +3%, total +7%.
- Hardware gets worse in both: Silice +12% area and +15% flops; PipelineC +50% area, +48% flops and +61% critical path.
- Back-to-back frames gain 1–2 ticks of idle in both. Every frame still passes the tolerant checks.
- Reset differs sharply. Silice algorithms reset like RTL. PipelineC's derived FSMs depend on FPGA power-on values: they need a library-header override to reset at all, and every wait has to poll reset by hand.

<!-- The final report of the AI agent (Claude Opus 5.5) that wrote the @sequential variant, 2026-12-01, verbatim (not a controlled round: the agents had the base implementations). See ANALYSIS.md "State machines, sequential styles and library FIFOs". -->

## bluespec@sequential: done. Sim PASS and Gate sim PASS (also PASS on the tool-gated netlist)

I ran `bin/compare uart bluespec@sequential --no-record` on the final sources; results are in `build/uart/bluespec@sequential/result.json`. The PASS line was: `sent=1169 received=981 overruns=19 parity_errors=25 framing_errors=54 glitches=126 break_frames=8 cycles=312101`.

**Files** (nothing else touched; no git, no SQUASH_MSG draft, as you instructed):
- `/home/steve/repos/hdl-apples-to-apples/designs/uart/bluespec@sequential/Uart.bsv` (new)
- `/home/steve/repos/hdl-apples-to-apples/toolchains/bluespec/README.md`: I rewrote the StmtFSM bullet and added gotchas.

### Code size (this variant vs base `bluespec`)

| Tier | Lines | Tokens | Chars |
|---|---|---|---|
| Core | 75 vs 107 | 896 vs 1067 | 2238 vs 2566 |
| Component | 99 vs 128 | 1065 vs 1227 | – |
| Total | 154 vs 183 | 1587 vs 1749 | 4279 vs 4577 |

Generated Verilog is 1137 lines vs 697.

### Constructs, and what stayed RTL
- **Sequential parts:** one StmtFSM per direction, each started by `mkAutoFSM` around `seq while (True) ... endseq`. They use `seq`, `while`, `if`, and `action ... endaction` blocks, each guarded by `await(tick)`. Two helper functions return a `Stmt` and take an `Action` argument:
  - `send(a)` drives one bit for 16 ticks.
  - `receive(got)` waits to sample 9 of a bit while recording the line, then runs `got` with the majority `vote`.
- The start bit loads and dequeues the FIFO inside its own tick action, so frames go back to back.
- The receiver's stop-bit action is `if (rxq.notFull) rxq.enq(frame); else overrun <= True;`.
- **Kept RTL, because they run every cycle alongside the FSMs rather than in sequence:**
  - the prescaler rule (the time base both FSMs `await`);
  - the two-flop synchronizer (a rule plus the `rxd` method);
  - `mkDReg` for the one-cycle overrun pulse;
  - the library `mkSizedFIFOF`s (exposed as `Put` and `GetS`);
  - the `uart_dut` wrapper rules that turn the guarded methods into valid/ready ports, identical to the base.
- No `par` was needed.
- `mkAutoFSM` puts a `$finish` behind `translate_off`; it is unreachable because the loop never ends.

### How the bit timing works
Ticks are counted in registers inside the sequential code: `txTicks` and `rxTicks` drive `while (n != 0) action await(tick); n <= n - 1; endaction`. Every action awaits a tick, so each FSM step takes exactly one tick. `while`, `if` and loop back edges cost no cycles, so nothing drifts.

As a result the variant is **cycle-exact**: it also passes the base cycle-exact testbench (`tb/uart_tb.sv`, checked in a scratch run).

### Throughput
From a full-run VCD, all 8 configurations had **0 idle cycles between back-to-back frames** (1161 back-to-back pairs). Bits are exactly 16 ticks and a frame starts the cycle after a tick, the same as the base.

### Hardware (this variant vs base)

| Measure | This variant | Base |
|---|---|---|
| Area | 11660 µm² (+9%) | 10689 µm² |
| Cells | 929 | 836 |
| Flops | 266 | 244 |
| iCE40 LUTs | 421 | 361 |
| Critical path | 5.19 ns | 4.67 ns |
| Logic depth | 11 | 10 |
| Power | 1.326 mW | 1.189 mW |
| Tool-gated area | 10241 µm² | 9194 µm² |
| Tool-gated power | 0.420 mW | 0.284 mW |

- Power comes from this variant's own testbench's last phase: comparable to the base figure, not identical.
- The extra flops are StmtFSM bookkeeping: per FSM a state register, `running`, `start_reg`s, `can_overlap` and `fired` (about 9 bits each, against about 3 for each base phase enum), plus `rxGlitch`.

### What was easy or hard
- **Easy:** the frame reads as its own description (start, then `while` data bits, then `if` parity, stop, `if` second stop). Back-to-back frames needed no urgency annotations, and a single action could enqueue or flag overrun.
- **Hard (toolchain issues):**
  1. **`repeat (n)` runs its body only n-1 times when the body stalls 2 or more cycles after the loop starts.** For example, `repeat (15) await(tick)` gave 15-tick bits at divisor 3, so the first full-testbench sim failed. It is correct at divisor 1 and 2, which is why a short Bluesim check at divisor 1 missed it. It looks like a bug in StmtFSM (bsc 2026.07.1); I confirmed it with minimal Bluesim repros (`repeat(3)` ran its body twice and `repeat(5)` four times at divisor 3 or more).
  2. **Constant `repeat`s are costly.** Each one gets its own one-hot counter of n flops, about 129 flops in my first draft, and a variable count must be a 32-bit `Nat`. I replaced them with `while` loops counting in registers.
  3. **A FIFO method conflict.** `fifoToGetS(fifofToFifo(rxq))`'s `deq` conflicts with the FSM action that reads `notFull` and enqueues (warning G0010). bsc then blocks the receiver's completing action whenever the host dequeues, which would drift the receiver. I fixed it by writing the `GetS` directly (`first = rxq.first; deq = rxq.deq`). The base avoided this by splitting enqueue and drop into two rules.
  4. **Reserved identifiers.** `wait` and `before` are SystemVerilog keywords and can't be used as identifiers.

### Observations for comparing the styles
- The sequential version is 30% fewer core lines and 16% fewer core tokens, and keeps the base's exact cycle behaviour, at about 9% more area and 22 more flops.
- The style's own counting construct (`repeat`) was the trap. In practice, writing the timing correctly meant tick counters in registers, much as RTL does, but placed inside the sequential statements.
- The rule-based base needed a phase enum, urgency ordering and two rules for enqueue/overrun. The FSM needed none of these, but needed one awaited tick per action and attention to method conflicts between the FSM's generated rules and interface methods.
- bsc gives no warning when sequential code mis-times; it only showed up in simulation at divisor 3 or more.

<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-30, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

Both UARTs pass Sim and Gate sim in the full `--no-record` flow. Neither language's own scheduling or library FIFOs could produce the spec's cycle behaviour, so both are written as one-cycle-per-step logic in the language's syntax, with hand-written register FIFOs. For Kanagawa that means the per-cycle `[[latency(0)]]` method is still needed; this design doesn't avoid it.

The spec and testbench look correct: both designs passed the testbench on their first simulation. I edited nothing outside my directories and touched no git.

| | XLS | Kanagawa |
|---|---|---|
| Sim / Gate sim | PASS / PASS | PASS / PASS |
| Core tokens / lines | 1616 / 105 | 1093 / 196 |
| Total tokens / lines | 1838 / 126 | 1225 / 222 |
| Build time | 0.14 s | 5.2 s |
| Generated lines | 476 | 2778 (includes the runtime library) |
| Flops | 238 | 247 |
| sky130 area | 11933 µm² | 11632 µm² |
| Critical path | 4.92 ns | 6.49 ns |
| Power | 1.03 mW | 1.24 mW |
| Tool-gated power | 0.394 mW | 0.315 mW |

For context only (metrics, not source): the SystemVerilog build has 242 flops, 10544 µm², 4.52 ns, 1.19 mW and 1284 core tokens.

## XLS (`designs/uart/xls/`: `uart.x`, `codegen.flags`, `adapter.sv`)

**Style:**
- One proc, scheduled as one stage with no I/O flops (as for ring and riscv), so each activation is one cycle.
- Each state machine is a pure step function over a state struct, gated by the baud tick. The transmitter uses a frame shift register and a count of bits left; the receiver's phases are an `enum` with `match`, and the majority vote uses the last two samples plus the current line.
- The FIFOs are one generic `struct Fifo<T: type>` with `full`/`empty`/`oldest`/`fifo_next` functions (needs `#![feature(generics)]`).
- The host ports map onto channels:
  - `tx` is received only while the FIFO isn't full, so its `rdy` is tx_ready.
  - rx_ready becomes a "pop request" channel of type `chan<()>`, received only while the FIFO isn't empty, so its `rdy` is rx_valid. The oldest entry is sent every cycle.
  - The settings, rxd, txd and overrun channels are tied valid/ready in the adapter.

**Channel FIFOs:** I checked them and they can't be used.
- `#![feature(channel_attributes)]` with `#[channel(depth=8, bypass=false, register_push_outputs=true)]` has exactly the spec's FIFO timing (push ready = not full, no same-cycle pass-through). Codegen only builds it with `--fifo_module= --materialize_internal_fifos`, using 9 slots for 8 entries, all reset.
- But such a FIFO only exists between procs. The proc forwarding the host channel into it drives that channel's `rdy` from its own activation: `vld & push_ready` when blocking, `push_ready | !vld` when non-blocking. Neither equals "not full" while tx_valid is 0, and the testbench checks tx_ready every cycle.
- A sender can't test fullness without blocking, which the receiver needs in order to drop a frame and flag overrun.
- DSLX has no non-blocking send, so a held-off output stalls the whole proc. That is why rx_ready had to become an input.

**What XLS's scheduling can and can't do:** it can only schedule one stage here. `--pipeline_stages=2` (and `--clock_period_ps=1500` with the sky130 delay model) schedules successfully, but the testbench fails because the cycle behaviour changes. XLS doesn't retime the state-machine feedback.

**Easy / hard:** the state machines were easy and passed first time. The hard part was fitting the stream interface: the input/output inversion above and finding the undocumented channel-config syntax (I read the parser source at the release commit).

**Toolchain issues (added to the README):**
- `config` is a keyword: a member named `config` fails with "Expected '(', got ':'". So is `s1`.
- `#[channel_flow_control("none")]` reaches the IR, but codegen still emits `vld`/`rdy` ports.
- Three outputs add three `*_already_done_reg` flops.
- All 238 flops are reset.
- `dslx_fmt` refuses the file because of an `// END-CORE` comment at the end of the `impl` block.

## Kanagawa (`designs/uart/kanagawa/`: `uart.k`, `adapter.sv`)

**Style:**
- `Transmitter` and `Receiver` classes each own their state machine and FIFO, written in the sequential style. The receiver uses a phase `enum` with `if`/`switch`.
- The FIFO is a small `Queue<T, N>` class template over a register array.
- The library supplies `reduction_xor` (parity) and `pop_count` (majority vote).
- A `[[latency(0)]] Outputs cycle(reset, config, ...)` method captures the outputs as of the start of the cycle, then advances. The adapter calls it every cycle and ties Kanagawa's own reset low, passing the spec's reset as an argument.

**`[[latency(0)]]` is still needed, for the same reasons as the ring:**
- A divisor of 1 means a tick every cycle.
- tx_ready must be "FIFO not full" in the same cycle, whereas an exported method's ready is its own call-FIFO occupancy and its result arrives cycles later.
- Loops take several cycles per iteration, and `atomic do` can't call callbacks.
- The startup sequence after Kanagawa's reset conflicts with the 3-cycle reset.

So the compiler's scheduling and flow control go unused. Within one cycle, though, the sequential semantics fit naturally: "increment the sample count, then test it" reads exactly like the spec.

**Library FIFOs:** `data.fifo` (`FIFO`, `fifo_nb`) store entries in a `memory`. Any memory access inside `[[latency(0)]]` (or `[[latency(1)]]`) fails with "[[schedule()]] constraints are impossible to satisfy". I didn't try `data.vector` as a shifting queue.

**Easy / hard:** mostly easy; the main cost is the boilerplate of the cycle method and the adapter.

**Toolchain issues (added to the README):**
- `>>=` and `<<=` don't exist (`|=` and `+=` do).
- `cast<uint9>` on a `bool` fails; `cast<uint1>(b) << i` works because shifts widen.

## Observations for comparing HDLs
- Both HLS tools reduce to "RTL in their syntax" for a cycle-exact state-machine spec, and neither one's FIFO primitive could provide a valid-independent ready or a non-blocking "is it full" test.
- XLS's area overheads are structural: every flop is reset and there are the three extra flops. Kanagawa's are the reset sequencer (9 flops) and enables; its critical path (6.49 ns) is the longest of the three.
- With tool clock gating, Kanagawa has the lowest power of the three (0.315 mW).
- The XLS token count is high relative to its line count (1838 tokens in 126 lines vs Kanagawa's 1225 in 222); typed literals like `u4:0` likely account for much of it.

Files are in `/home/steve/repos/hdl-apples-to-apples/`:
- `designs/uart/xls/uart.x`
- `designs/uart/xls/codegen.flags`
- `designs/uart/xls/adapter.sv`
- `designs/uart/kanagawa/uart.k`
- `designs/uart/kanagawa/adapter.sv`
- `toolchains/xls/README.md` (new "The uart" item under Use)
- `toolchains/kanagawa/README.md` (new "### The uart" section)

Results are in `build/uart/{xls,kanagawa}/result.json`.

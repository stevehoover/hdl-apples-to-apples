<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-30, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

All four UART implementations pass both Sim and Gate sim (and the clock-gated gate sim) in `bin/compare uart <hdl> --no-record`. I didn't touch git, and I found no problems in the spec or the testbench.

**Files created:** `designs/uart/amaranth/{uart.py,adapter.sv}`, `designs/uart/myhdl/uart.py` (no adapter: the top is already `uart_dut`), `designs/uart/pymtl3/{uart.py,adapter.sv}`, `designs/uart/rohd/{uart.dart,adapter.sv,pubspec.yaml,pubspec.lock,analysis_options.yaml}` (the pubspec files are copied from ring/rohd: rohd 0.7.6 and rohd_hcl 0.3.5).

**README gotchas added:** `toolchains/myhdl/README.md` and `toolchains/rohd/README.md`.

## Results (from `build/uart/<hdl>/result.json`)

| HDL | Sim / Gate sim | Core lines / tokens | Total lines / tokens | Build (s) | Area (µm²) | Flops | Crit. path (ns) | Power (mW) |
|---|---|---|---|---|---|---|---|---|
| Amaranth 0.5.10 | PASS / PASS | 110 / 1011 | 134 / 1255 | 0.69 | 10385 | 244 | 5.30 | 1.17 |
| MyHDL 0.11.52 | PASS / PASS | 140 / 1334 | 160 / 1665 | 0.32 | 10194 | 247 | 5.08 | 1.18 |
| PyMTL3 3.1.17 | PASS / PASS | 129 / 1111 | 154 / 1363 | 0.37 | 10335 | 247 | 7.64 | 1.20 |
| ROHD 0.7.6 | PASS / PASS | 125 / 1554 | 152 / 1914 | 5.88 | 10364 | 241 | 5.74 | 1.05 |

All four have the same structure:
- **Prescaler:** produces the tick.
- **TX frame FSM:** states IDLE, START, DATA, PARITY, STOP, STOP2, with a 4-bit tick counter that runs while busy, a shift register, a data-bit count, and a parity bit built up as the bits go out.
- **RX:** a two-flop synchronizer, then an FSM with states IDLE, START, DATA, PARITY, STOP. A "next sample number" register sets the decision at sample 9, and a two-bit history of the last two samples plus the current line gives the majority.

## Amaranth
- **Style:** uses `with m.FSM()` for both directions, with small Python helper functions (`send`, `start_frame`, `end_frame`) that emit statements and `m.next` inside states.
- **Interface:** a `wiring.Component` with `stream.Signature` ports, a `data.Struct` for the configuration (`Config`) and for the RX entry (`RxFrame`), and an `enum.Enum` for parity.
- **FIFO:** I used the library's `amaranth.lib.fifo.SyncFIFO`. Its timing matches the spec exactly: `w_rdy = level != depth`, `r_rdy = level != 0`, the read port is asynchronous (so `r_data` is the oldest entry), a write is visible the next cycle, and it gates its own enables.
- **Easy:** passed on the first sim run. Amaranth lets a later assignment override an earlier one, so defaults followed by per-state overrides read naturally.
- **Minor friction:** `SyncFIFO` takes a width, not a shape, so the RX entry is packed with `Cat` and viewed as the struct on the way out.
- **Toolchain issues:** none.

## MyHDL
- **Style:** `enum(...)` state types, one `@always_seq` generator per FSM written as if/elif on the state, and `@always_comb` blocks for tick, frame start/pop, majority, decide and push.
- **FIFO:** MyHDL has no library FIFO, so I wrote a `fifo` `@block` (a list-of-signals memory, head/tail `modbv` pointers and a count). It accounts for most of the extra core lines.
- **Hard:** because `@always_seq` registers everything it drives, the FIFO pop and push that must take effect in the same cycle had to come out as separate comb signals (`tx_take` and `rx_push`). That partly repeats the FSM's conditions.
- **Toolchain issues (now in the README):**
  - A signal named `bit` converted verbatim and broke Verilator, since `bit` is a SystemVerilog keyword; MyHDL doesn't check names against keywords.
  - `modbv(0, max=8)` without `min=0` fails conversion ("modbv object should have full bit vector range").
  - `intbv(0, max=n)` without `min=0` fails with "Signal has undefined bit width".

## PyMTL3
- **Style:** PyMTL3 has no FSM construct. States are `Bits3` constants, `@update_ff` blocks branch on the state with explicit `if s.reset`, and `@update` blocks hold the comb control. The configuration and RX entry are `@bitstruct`s, and the RX entry is built with `RxFrame(...)` inside an update block.
- **FIFO:** I used the stdlib's `pymtl3.stdlib.stream.NormalQueueRTL(T, 8)` with its recv/send val/rdy interfaces. Its timing matches: `recv.rdy = count < n`, `send.val = count > 0`, `send.msg` is a combinational register-file read, and it gates its own transfers. The tx port connects straight to the queue (`//=`).
- **Easy:** passed on the first sim run. A variable-index bit write (`s.rx_data[s.rx_count] <<= ...`) translated fine.
- **Friction:** no `and`/`or`/`not`, so comparisons need parentheses everywhere.
- **Observation:** it has the longest critical path of the four (7.6 ns against about 5 ns).
- **Toolchain issues:** none.

## ROHD
- **Style:** `FiniteStateMachine<TxState>` and `FiniteStateMachine<RxState>` with Dart enums, following the pattern of ROHD's own oven example. State `actions` are combinational and set strobes (`take`, `sendData`, `sendParity`, `sendStop`; `storeData`, `storeParity`, `complete`), with defaults in `setupActions`. A separate `Sequential` implements the datapath registers from those strobes.
- **FIFO:** I used rohd_hcl's `Fifo`. Its full/empty flags are registered and its `readData` is a combinational peek, which matches the spec once the caller gates the enables (push on `valid & ~full`, pop on `valid & ready`).
- **Why not the ready/valid queue:** rohd_hcl's ready/valid FIFO (`ReadyValidFifo`) is deprecated in favour of `ReadyValidQueue`. That queue accepts an entry while full when the head leaves in the same cycle, which the spec forbids, so I didn't use it.
- **Hard / verbose:**
  - Transitions (`events`) and Mealy `actions` repeat the same conditions, because actions can't hang off events.
  - Registers can't be assigned inside the FSM.
  - That's why ROHD has the most tokens (1554 core), although its line count is similar to the others.
- **Also:** `Fifo`'s storage register file resets every entry, so it has reset flops.
- **Toolchain issues:** none blocking; the build is about 6 s (Dart kernel compile).

## Observations for comparing HDLs
- **Library FIFOs:** Amaranth and PyMTL3 have standard-library FIFOs whose timing matches the spec as-is. ROHD's plain `Fifo` matches only with caller-side gating, and its ready/valid queue doesn't match. MyHDL has none.
- **FSM support:** only Amaranth (`m.FSM`/`m.next`) and ROHD (`FiniteStateMachine`) have FSM constructs. Amaranth's mixes transitions and register updates freely within a state. ROHD's separates them, which costs tokens. MyHDL and PyMTL3 use if/elif on state signals.
- **Area:** all four land within about 2% of each other (10194–10385 µm²) with 241–247 flops.
- **Generated Verilog:** MyHDL's is the smallest (278 lines); Amaranth's and ROHD's are around 1000.

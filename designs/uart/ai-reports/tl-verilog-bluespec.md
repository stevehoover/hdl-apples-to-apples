<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-30, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

## UART in TL-Verilog and Bluespec: Sim and Gate sim both pass in each

Both implementations passed the first RTL simulation once they compiled. The final `bin/compare uart <hdl> --no-record` run gives `sim`, `gate_sim` and `gate_sim_cg` all PASS in `build/uart/<hdl>/result.json`. Both report the same testbench counts: sent=1105 received=1045 overruns=20 parity_errors=38 framing_errors=72 false_starts=62.

I found no problems with the spec or the testbench. Nothing was committed and nothing ran in the background.

Files:
- `/home/steve/repos/hdl-apples-to-apples/designs/uart/tl-verilog/uart.tlv` (no adapter: the generated top is `uart_dut` with the spec's ports)
- `/home/steve/repos/hdl-apples-to-apples/designs/uart/bluespec/Uart.bsv` and `adapter.sv`
- Gotcha bullets added to the "Use" sections of `/home/steve/repos/hdl-apples-to-apples/toolchains/tl-verilog/README.md` and `/home/steve/repos/hdl-apples-to-apples/toolchains/bluespec/README.md`

| | TL-Verilog | Bluespec |
|---|---|---|
| Sim / Gate sim | PASS / PASS | PASS / PASS |
| Core lines / tokens | 63 / 950 | 107 / 1067 |
| Total lines / tokens | 83 / 1185 | 129 / 1222 |
| Build time | 2.56 s (service round trip) | 0.74 s |
| Generated lines | 185 | 597 (2 modules) |
| sky130 cells / area | 711 / 10339 µm² | 847 / 10778 µm² |
| Flops | 235 | 244 |
| Critical path | 5.47 ns | 4.96 ns |
| Power | 1.157 mW | 1.195 mW |

### TL-Verilog
- **Style:** one `|uart` pipeline with a single stage `@1`, containing the prescaler and two scopes, `/tx` and `/rx`.
  - TL-Verilog has no FSM construct, so each direction is sequenced by state signals updated under a when-condition.
  - **Transmitter:** a shift register (`$Frame`, start bit first, shifting in 1s) plus a count of bits left (`$Bits`, 0 means idle). These two hold the FSM state.
  - **Receiver:** a `$Busy` flag plus one 8-bit position counter `$Pos`: the bit index is `[7:4]` and the sample is `[3:0]`. Decisions happen at sample 9, by comparing the bit index against `data_bits` and parity.
  - **Majority vote:** a 2-bit history of the line, shifted on every tick.
  - **Synchronizer:** written as retiming, `$line = >>2$rxd`.
- **Reset:** the receiver's sampling state sits under `?$tick`. The transmitter's state needs reset (so `txd` is 1), so it sits under `?$step`, where `$step = tick || reset`.
- **FIFO:** not a library one. I checked `tlv_flow_lib` (public GitHub). `flop_fifo_v2` and `simple_bypass_fifo_v2` pass an entry straight through when empty (it can leave in the cycle it arrives). Their "full" also depends on whether the output drains that cycle. The spec forbids both, so I wrote a `\TLV fifo(...)` M5 macro (a `/entry[7:0]` replicated scope, head pointer and count) and instantiated it twice (9 and 11 bits).
- **Easy:**
  - The cycle-level reasoning maps one-to-one onto signals.
  - `>>2` expresses the synchronizer and `>>1` the overrun pulse.
  - A replicated scope plus `/entry[$Head]$Data` makes the FIFO compact.
  - Lowest token count of the two.
- **Hard:** there is no enum or FSM construct (states are encoded in counters and a shift register). Reset has to be threaded into the when-condition by hand.
- **Toolchain:**
  - One SandPiper error: a when-condition (`?$step`) must name a signal in the current scope, so `$step` is defined in each scope.
  - The generated code confirms that, with `--clkAlways`, state under a when-condition holds its value through a mux.
  - No warnings in the final build.

### Bluespec (BSV)
- **Style:** rules guarded by the prescaler's `tick`, with a shared enum FSM `Phase {Idle, Start, Data, ParityBit, Stop}` per direction and a `case` inside one step rule each. This matches the style of Bluespec's own RS232 UART library (bsc-contrib `Libraries/FPGA/Misc/RS232.bsv`, rules per enum state guarded by `tick`).
- **Library pieces:**
  - `mkSizedFIFOF(8)` for both FIFOs, exposed as `Put`/`Get` with `toPut`/`toGet`. `RDY` is `tx_ready` and `rx_valid`; the adapter gates `EN` with `RDY`.
  - `mkDReg(False)` for the one-cycle overrun pulse.
  - The `Config` struct is a module argument, which bsc turns into an input port `cfg`.
- **Library FIFO timing matched the spec exactly:** registered `FULL_N` (no enqueue when full, even with a dequeue that cycle), registered output valid the cycle after the enqueue, and `enq`/`deq` in the same cycle allowed.
- **How scheduling shaped the code:**
  - **Back-to-back frames** come from rule urgency: `(* descending_urgency = "txLoad, txStep" *)`. `txLoad` (guarded by the FIFO's implicit not-empty condition) wins over `txStep`'s "go idle" at the end of the last stop bit.
  - **Overrun handling is split into two rules.** Without `-aggressive-conditions` (`build.sh` doesn't pass it), an `enq` inside an `if` would put its not-full condition on the whole receive rule. So `rxStore` does the `enq` (its implicit condition) and `rxDrop` is guarded by `!rxq.notFull`. A version where the step rule itself checked `notFull` would have created a cyclic ordering against reading the registers that rule writes; I reasoned this out and did not compile it.
  - No scheduling warnings in the final build.
- **StmtFSM, tested in Bluesim:**
  - A `for` loop costs one cycle for its initial assignment and one per iteration for its increment.
  - `while` (with the update inside an `action`), `if`, `repeat`, `await` and loop back edges cost nothing.
  - So a cycle-exact sequential UART is possible (`while`/`repeat` plus `await(tick)` actions; returning to idle needs no action because the stop bit is already 1). That makes it a candidate for a `@sequential` variant. I used rules for the base, following the RS232 library.
- **Easy:**
  - The library FIFOs and their ready/valid handshakes come for free.
  - Enums, structs and `case` make the FSM readable.
  - Compiled first time, with good errors.
- **Hard:** the implicit-condition and urgency reasoning needed to get Mealy-style "drop when full" and back-to-back loading cycle-exact.
- **Toolchain:** no issues. The library `SizedFIFO.v` is copied in automatically.

### Observations for comparing the two
- **Size:** TL-Verilog's core is about 11% fewer tokens and 41% fewer lines than BSV's. BSV's `end*`/`begin` lines and per-rule headers add lines.
- **What drives the code:** TL-Verilog needed a hand-written FIFO, because its library FIFO semantics differ from the spec. BSV's library FIFO fit exactly, but its scheduling semantics (implicit conditions, urgency) dictated how the code is split into rules.
- **Generated code:** BSV's output is 3.2 times longer, with 48% of names preserved (TL-Verilog: 100%). The BSV design is about 4% larger in area, with a 0.5 ns shorter critical path.
- **Architecture affects area:** the TL-Verilog transmitter is a shift register while the BSV one is an enum FSM with a data shifter, so the area difference reflects architecture as well as language.
- **Flop count:** both implementations happen to need nearly the same number of flops (235 vs 244).

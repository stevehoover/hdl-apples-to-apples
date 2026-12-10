<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-30, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

Both UARTs pass simulation and gate-level simulation. Each passed `--sim-only` on its first run, and then the full `bin/compare uart <hdl> --no-record` run. I did not touch git. The spec and testbench look consistent; I found no problems with them.

## Clash: `designs/uart/clash/` (`Uart.hs`, `adapter.sv`)

**Status:** Sim PASS, Gate sim PASS. Results are in `/home/steve/repos/hdl-apples-to-apples/build/uart/clash/result.json`.

| Tokens | Lines |
|---|---|
| Core 1140 | Core 80 |
| Total 1435 | Total 99 |

- **Measurements:** build 13.8 s, 804 sky130 cells, 10538.9 µm², 239 flops, 368 iCE40 LUTs, critical path 5.83 ns, power 1.17 mW. With tool-inserted clock gating: 9016 µm², 0.33 mW.

**Style and constructs:**
- **FSMs:** the transmitter and receiver are classic Clash Mealy machines over ADT states:
  - `mealyB transmitter TxIdle` and `mealy receiver RxIdle`.
  - States are `data Tx = TxIdle | Sending Pos (BitVector 9)` and `data Rx = RxIdle | Receiving Pos (BitVector 2) (BitVector 9) Bool`.
- **Shared frame logic:** both machines use `data Slot = Start | Data (Index 9) | ParityBit | Stop (Index 2)`, a `Pos Slot (Index 16)` position, and pure `next`/`lastSlot`/`step` functions over the runtime `Config`.
- **Configuration:** `Config` is a record port. `data_bits` is an `Index 10` and `Parity` is an ADT with derived `BitPack`, so the 2-bit port unpacks directly.
- **FIFO, hand-written:** clash-prelude has no single-clock FIFO. Its `asyncFIFOSynchronizer` is dual-clock, so its flags lag through synchronizers, and clash-cores isn't installed. Mine is about 8 lines over `asyncRam` (combinational read), with 4-bit read/write pointers. It is polymorphic and used for both directions, with `Maybe` in and out.
- **txd:** registered by putting a `register 1` on the next-state line value returned by the Mealy function.
- **Adapter:** needed only to split the `Maybe` buses: `tx` is `{valid, data}` and `rx` is `{valid, data, parity_error, framing_error}`. The `Synthesize` annotation names every other port to match the spec.

**Easy / hard:**
- Easy: the ADT plus pure step functions map directly onto the spec's bit sequencing, and pattern guards express the receiver's decisions at sample 9 concisely.
- Haskell gotcha: a case alternative whose guards all fail falls through to the next alternative. `next` is ordered deliberately to rely on this.

**Toolchain issues:**
- `Clash.Prelude` exports `Parity`/`parity` (from `Clash.Class.Parity`), which gave "Ambiguous occurrence" errors; fixed with `hiding (Parity, parity)`.
- I added this and the FIFO note to the README.

**Observations:**
- It has the fewest flops of the two (239). The asyncRam FIFO has no output register.
- `popCount` produces a 64-bit `Int` intermediate in the generated Verilog, which Yosys optimizes away.
- 21 Verilator lint warnings (Hardcaml has 1); only 33% of names are preserved.

## Hardcaml: `designs/uart/hardcaml/` (`uart.ml`, `dune`, `dune-project`; no adapter)

**Status:** Sim PASS, Gate sim PASS. Results are in `/home/steve/repos/hdl-apples-to-apples/build/uart/hardcaml/result.json`.

| Tokens | Lines |
|---|---|
| Core 1321 | Core 138 |
| Total 1524 | Total 167 |

- **Measurements:** build 2.7 s, 1126 sky130 cells, 12385.6 µm², 299 flops, 432 iCE40 LUTs (no block RAM inferred), critical path 5.90 ns, power 1.40 mW. With tool-inserted clock gating: 11072 µm², 0.49 mW.

**Style and constructs:**
- **FSMs:** the Always DSL, with two `Always.State_machine`s sharing one state variant, `Idle | Start | Data | Parity | Stop`.
- **Per-state data:** held in separate `Always.Variable.reg`s: tick counters, bit counters, shift registers and running-parity registers.
- **Control:** `if_`/`when_`/`switch` inside one `compile` block, plus a `send state bit` helper and a shared `next_frame` block for idle and back-to-back starts.
- **Wires:** `Variable.wire`s close the loops with the FIFOs (transmit pop, receive push).
- **Library FIFO:** `Fifo.create ~showahead:true ~capacity:7`. Its timing matches the spec:
  - Registered `full`/`empty`/`q` reflect the state at the start of the cycle.
  - A write is readable only from the next cycle.
  - Writes are masked when full, regardless of a same-cycle read.
  - The capacity is RAM + 1 (the output register), hence `~capacity:7` for 8 entries.
  - I passed `Ram_style.distributed` instead of the default block RAM.
- **Ports:** typed interfaces (a nested `Config`, and an `Rx_entry` with `[@rtlprefix "rx_"]` that is also the FIFO's packed entry) give exactly the spec's port names, so the top is `uart_dut` with no adapter.

**Easy / hard:**
- Easy: the Always DSL reads like a Verilog FSM, and the library FIFO slots in unchanged.
- Two simplifications: letting the 4-bit tick counter wrap removes the per-bit resets, and making receiver decisions at sample 9 then advancing the state avoids tracking the bit boundary.
- Limitation: `State_machine` states can't carry payloads, so the design is more verbose than Clash's.

**Toolchain issues:** none. I added README notes on the FIFO's timing, capacity and cost, and on `State_machine`.

**Observations:**
- The library FIFO costs flops: 299 vs Clash's 239, for a similar FSM. The extra comes from the synchronous-read RAM register, the write-collision bypass, the output register, the fill count and the nearly-full/empty flags.
- It builds about 5x faster than Clash (2.7 s vs 13.8 s).
- 1 lint warning; 28% of names preserved.

## Files

- `/home/steve/repos/hdl-apples-to-apples/designs/uart/clash/Uart.hs`
- `/home/steve/repos/hdl-apples-to-apples/designs/uart/clash/adapter.sv`
- `/home/steve/repos/hdl-apples-to-apples/designs/uart/hardcaml/uart.ml`
- `/home/steve/repos/hdl-apples-to-apples/designs/uart/hardcaml/dune`
- `/home/steve/repos/hdl-apples-to-apples/designs/uart/hardcaml/dune-project`
- `/home/steve/repos/hdl-apples-to-apples/toolchains/clash/README.md` (gotchas added in "Use")
- `/home/steve/repos/hdl-apples-to-apples/toolchains/hardcaml/README.md` (gotchas added in "Use")

<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-30, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

## UART in Spade, Pyrope and Silice

All three implementations pass both Sim and Gate sim on the full `bin/compare uart <hdl> --no-record` flow. I found no problems with the spec or the testbench. Nothing was committed and I didn't touch git.

| HDL | Sim | Gate sim | Core tokens | Total tokens | Flops | sky130 area (µm²) | Crit. path (ns) | iCE40 LUTs | Build (s) |
|---|---|---|---|---|---|---|---|---|---|
| spade | PASS | PASS | 1441 | 1560 | 242 | 10890 | 4.97 | 400 | 1.62 |
| pyrope | PASS | PASS | 1085 | 1245 | 253 | 10815 | 7.11 | 293 | 0.08 |
| silice | PASS | PASS | 941 | 1131 | 243 | 10686 | 4.83 | 400 | 0.14 |

All three passed the testbench the first time they compiled. The compile errors on the way were all easy to fix, except Silice's false combinational loop (below).

### Spade (`designs/uart/spade/`: `src/main.spade`, `swim.toml`, `adapter.sv`)
- **Style:**
  - **State machines:** each direction's state is an enum with a payload, updated by `match` on each tick:
    - `Tx { Idle, Sending{bits, ticks, left} }`
    - `Rx { Idle, Receiving{bit, sample, votes, data, parity_error} }`
  - **Patterns:** literal fields inside patterns, e.g. `Tx::Sending$(bits: _, ticks: 15, left: 0)`. Arms are tried in order.
  - **Interface:** a `Config` struct; `enum Parity { Off, Even, Odd }`; `Option<uint<9>>` for transmit; `Option<RxFrame>` for receive.
  - **Structure:** separate `transmitter` and `receiver` entities, and a generic `entity fifo<T>`.
- **FIFO:** my own, not the library's.
  - `std::mem::fifo` is a dual-clock FIFO: its pointers go through two-flop synchronizers, so writes show up on the read side cycles later, and it reports full at 7 of 8 entries.
  - Mine is built on the standard library's `clocked_memory` and `read_memory`.
  - `std::cdc::sync2` has no reset, but the spec's synchronizer must reset to 1, so it is two plain `reg`s.
- **Easy:** enums plus `match` fit the state machines well, and the code compiled on the first try. The adapter passes `parity` straight into the `Parity` enum, because the enum's tag follows declaration order.
- **Hard:** nothing much. Forward references need `decl`, and the code is wordy: it has the most tokens of the three.
- **Toolchain:** no problems.
- **Observation:** `txd` is a mux of state registers (1 when Idle, otherwise the frame's bit 0) rather than a dedicated flop. That is cycle-identical to the spec.

### Pyrope (`designs/uart/pyrope/`: `uart.prp`, `adapter.sv`)
- **Style:**
  - **State machines:** classic 5-state enums, `enum Tx/Rx = (Idle, Start, Data, Par, Stop)`, as `reg`s updated by `match` (the documented Pyrope FSM pattern).
  - **FIFO:** a generic `mod fifo<T>`, called as `fifo<U9>` and `fifo<U11>`.
  - **Feedback:** the transmit FIFO's `pop` is computed from its own `empty` output through a `wire`.
  - **Registered outputs:** `txd` and `rx_overrun` are declared as `reg` outputs.
- **FIFO:** my own, because LiveHD has no standard library yet. On the register-array read-after-write issue from the README: `dout = mem[head]` is read before the write. With this FIFO's head/tail/count rules it doesn't matter anyway.
- **Easy:** the compiler's JSON diagnostics were clear, and builds are fast (0.08 s).
- **Hard:**
  - `tick` is a reserved word even in design code, so I renamed it `baud_tick`.
  - `reg rx_overrun` written every cycle must be declared `@[1]`; `txd`, written conditionally, is `@[0]`.
  - Case-collision warnings forced renames: `Parity` vs `parity`, and `Data` vs `data`.
- **Toolchain:**
  - A LiveHD test fixture says a loop through an instance is refused unless timing checks are turned off; here it compiled fine.
  - `lhd pyrope fmt` sorts a module's ports alphabetically and expands one-line `if`s, so I didn't apply it, matching the existing Pyrope files.
- **Observation:**
  - Pyrope has the fewest iCE40 LUTs (293) but the longest critical path (7.1 ns).
  - Its one-hot enums add flops: 253, against 242 for Spade.

### Silice (`designs/uart/silice/`: `uart.si`, `adapter.sv`)
- **Choice: always blocks, not algorithms.** Everything happens on baud ticks, which come every cycle at divisor 1, and the next bit or frame must start in the tick's own cycle.
  - Silice's documented rules make algorithm control flow cost cycles: entering a `while`, a `goto`, and returning to an enclosing loop each take one.
  - `++:` waits a fixed number of cycles, not ticks of a runtime divisor.
  - An algorithm that met the timing would be a single one-cycle `while(1)` body, which is just an always block.
  - Silice's own `projects/common/uart.si` is also written in always blocks.
  - I reasoned this from the documented rules; I didn't build an algorithm version to confirm it.
- **Style:**
  - **State:** Silice has no enums, so the state is busy flags plus counters, with a shift register for the transmit frame. Sequential (blocking) semantics are used deliberately, e.g. the two-flop synchronizer is written last in the block.
  - **FIFO:** a width-generic `unit fifo`, using `input auto din`, `sameas(din)` and `uint$widthof('din')$` for its table. Silice has no library FIFO.
- **Hard:** the FIFO instance's `empty` feeding `pop` through the parent was rejected as a false "combinational cycle through instantiated unit". Declaring the outputs `output(!)` fixes it; that syntax appears only in the error message, not in the documentation.
- **Easy:** short code. Silice has the fewest tokens of the three.
- **Toolchain:** the usual warnings about pins not declared in the framework.

### Cross-HDL observations
- Same-cycle feedback from a FIFO's outputs to its `pop` input is handled differently:
  - Spade: `decl`.
  - Pyrope: `wire`.
  - Silice: had to switch off a false combinational-loop check.
- None of the three had a library FIFO with the spec's single-clock timing.
- Area, power and depth are within about 5% across the three; Pyrope's critical path is about 45% longer.

### README notes
I added a short "Writing the uart" section, just before the Makerchip integration notes, to each of:
- `toolchains/spade/README.md`
- `toolchains/pyrope/README.md`
- `toolchains/silice/README.md`

### Files
- `/home/steve/repos/hdl-apples-to-apples/designs/uart/spade/{src/main.spade,swim.toml,adapter.sv}`
- `/home/steve/repos/hdl-apples-to-apples/designs/uart/pyrope/{uart.prp,adapter.sv}`
- `/home/steve/repos/hdl-apples-to-apples/designs/uart/silice/{uart.si,adapter.sv}`
- Results: `/home/steve/repos/hdl-apples-to-apples/build/uart/{spade,pyrope,silice}/result.json`
- Leftover scratch directories: `/tmp/uart_spade`, `/tmp/prp_try`, `/tmp/si_try2`, plus an empty `/tmp/si_try` (a safety check blocked my cleanup there; it removed nothing).

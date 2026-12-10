<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-30, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. (The OpenSTA crash on VHDL record nets it reports was then fixed in toolchains/vhdl/build.sh, so the recorded VHDL results have a critical path and power.) -->

I implemented the UART in SystemVerilog, VHDL and Veryl. Sim and Gate sim both pass in all three. VHDL has no critical path or power figure, because OpenSTA crashes on a net name in its netlist; the fix is one line in `toolchains/vhdl/build.sh`, which I wasn't allowed to edit (details under VHDL).

All three model runs give the same counts: `PASS sent=1105 received=1045 overruns=20 parity_errors=38 framing_errors=72 false_starts=62 cycles=290000`. I found no problems with the spec or the testbench. Nothing is committed.

| HDL | Sim / Gate sim | Core tokens | Total tokens | Flops | sky130 cells | Crit. path | Power |
|---|---|---|---|---|---|---|---|
| SystemVerilog | PASS / PASS | 1284 | 1498 | 242 | 698 | 4.519 ns | 1.1918 mW |
| VHDL | PASS / PASS | 1602 | 1917 | 246 | 868 | none | none |
| Veryl | PASS / PASS | 1263 | 1424 | 248 | 972 | 5.085 ns | 1.1785 mW |

**What all three share.** A prescaler produces a tick every `divisor` cycles. The transmitter and receiver are separate state machines with the same five states (idle, start, data, parity, stop). Each keeps two counters: the tick within the current bit, and the data or stop bit index. The transmitter shifts its data out and computes the parity bit when it takes an entry from the FIFO. The receiver keeps samples 7 and 8, votes at sample 9 together with the current line value, writes each data bit by its index, and finishes the frame at sample 9 of the first stop bit. Each language uses one parity function for both directions.

## SystemVerilog
- **Files:** `designs/uart/systemverilog/uart.sv`. The module is `uart_dut` itself, so there's no adapter.
- **Constructs:** `typedef enum` states and a parity-mode enum, a packed struct for the receive entry, one `always_ff` per state machine with `unique case`, and `always_comb`-style `assign`s for the start-of-frame, frame-done and vote signals.
- **FIFO:** my own `fifo` module, parameterized by width and depth. It uses pointers with a wrap bit and reads the head without a register, so an entry written in a cycle shows up the next cycle. Both FIFOs use it.
- **Easy or hard:** easy; it passed the testbench on the first run.
- **Toolchain:** no issues.

## VHDL
- **Files:** `designs/uart/vhdl/uart.vhd` and `adapter.sv`.
- **Constructs:** one clocked process per state machine (`case` on an enumerated `state_t`), a `parity_t` enumeration decoded with `'val`, and a record `rx_entry_t`. The FIFO is an entity with a VHDL-2008 generic type (`generic (type element_t; DEPTH)`): the transmit side holds `std_logic_vector`, the receive side holds the record, and the record goes in as an aggregate. Counters are `unsigned` where they wrap and `natural range` for bit indices. Flags are `std_logic` assigned with `when … else`.
- **Hard parts:**
  - VHDL-2008 doesn't allow a conditional expression in a variable's initial value; I used a conditional assignment statement instead.
  - GHDL synthesis requires constant loop bounds, so the parity loop is `for i in d'range` with `if i < n`.
  - A pure function can't read signals, so the configuration is passed in as arguments.
  - It has the most tokens of the three: entity and port boilerplate, `rising_edge`/`end if` nesting, and `when … else` to turn booleans into `std_logic`.
- **Toolchain issue (unresolved):**
  - GHDL names the nets of a record-typed port on a sub-entity with brackets, e.g. `\head[data]`.
  - OpenSTA's VCD reader reads `[data]` as a bit index and fails with "Error: stoi". So `result.json` has `critical_path_ns` and `power_mw` (and the clock-gated versions) set to null, while Gate sim still passes.
  - The PipelineC toolchain already works around this in its `build.sh` (a `perl` rename from `\sig[field]` to `\sig.field`). The same line in `toolchains/vhdl/build.sh` would fix it.
  - I checked by hand: with the netlist and VCD renamed, OpenSTA runs cleanly, giving worst slack 5.085 ns (critical path about 4.92 ns) and power about 1.207 mW.
  - I kept the record-typed FIFO rather than pack the record into a vector. That would avoid the crash, but it's the less natural VHDL.

## Veryl
- **Files:** `designs/uart/veryl/` with `src/uart.veryl`, `Veryl.toml` and `adapter.sv`.
- **Constructs:** `enum TxState` / `RxState` / `Parity`, a `struct RxEntry`, `always_ff` with `if_reset`, `case` on the enum, `inside`, and `if ? :` expressions. Veryl has no dedicated state-machine construct.
- **FIFO:** the standard library's `$std::fifo` for both directions, with `TYPE: RxEntry` on the receive side. I read its source first:
  - Its flags are registered but computed from the next count, so they match the spec's start-of-cycle full and empty.
  - It has an output register plus 7 memory words, giving 8 entries, and no same-cycle bypass.
  - It ignores a push when full and a pop when empty.
  - Its timing matches the spec, so I didn't write my own.
- **Build glue:** standard-library modules are emitted under `dependencies/`, and `build.sh` only copies `target/*.sv`. `Veryl.toml` therefore uses a bundle target (`{type = "bundle", path = "target/uart.sv"}`), which writes the design and the three standard-library modules it uses into one file. Generated lines (707) include that library code.
- **Lint and resets:** `veryl check` (not `veryl build`) warns `missing_reset_statement` for every register written in an `if_reset` block but not reset there. To be lint-clean I reset all state-machine registers, adding about 10 lines and a few reset flops. The existing riscv Veryl implementation ignores this lint. The code is formatted with `veryl fmt` and passes `veryl check`.
- **Other:** `if_reset || tick` is a syntax error. Writing it was close to SystemVerilog, and it passed the testbench on its first run.

## Observations for comparing HDLs
- Core tokens are about the same for Veryl (1263) and SystemVerilog (1284), even though Veryl writes no FIFO and spends tokens on resets. VHDL is about 25% larger (1602).
- Veryl is the only one of the three with a usable standard-library FIFO. It costs more cells than the plain FIFOs in the other two (972 vs 698 sky130 cells; 248 flops including the registered flags and output register). Its critical path is longer than SystemVerilog's (5.085 vs 4.519 ns).
- VHDL's generic type let one FIFO entity hold both a vector and a record. SystemVerilog needed a width parameter and a `$bits` / packed-struct cast; Veryl's standard library takes a `type` parameter.
- GHDL's netlist is the largest generated output (1553 lines) and infers both FIFOs as RAMs.

## Other files touched
I added concise gotchas, in the existing Use sections, to `toolchains/vhdl/README.md` (the record-port naming crash and its fix, generic types, pure functions, loop bounds) and `toolchains/veryl/README.md` (bundle target for the standard library, `$std::fifo` timing, the reset lint, `if_reset` syntax). I made no SystemVerilog toolchain changes.

Files are in `/home/steve/repos/hdl-apples-to-apples/designs/uart/`:
- `systemverilog/uart.sv`
- `vhdl/uart.vhd`
- `vhdl/adapter.sv`
- `veryl/src/uart.veryl`
- `veryl/Veryl.toml`
- `veryl/adapter.sv`

Results are in `/home/steve/repos/hdl-apples-to-apples/build/uart/<hdl>/result.json`.

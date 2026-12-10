<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-30, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

## UART in PipelineC and Filament: both pass Sim and Gate sim

Both implementations passed `bin/compare uart <hdl> --no-record`, each on its first simulation run. The figures below are from `build/uart/<hdl>/result.json`. Nothing was committed and git wasn't touched.

| HDL | Sim | Gate sim | Core tokens (lines) | Total tokens (lines) | Build | Generated | sky130 cells / area | Flops | Power (tool-gated) |
|---|---|---|---|---|---|---|---|---|---|
| pipelinec | PASS | PASS | 1244 (170) | 1419 (194) | 25.3 s | 8,278 lines | 842 / 10,395 µm² | 239 | 1.17 (0.28) mW |
| filament | PASS | PASS | 3358 (186) | 3718 (216) | 0.3 s | 3,970 lines | 782 / 9,991 µm² | 234 | 1.14 (0.29) mW |

The testbench reported `PASS sent=1105 received=1045 overruns=20 parity_errors=38 framing_errors=72 false_starts=62` for both.

Files:
- `/home/steve/repos/hdl-apples-to-apples/designs/uart/pipelinec/uart.c` and `adapter.sv`
- `/home/steve/repos/hdl-apples-to-apples/designs/uart/filament/uart.fil` and `adapter.sv`
- Gotchas added to `/home/steve/repos/hdl-apples-to-apples/toolchains/pipelinec/README.md` and `/home/steve/repos/hdl-apples-to-apples/toolchains/filament/README.md`

### PipelineC
- **Style: the per-cycle MAIN function, not the derived FSM (`__clk()`).**
  - The MAIN body is one clock cycle: `static` locals are registers, and each direction is a C `enum` state machine written as `if`/`else` chains (the C subset has no `switch`). States are TX_IDLE/START/DATA/PARITY/STOP and the same five for RX.
  - This is the style of PipelineC's own reusable UART MAC (`include/uart/uart_mac.h`).
  - I rejected `__clk()` because its cycle timing depends on how the compiler groups states and on the FSM's call handshake (input_valid/output_ready). This spec is cycle-exact per tick, with FIFOs shared with per-cycle host logic and frames that must run back to back with no gap. The author's own `__clk()` UART examples are approximate (they use a "cheat cycle" to stay ahead of the receiver).
- **Library FIFO: not used.** `fifo.h`'s `FIFO_FWFT` wraps raw VHDL with a registered output stage. A written entry only becomes visible 2 cycles later, the FIFO holds DEPTH+1 entries, and the C macro has no reset. So I wrote a `DECL_FIFO(name, T)` macro in the library's `SKID_BUF` style: an 8-entry FIFO with valid/ready handshakes whose outputs show the state at the start of the cycle. It is used for both FIFOs (9-bit TX entries, and an RX struct `rx_frame_t`).
- **Constructs used:**
  - `#pragma FEEDBACK tx_take` (the library's handshake idiom), so the TX FSM can decide the FIFO pop after reading the FIFO's outputs.
  - Struct config and stream ports; reset written as ordinary logic.
  - Parity is accumulated with XOR as bits go out or come in.
- **Easy:** C's sequential semantics read naturally for the FSMs, and the code is close to SystemVerilog `always` style.
- **Hard or surprising (toolchain issues):**
  - VHDL is case-insensitive, so the enum constant `RX_DATA` and the variable `rx_data` clashed. Only GHDL caught it, with an error deep in the generated code ("cannot match function rx_state_t_to_slv"); added to the README.
  - GHDL now turns struct arguments and return values into one port per field, nested ones too (`\uart_cfg.divisor`, `\uart_return_output.rx.data.data`). The README had said they become vectors; corrected.
  - Build takes ~20–25 s because PipelineC elaborates a C model of each operator, including array reads and writes of the struct FIFO entries.
  - One harmless warning: "Unclear output type for integer promoted bitshift" on `(uint9_t)v << rx_bit`.

### Filament
- **Style:** the same as the ring and RISC-V. Everything is in `['G,'G+1]`, invoked every cycle (`<'G: 1>`), with state in trusted `ContPrev` primitives and a netlist of primitive instances (`Mux`, `Add`, `Eq`, `Lte`, ...).
- **No FSM construct:** the only state machines Filament has are the ones it generates for an event's static schedule (`'G+k`). This UART's sequencing depends on run-time data: a tick every `divisor` cycles, plus FIFO and line state. So each direction is a busy flag plus tick and bit counters, with next-state logic as mux chains.
  - The frame layout is an index: 0 = start, then data, parity, stops. Its bounds (`payload_end`, `frame_end`) are computed from the config inputs.
  - The receiver's majority vote is `Mux(sample7 ^ sample8, line, sample7)`.
- **Library FIFO: none exists** (`primitives/` has no FIFO). I wrote a parameterized `Fifo[W]` component, used for W=9 and W=11. It has 8 entries with write-enable muxes and a recursive `Pick[W,K]` mux tree for the read. Small helper `Is[W,V]` compares against a constant.
- **Register reset:** primitives reset only to 0 or `'x`, so `txd` and the two synchronizer flops store their complement. Added to the README.
- **What the types check here:**
  - Widths of every connection, symbolically for every `W` in `Fifo[W]`.
  - Bundle index bounds in `Pick`, with the `assume N == pow2(K)` hint.
  - That every port is driven and every instance is used within its delay.
  - The availability intervals are all the same one-cycle interval, so that check is trivial.
- **What they can't check:** none of the protocol timing (16 ticks per bit, the sample-9 decision, back-to-back frames, the one-cycle-late overrun flag) or the FIFO full/empty semantics. All of that is data-dependent and lives in feedback through `ContPrev`, whose behavior is trusted Verilog.
- **Easy:** fast, precise compiles (~0.3 s), and it type-checked on the first try.
- **Hard:** verbosity. Every gate and constant is a named instance, so core tokens are 2.7x PipelineC's (3358 vs 1244). No toolchain problems this time.

### Observations for comparing HDLs
- **Size:** for nearly the same hardware (234 vs 239 flops, ~10k µm² of sky130 area, critical path ~5.2 ns, depth 14), Filament's core is 2.7x PipelineC's in tokens.
- **Build time:** PipelineC builds ~80x slower (25 s vs 0.3 s) and generates 2x as much Verilog (8.3k vs 4.0k lines).
- **State machines:** neither language offers a usable FSM construct for a cycle-exact, tick-driven FSM.
  - PipelineC's `__clk()` feature exists but doesn't give cycle-for-cycle control around shared per-cycle state.
  - Filament's types don't reach data-dependent control at all.
- **FIFOs:** neither standard library had a FIFO with the spec's timing. PipelineC's has a different latency and capacity; Filament has none.

For the spec's own checks: neither implementation found any problem with the spec or the testbench.

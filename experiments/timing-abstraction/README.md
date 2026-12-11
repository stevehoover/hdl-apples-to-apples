# Experiment: which languages are truly timing-abstract?

**The criterion**: a statement (a computation assigning a value) can be moved from one pipeline stage to another,
bounded only by its inputs' and its consumers' timing, with a guarantee that the system's behavior (every output,
cycle for cycle) is unchanged, and with no other edit (consumers, declared depths, interfaces).

Each language with pipeline or scheduling constructs got a small pipeline (a computed value, a consumer stages
later, an accumulator fed back across stages, outputs), and each move was simulated against the unmoved version on
the same stimulus and diffed: later, earlier, past a consumer or before an input, with feedback and relative or
absolute stage references, and across the pipeline's end. The classes:

- **(A) Invariant by construction and checked**: legal moves keep every output; illegal ones are errors.
- **(B) Invariant for feed-forward values**, with named exceptions (feedback, absolute references, declared depth);
  checked or not.
- **(C) Checked, but re-aligned by hand**: the compiler rejects a misaligned move, and the designer edits the delays.
- **(D) Scheduled by the compiler**: the function is preserved and the latency changes (transactions preserved only
  behind latency-insensitive interfaces).
- **(E) No support**: registers placed by hand (fixed-latency helpers at most).

| Language | Class | Decisive evidence |
|---|---|---|
| TL-Verilog | A (language) | Every move kept all outputs, incl. `>>1` feedback, `<<1`, cross-pipeline `$ANY`; every illegal move an `EARLY-USE` error; no declared depth |
| Clash | A (library style) | `DSignal`/`delayI`: one annotation edit per move, illegal moves type errors; feedback only via the experimental `antiDelay`; latency in interface types; plain `Signal` code is E |
| Spade | B, checked | Feed-forward, `stage(±N)` and static-pipeline registers kept outputs; label references and dynamic-pipeline registers changed silently; depth edits at every `inst(N)` |
| SpinalHDL | B, checked (library) | Pipeline API moves kept outputs; illegal moves elaboration errors; feedback by hand; absolute `n(k)` references silent |
| ROHD | B, unchecked (library) | `Pipeline` moves kept outputs; a move past the consumer read an undriven signal silently |
| Silice | B, unchecked | Trickled values kept outputs; illegal moves and `^=`/`v=` feedback (read by cycle, not transaction) changed outputs silently |
| Pyrope | C | Cycles tracked per value and mixes rejected; a move edits `stage[N]` on both sides; cross-stage feedback rejected; a checker hole for conditions |
| Filament | C | Timeline types reject misaligned moves; `Delay` chains re-aligned by hand; `some L` interfaces let latency change propagate |
| XLS | D | No designer placement; rescheduled procs kept transactions, latency 0-3 cycles; fixed-latency `fn`s break hand-aligned consumers silently |
| Kanagawa | D | Scheduled, with `stages<N>`/barriers; splitting an accumulator's read and write across stages changed results silently |
| PipelineC | D / E | Stateless `MAIN`s re-pipelined with latency at the ports; `AUTOPIPELINE` in stateful code changed the function silently; clock-by-clock code is E |
| DFHDL | E (as built) | The dataflow domain's `.pipe` lowers to a plain register, unbalanced (D intended, not implemented) |
| Others | E | Chisel, Amaranth, Bluespec, Hardcaml, MyHDL, PyMTL3, Veryl, VHDL, SystemVerilog: fixed-latency helpers at most |

Per-language write-ups (tool versions, the code excerpts that matter, results, caveats): `<hdl>.md`, `others.md`.
The experiments' sources were scratch and aren't kept; each write-up shows the pipeline and the moves.

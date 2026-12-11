# Spade: is it truly timing-abstract? -> (B)/(C): feed-forward and relative references invariant; labels, depth, stalls not

Tools: Spade v0.20.0 (tools/spade via `swim --override-compiler`), Verilator 5.055. Same 200-cycle LFSR stimulus
per variant (random `valid`/`data`/`stall`, `rst` 4 cycles); tuple output dumped per cycle, diffed per field.
Scratch: /tmp/a2a-ta/spade (`gen.py` places statements in stages; `variants*.sh`, `dyn.sh`; `out/*.trace`).

Base (`pipeline(4)`; stage numbers per statement were varied):
```
pipeline(4) top(clk: clock, rst: bool, valid: bool, data: uint<8>) -> (uint<16>, uint<16>, uint<8>, uint<16>, uint<16>) {
        let sq: uint<16> = data * data;                                          // S
    reg;    reg(clk) acc: uint<16> reset(rst: 0) = if valid { trunc(acc + sq) } else { acc };   // F (reg in pipeline)
            reg(clk) prev_sq: uint<16> reset(rst: 0) = sq;                       // P (previous transaction's sq)
            let peek: uint<8> = stage(-1).data;                                  // R (relative reference)
    reg;    'mid
    reg;    let lab: uint<16> = stage(mid).sq;                                   // L (label reference)
            let res: uint<16> = trunc(sq + prev_sq);                             // C (consumer)
    reg;    (res, acc, peek, lab, sq)
}
```

## Results (static pipeline)
1. **Later**: S 0->1, 2; F 1->2, 4 (output stage); P 1->3; R 1->2, 4; C 3->4; all of F,P,R,C at 4: **identical**.
2. **Earlier**: F 1->0; P 1->0; C 3->1: **identical**.
3. **Past a consumer**: an error, but via lexical scoping: P after C -> `error: Use of undeclared name prev_sq`; S 3
   with `stage(mid).sq` -> `Use of undeclared name tp::sq`; R to stage 0 -> `Pipeline references cannot refer to
   negative stages, inferred -1`.
4. **Relative references and registers**: `reg(clk)` inside a pipeline is transaction-aligned: F (accumulator) and P
   moved over stages 0-4: identical (a register in stage s, read in s' >= s, is delayed s'-s, so it sees the same
   transactions). `stage(-1).x` (next transaction) and `stage(+2).res` (two transactions older) are offsets from the
   statement's own stage, so they move with it: R 1->2/4, `back = stage(+2).res` 1->2: identical; out of range
   (`stage(+2).res` from 0 with `res` at 3, or `res` moved to 4) -> `Use of undeclared name res`.
   **Label references are absolute**: moving `lab = stage(mid).sq` 3->2 or 3->4 **compiles and silently changes**
   `lab` on 197-198/200 cycles (it reads the transaction one younger/older: the trace equals the base's shifted one
   cycle). So any statement containing `stage(label).x` (the riscv core's `stage(ex).redirect`, `stage(wb).write`)
   changes meaning when moved, unless the label moves with it.
5. **Depth/interface**: moving past the last stage needs a new `reg;` and `pipeline(5)` (else `Pipeline depth mismatch.
   Expected 4 got 5`), which delays every output a cycle, and every `inst(4) top(...)` must become `inst(5)` (else
   `Pipeline depth mismatch ... tp::top has depth 5`). Checked, but consumers are realigned by hand: (C) at the boundary.
   `wire` parameters aren't pipelined: `let rw = w;` (`wire w: uint<8>`) moved stage 1->2 changed all 200 cycles
   (same for `set` on ports: they are the interface timing).

## Dynamic pipeline (`reg[!stall];` between stages 1 and 2; output 3; `stage.valid` exported)
- Feed-forward S moved 1->2 across `reg[!stall]`: **identical on every cycle**.
- Registers moved across it (F, P at 1 vs 2/3, compared on valid output cycles only): with guard `if valid`:
  `res` differs on 35/133 valid cycles and `acc` on 125/133; `valid && stage.valid`: same; `valid && stage.ready`:
  `acc` 125/133 (P is idempotent, so `res` survives); `valid && stage.valid && stage.ready`: identical. A
  register updates every cycle, so above the conditional reg a stalled transaction repeats, and below it a bubble
  (holding the last transaction's values) repeats; only the full guard counts each transaction once. The compiler
  accepts all versions; the docs give no guard rule and call dynamic pipelines experimental.

## Classification
**(B) invariant for feed-forward values, plus relative stage references and registers in static pipelines**, checked
for use-before-availability (errors). Breaks it, silently: `stage(label).x` references (absolute stages); registers
moved across a `reg[cond]` unless guarded by `stage.valid && stage.ready`; `wire`/`set` ports. Crossing the pipeline
boundary is **(C)**: depth is declared and checked at every `inst(N)`, so latency and consumers change by hand.
Language-level (compiler), not library; placement is manual (no scheduler).

Docs: https://docs.spade-lang.org/pipelines_hw.html ("refer to a registered version", depth = latency, `inst(N)`);
https://docs.spade-lang.org/reference/dynamic_pipelines.html (`stage.ready`/`stage.valid`, upstream disable,
experimental); the stage-reference page "has not been written yet", so those semantics are from experiment.

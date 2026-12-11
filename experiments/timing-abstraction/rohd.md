# ROHD: timing abstraction (experiments)

**Classification: (B), unchecked**, library-level (`Pipeline` in package:rohd, ROHD 0.7.6, Dart 3.14.1). For
feed-forward values, and for feedback written with relative stage references (`p.get(x, 1)`), moving a statement
to another stage function keeps every output identical with no other edit. Nothing checks a move, though. An
illegal move (a read before the value is assigned) elaborates silently and reads an undriven signal: X in 4-state
simulation, plausible numbers in 2-state. Absolute references (`p.getAbs`) silently change behavior.

Testbed (/tmp/a2a-ta/rohd/src/pipe.dart): `Pipeline(clk, stages: [stage0, stage1, stage2])`, so the outputs come
after 3 flops. Each stage returns the `Conditional`s for the statements placed there:
```dart
List<Conditional> stage(PipelineStageInfo p, int i) => [
  if (i == sS) p.get(c) < p.get(a).zeroExtend(16) * 3 + 1,                           // S
  if (i == sE) p.get(e) < (p.get(c) ^ (xref ? p.getAbs(c, 2) : prev(p, c))),
  if (i == sA) p.get(acc) < prev(p, acc) + p.get(c),
];
Logic prev(p, x) => pipedReset ? mux(p.get(rst), Const(0, width: 16), p.get(x, 1)) : p.get(x, 1);
```
`p.get(x, 1)` is x at the next stage: the previous transaction's value when every cycle is a transaction. Outputs
are `pipe.get(c)` etc.; the same Verilator testbench and diff as the other languages. The base matches SpinalHDL's
base exactly.

1. **Later** (S stage 1->2): elaborates, outputs identical in every cycle after reset. The differences are only while
   reset is asserted (unreset flops).
2. **Earlier** (S 1->0; or S, E and A all in 0): the same.
3. **Past a consumer** (S in stage 2, E/A in 1) or **before an input** (E/A in 0, S in 1): **no error or warning**.
   Every pipeline signal exists at every stage, and its stage-0 input is the original, undriven `Logic`
   (`assign c_stage0_i = c;`). So E and ACC read garbage: `xxxx` forever under Icarus; under Verilator 0 or stale
   values (e.g. o_e = 0x0283 where it should be 0x008d).
4. **Feedback.**
   - Relative `p.get(acc, 1)` / `p.get(c, 1)`: moving E and A stage 2->1 gives IDENTICAL outputs, both with `rst`
     carried as a pipeline signal and with `Pipeline(reset:)`. The global variant matches only because it resets
     every in-flight payload to 0, so the extra or missing transactions accumulated at reset are zeros.
   - The absolute `p.getAbs(c, 2)` (correct at stage 1), moved to stage 0, elaborates and silently computes C ^ C two
     transactions back.
   - `p.get(x, +1)` means "previous transaction" only without stalls or bubbles. With `stalls:` or
     `ReadyValidPipeline` bubbles, the designer must handle it.
5. **Depth**: the depth is the length of the `stages` list. Adding a stage function delays every output by exactly 1
   cycle (otherwise identical), changing interface timing. The output "stage" accepts no logic (it's
   `(p) => []`), so a statement can't be moved to the stage the outputs are read at.
   `ReadyValidPipeline` gives a latency-insensitive boundary, but cycle timing still changes.

Caveat: within a stage, statement order matters (`Combinational.ssa`), so a read listed before the write in the same
stage sees the stage input, again silently.

Docs: pipeline.dart (rohd-0.7.6/lib/src/modules/pipeline.dart). "Any signal referenced in a stage via the
[PipelineStageInfo] will automatically be included in the entire pipeline"; "`p.get(x, -1)` will access the value of
`x` at the output of one stage prior"; `getAbs` "Returns the output of [identifier] at the specified absolute
[stageIndex]". ROHD docs: intel.github.io/rohd-website/docs/pipelines/.

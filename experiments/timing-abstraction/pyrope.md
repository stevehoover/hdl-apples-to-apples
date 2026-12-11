# Pyrope: timing abstraction (experiments)

LiveHD `lhd` c28a3f533 (2026-11-27); docs checkout af48685 (2026-12-02). Scratch: /tmp/a2a-ta/pyrope.

**Classification: C (checked; the designer re-aligns by hand).** A value's cycle is a type computed from the
`stage[N]` delays along its dataflow, not from where the statement sits, so "moving" S means moving flops across
it: edit the `stage[N]` count on its input *and* on its output (or add/remove `reg`/`past[n]` in a `pipe` body).
Done consistently, consumers and the interface are untouched and outputs are identical; any inconsistent move is a
compile error ("mixes values at different cycles"). Cross-stage feedback can't be written with checks on (needs
`::[timecheck=false]`, which turns off all checks, and then moves are silent changes). Retiming (`retime`, tool
choice of `pipe[A..B]` depth) is documented but not implemented.

Pipeline under test (`mod pp(x:U8, v:Bool) -> (y:U8@[5], acc_o:U16@[4])`):
```
stage[1] a1 = x;  wrap const b:U8 = a1 + 1;  stage[1] b2 = b;  const c = b2 ^ 0x5a  // S at cycle 2
stage[2] c4 = c;  stage[3] a4 = a1;  stage[3] v4 = v1;  wrap const d:U8 = c4 + a4  // consumer, cycle 4
stage[1] y = d;   reg acc:U16 = 0;  if v4 { wrap acc = acc + d };  acc_o = acc
```
1. **Later**: `stage[2] b3 = b; const c = b3 ^ 0x5a; stage[1] c4 = c` (cycle 3), or `stage[3] b4 = b; const c4 =
   b4 ^ 0x5a` (cycle 4): compile, identical cycle for cycle. Editing only one side, `const c = past[1](b2) ^ 0x5a`
   or `stage[3] c4 = c`: error `mixes values at different cycles ((5,5) vs (4,4)) at a sum cell`.
2. **Earlier**: `const c = b ^ 0x5a; stage[3] c4 = c` (cycle 1): identical. Before an input is inexpressible (a
   value's cycle is derived from its operands; "There is no future-cycle read in synthesizable code").
3. **Past the consumer** (c lands at 5, `d` at 4): compile error (same message). Not silent.
4. **Feedback.** Any read of a later-cycle value in an earlier cycle is rejected: `reg p; p = d` (or
   `if v4 { p = d }`, or `p = p ^ d`) read by S at cycle 2: `mixes values at different cycles ((2,2) vs (4,4)) at a
   xor cell`; `past[1](b2)` mixed with `b2` likewise ((2,2) vs (3,3)), so even "previous transaction's value" isn't a
   relative reference. `p@[]` on the use doesn't opt out (still the error), contrary to 06c's "Use the empty forms
   (`stage[]`, `x@[]`) when you deliberately want to skip one of those checks". With `::[timecheck=false]` it
   compiles, and moving S one cycle either way changes every later output silently.
   A same-stage state register works as a relative reference: `reg pb; c = b2 ^ pb; stage[2] v2 = v; if v2 { pb =
   b2 }`, moved to cycle 3 or 1 together with its condition's `stage[N]`: identical. **Checker hole**: written as
   `if v { pb = b2 }` (v at cycle 0, or `v1` at 1, guarding a cycle-2 write) it compiles with no diagnostic, the
   Verilog uses the un-delayed `v` as the enable, and moving S changes outputs silently. (06b says "A condition
   computed at an earlier stage than the values it guards is delayed to them"; this build doesn't, at least not
   without a `stage[N]` inside the `if`.)
   Moving the accumulator to cycle 5 (`stage[1] d5 = d; stage[1] v5 = v4; if v5 {...}`): error `'acc_o' ... lands at
   cycle(s) (5,5) but (4,4) is declared at the interface`; a state register's output cycle is its home stage.
5. **Depth / interface.** `mod` outputs declare `@[N]`; changing any output's landing cycle is an error until the
   interface is edited. In a `pipe[N]` body the compiler pads outputs up to N, so internal stage placement doesn't
   reach the interface: a comb body (`pipeB`) and one with explicit stage `reg`s (`pipeA`) called via `stage[4] d =
   core(x)` give identical outputs; adding a `reg` before S alone is an error (`(3,3) vs (2,2)`), fixed only by
   re-aligning the consumer by hand (`past[1](r1)` to `past[2](r1)`); exceeding N is `output 'd' ... lands at stage
   5, pipe declares 4`.

Caveats: equality is for all transactions entering after reset; `stage[N]` flops have no reset while `reg`s do,
so the first pipeline-depth cycles after reset (no valid transaction) can differ between spellings. LiveHD places
the logic before the flops of a `stage[N]` (no retiming: 06c "LiveHD does not retime yet"; `retime` attribute
"parses, but nothing lowers it"). The repo's own Pyrope designs (riscv etc.) use hand-placed `reg`s at `@[0]`
(category E style), not `stage[N]`.

Docs: docs/pyrope/06c-pipelining.md (`stage[N]`, `@[N]`, stage inference: "The compiler pads only at outputs, never
internally"; Retiming TBD), 06-functions.md "Cycle rules for `mod` outputs", 06b-instantiation.md (token/condition
delay), 04b-attributes.md "timecheck".

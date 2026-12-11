# Silice: timing abstraction (experiments)

Silice 1.0.11 '620487d' (master 2026-06-18). Scratch: /tmp/a2a-ta/silice (template + `run.py`/`run3.py`, Verilator).

**Classification: B, unchecked.** A statement whose operands are pipeline variables assigned (captured) in
earlier stages can be moved to any stage between its inputs and its consumers with no other edit, and every output
is identical cycle for cycle. But nothing is checked: moving it before an input or past a consumer compiles silently
(no error, no warning) and changes behavior, and feedback (a variable written in a later stage and read in an earlier
one, with `=`, `^=` or `v=`) and unstaged reads (ports, unit variables not assigned in the pipeline) are
cycle-relative, not transaction-relative, so moving their readers silently changes behavior.

Pipeline under test (always-block pipeline; the algorithm `while(1){...->...}` form gave the same results):
```c
a = x;  ->  b = a + 1;  ->  c = b ^ 8h5a; /*S*/  ->  /*empty*/  ->  d = c + a;  ->  y = d; if (vld) {acc = acc + d;}
```
Stimulus: 40 cycles of LFSR data, valid `v` random after reset; outputs `y`, `acc_o` diffed after reset release.

1. **Later** (S to stage 3, or stage 4 just before `d = c + a`): compiles, identical. Silice trickles `b` and `c`
   automatically (`_q___pip_7_1_3_c <= _d___pip_7_1_2_c` in the output).
2. **Earlier** (S to stage 1, after `b = a + 1`): compiles, identical.
3. **Illegal moves are silent.** S in stage 0 (before `b` is assigned), or after `d = c + a` in stage 4, or in
   stage 5: all compile with no diagnostic; outputs differ from the first post-reset cycle (S then reads the
   register `b`/`c` written by other transactions). Same for moving `a = x;` (a port read) from stage 0 to stage 1:
   it silently captures the next transaction's `x` (outputs shift by one transaction).
4. **Feedback / relative references.** Silice has no transaction-relative reference (no `>>1`); feedback is a
   variable written in a later stage and read earlier. With `p = d;` (or `p ^= d;`, `p v= d;`) in stage 5 and
   `c = b ^ p;` at stage 2, moving S to stage 1 or 3 compiles and changes every later output (S now sees the `d`
   of a different transaction: the read is "the value now", not "the value N transactions ago"). The docs define
   `^=`/`v=`/`vv=` by cycle visibility ("all stages see the new value of b within the same cycle", ...).
   Moving a state update that is fed by moved values is fine: `if (vld) {acc = acc + d;}` in stage 4 (right after
   `d`) or stage 5, with `acc_o = acc` read in stage 5, is identical (the stage-4 `acc` trickles to stage 5).
   Without the valid guard it differs by one constant `d`: the always-block pipeline runs during reset, so the
   garbage transaction in flight at reset release is accumulated by one placement and not the other.
5. **Nothing else to edit, but no declared depth either.** Depth is the number of `->`; adding a stage (S in a new
   stage between 2 and 3) compiles and delays `y` and `acc_o` by a cycle (tested): there is no interface latency
   to check against, so the change is silent. Outputs and unit-level variables read outside the pipeline are
   unstaged.

Caveats:
- Cycle-for-cycle equality held from reset release on in all legal moves (pipeline flops aren't reset; Verilator
  zero-initializes them). During reset itself `y` differed in 2 cycles (reset-time contents).
- Behavior is preserved only for values that are assigned within the pipeline. The language gives no way to say
  "this variable is staged" vs. "this is a register", so the distinction is in the designer's head.
- `stall` (algorithm pipelines) and multi-cycle stages (`++:`) weren't exercised.

Docs: learn-silice/Documentation.md, "Pipelines" ("simply assign a variable and it will be passed to the subsequent
stages ... *captured* at stage 0 and *trickles down*"), "Special assignment operators" (`^=`, `v=`, `vv=`: cycle
visibility; "Silice will issue an error" only for contradictory assignments), "Pipelines in always blocks".

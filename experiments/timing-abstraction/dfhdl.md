# DFHDL: timing abstraction (experiments)

**Classification: (E) as implemented in DFHDL 0.23.3** (Scala 3.8.4). The intent is (D), language-level: the
dataflow (DF) domain is meant to be timing-agnostic, with `.pipe` as a non-functional latency marker that the
compiler balances and schedules. In 0.23.3, though, DF-to-RT lowering (`ToRT`) just rewrites every `.pipe` into a
state register (the same as `.prev`), with no path balancing and no valid/bubble handling. So pipeline registers
are placed by hand. Moving a statement across one shifts the timing of everything downstream, and an unbalanced join
silently changes function. The DF domain has no stages, so no illegal move is ever reported.

Testbed (/tmp/a2a-ta/dfhdl/src/Pipe.scala, one `DFDesign` per variant). Stages exist only as `.pipe`s, and the
base has the same 3-cycle timing as the other languages:
```scala
val c  = a.pipe.resize(16) * 3 + 1          // S: one pipe on its input = "stage 1"
val c2 = c.pipe                              // stage 2
val e  = c2 ^ c2.prev(1, 0)                  // E: previous token's c2
acc := acc.prev + c2                         // A: acc = UInt(16) <> VAR init 0
o_c := c2.pipe; o_e := e.pipe; o_acc := acc.pipe
```
Each variant is simulated (Verilator, same stimulus) and diffed, then checked for a constant cycle shift.

1. **Later** (S's input `a.pipe` -> `a.pipe(2)`, consumers unedited): compiles. o_c and o_e are the same sequences
   **1 cycle later** (function kept, latency +1). o_acc is also shifted, plus a constant offset (see 4). Nothing re-aligns the consumers or the interface.
   **Retiming instead** (S's pipe moved from its input to its output, `(a.resize(16)*3+1).pipe`): o_c and o_e are
   identical. o_acc differs by a constant (see 4).
2. **Earlier** (`a` unpiped): outputs 1 cycle earlier (o_acc again shifted, plus an offset).
3. **Past a consumer / before an input**: there are no stages to violate, so no check exists. The equivalent mistake
   is an unbalanced join, and that is silent:
   `o_c := c + c.pipe` simulates identical to `c + c.prev(1, 0)` and differs from `c + c`. In DF token semantics
   `.pipe` shouldn't change which token is joined.
4. **Feedback.**
   - `.prev` is relative to the value it's applied to. Moving E and A to stage 1 and moving their pipes to the
     outputs (`o_acc := acc.pipe(2)`, an edit to the consumers) gives IDENTICAL outputs.
   - Moving them by dropping only `c2`'s pipe (outputs unedited) makes every output 1 cycle early.
   - The pipes' initial values are bubbles (`?`), and `.prev` state consumes them as data. So o_acc is `xxxx` forever
     in 4-state simulation (Icarus), in the base and in every variant. In 2-state, the accumulated garbage depends on
     where the pipes are, which is why retiming S changed o_acc by a constant.
5. **Depth / interface**: output latency is the number of `.pipe`s on each path, so any pipe added or removed on a
   path to an output changes interface timing. The interface has no valid/ready (`ToRT` ignores them), so latency
   changes can't be hidden from the consumer.

Caveats: in the RT domain (`RTDesign`, `.reg`/`VAR.REG`, what this repo's DFHDL designs use) registers are
explicitly placed and nothing moves. That is also (E).

Docs:
- ToRT.scala (v0.23.3) replaces `History(op = HistoryOp.Pipe)` with `op = HistoryOp.State` and changes `DomainType.DF`
  to `RT`. Its comment: "//TODO: this is a very basic implementation. Needs to handle valid, ready and stall."
- core DFVal.scala: `pipe` creates a History alias whose init is a bubble ("pipe always has a bubble for
  initialization").
- docs/intro/technology: dataflow is "free from the rigid timing of clock cycles, granting compilers ... greater
  flexibility to schedule operations and effectively pipeline the design"; DF "introduces unique language constructs
  ... for each register type", letting the compiler tell functional registers from implementation ones.
- The repo's toolchains/dfhdl/README.md ("Dataflow domain") describes the same.

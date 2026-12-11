# SpinalHDL: timing abstraction (experiments)

**Classification: (B)**, library-level (`spinal.lib.misc.pipeline`: `Node`/`StageLink`/`Payload`/`Builder`),
SpinalHDL 1.15.1 (Scala 2.13.16). Feed-forward `Payload`s are invariant and checked: the `Builder` registers a
payload from the node that assigns it to every later node that reads it, so moving the assignment to another node's
`Area` needs no other edit, and illegal moves fail elaboration. There is no relative (transaction) reference. Feedback
is built by hand from registers, and keeps its behavior only if the designer writes it node-relative *and* carries
reset down the pipe as a payload. A global reset or an absolute node reference changes behavior silently.

Testbed (/tmp/a2a-ta/spinalhdl/src/Pipe.scala): nodes n0..n3, three `StageLink`s, no valid/halt (every cycle a
transaction). `n(0)(A) := a`; S `C := A*3+1`; `E := C ^ prev(C)`; `ACC := prev(ACC) + C`; outputs read `n(3)(...)`.
The stage of each statement is the node whose `Area` holds it (`new nS.Area { C := (A * 3).resize(16) + 1 }`). Every
variant is simulated with Verilator against the same stimulus (/tmp/a2a-ta/common/tb.sv), and the outputs are
diffed cycle by cycle.
```scala
def prev(nd: Node, x: Payload[UInt]) =   // the previous transaction's x, at node nd
  if (pipedReset) { val r = Reg(UInt(16 bits)); r := nd(x); Mux(nd(RST), U(0, 16 bits), r) }
  else RegNext(nd(x), U(0, 16 bits))     // a register reset by the clock domain (time-based)
```

1. **Later** (S n1->n2): compiles, all outputs identical in every cycle after reset. The only differences are while
   reset is asserted, from unreset pipeline flops (X in 4-state).
2. **Earlier** (S n1->n0): the same. S, E and A all in n0: the same.
3. **Past a consumer** (S at n3, after E/A at n2) or **before an input** (E at n1, S at n2): elaboration errors,
   `NO DRIVER ON (toplevel/n_2_C)` plus `ASSIGNMENT OVERLAP: n_3_C` (the StageLink's write collides with S's), in
   `PhaseCheck_noLatchNoOverride`. So the error is checked, but it comes from a generic driver check that doesn't
   name the pipeline.
4. **Feedback.**
   - Node-relative `prev` with `RST` carried as a payload: moving E and A n2->n1 or n2->n3 leaves every output
     IDENTICAL in every cycle.
   - The same with `RegNext(..., init)` (the clock-domain reset): moving them *differs*. E has a one-transaction
     transient, and ACC is off by a constant forever (diff 0xFEC1). Reset is per cycle, so the first accumulated
     transaction depends on the stage.
   - An absolute node reference (`E := C ^ n(2)(C)` written at n1 as "the previous C"), moved to n0, compiles and
     silently computes C ^ C-two-transactions-ago.
   - `RegNext` is only "previous transaction" with no bubbles or halts. With `CtrlLink.haltWhen` or valid gaps it
     would need `RegNextWhen(x, node.isFiring)`, again by hand.
5. **Other edits / depth**: none for the moves above, within n0..n3. Adding a node (depth 4->5, a new `StageLink`)
   delays every output by exactly 1 cycle (otherwise identical), so it changes interface timing. A latency-insensitive
   boundary (valid/ready `Stream`s on the first and last nodes) keeps the transactional behavior, but the cycle
   behavior changes.

Caveats: inside `Node.Area`, payloads convert to hardware implicitly, but generic functions like `RegNext(C, ...)`
don't type-check (`NamedType[UInt]` vs `T`), so you write `nE(C)`, which names the node. Moving such a statement
means editing that node name too (it's in the statement itself, not elsewhere).

Docs: SpinalDoc "Pipeline / Introduction": "the pipeline builder will then automatically interconnect/pipeline
every occurrence of a given `Payload` between nodes"; "Manual retiming is much easier, as you don't have to handle the
registers / arbitration manually" (github.com/SpinalHDL/SpinalDoc-RTD, source/SpinalHDL/Libraries/Pipeline/
introduction.rst). The repo's toolchains/spinalhdl/README.md (Pipeline API) describes the same.

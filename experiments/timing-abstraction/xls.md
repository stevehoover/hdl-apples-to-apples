# XLS (DSLX) — classification: D (scheduler places operations; function preserved, cycle timing changes)

Version: XLS v0.0.0-11261-g6081a2aec (repo's tools/xls). Scratch: /tmp/a2a-ta/xls/.

**Semantics.** DSLX has no stage construct: a `fn` or a proc's `next` is an untimed dataflow body (one proc
activation = one transaction). `codegen_main`'s scheduler assigns IR nodes to stages from `--pipeline_stages`
and/or `--clock_period_ps` (+ delay model), minimizing pipeline registers. A designer cannot pin a non-I/O
operation to a stage: the scheduler has an internal "node in cycle" constraint, but the scheduling doc says it is
"useful for incremental scheduling in the scheduling pass pipeline" (https://google.github.io/xls/scheduling/), and
no flag exposes it. The only user constraints are I/O (`--io_constraints=chA:recv:chB:send:min:max`), state
backedges (`--worst_case_throughput`, II), and stage count / clock period. Textual order of `let`s is irrelevant
(dataflow), so "moving a statement" in source does nothing; the designer moves it only indirectly.

**Design.** Proc `acc`: `recv x`; `y = x*x+3`; `w = y*7+x`; `z = w ^ (w>>3)`; feedback `acc2 = acc+z` (state);
`send(acc2 ^ y)`. Ready/valid streaming channels `_i`, `_o`. Built with `--delay_model=unit`, no I/O flops.

1/2. **Moving stages later/earlier** (via `--pipeline_stages=1..4`; node placement from the schedule textproto):
```
s2: stage0 recv x umul y ...           stage1 w z __state__ acc2 next send
s3: stage0 recv x umul y               stage1 add w   stage2 z __state__ acc2 next send
s4: stage0 recv x umul y   stage1 w    stage2 z __state__ acc2 next    stage3 xor send
```
Same testbench (input every cycle; also random `_o_rdy` backpressure): the transaction streams (values on
`_o` with vld&rdy) are identical for s1..s4 (first 40 / 25 with backpressure), but the cycle-by-cycle traces differ:
s1 outputs at cycle 0, s3 at cycle 2 (`vld=0` for 2 cycles). So function is preserved, latency is not.
`--clock_period_ps=2` instead yields 7 stages chosen by the tool (another latency).

3. **Moving past a consumer**: not expressible; the scheduler always respects data dependences (no error case,
no silent error case).

4. **Feedback.** State read and next-state are forced into the same stage for II=1 (the doc: "a state parameter
and its corresponding next state must be scheduled in the same cycle"); visible above (`__state__1 ... next_value`
always share a stage). Lengthening the loop (`acc2 = (acc*x)*y + z`) at `--clock_period_ps=2`:
`Error: ... cannot achieve full throughput. Try --worst_case_throughput=2`. With `--worst_case_throughput=2` it
builds; transaction stream matches the single-stage build, but it accepts one input per 2 cycles (28 vs 61
outputs in 60 cycles). So feedback changes throughput, not function; there is no "previous-transaction" relative
reference to retime other than state.

5. **Other changes.** Procs: the ready/valid channel interface is latency-insensitive, so a system of procs keeps
its transactional behavior when any proc is rescheduled; cycle-level outputs move. `--io_constraints` can fix the
recv-to-send latency (e.g. `_i:recv:_o:send:3:3`), and the scheduler redistributes the rest. Functions (`fn`
pipelined, ports `x`, `out` only, no valid): latency = stage count, so `f` at 2 vs 3 stages gives the same sequence
one cycle apart (`000000d0` at cycle 3 vs 4); any hand-aligned consumer breaks (no check). Extending the pipeline
(more stages) is always possible but changes interface timing by construction.

**Caveat / note.** Timing-abstract in the HLS sense (latency-insensitive at channels), not under the user's
criterion: the designer cannot say "this computation goes in stage k" and the cycle-for-cycle behavior changes
with every reschedule. Classification D; LI channel interfaces keep system transactional behavior; pipelined `fn`s
do not (fixed, unchecked latency).

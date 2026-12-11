# Kanagawa — classification: D, with a B-like hole (shared state split across stages changes behavior silently)

Version: Kanagawa 1.4.0 (repo toolchain; Verilator 5.055 sim). Scratch: /tmp/a2a-ta/kanagawa/.

**Semantics.** Imperative methods executed by hardware threads ("wavefront threading"); the compiler groups each
basic block's operators into stages and schedules them (`--register-ratio`, `--frequency`, ...), adding FIFOs and
valid/ready (`m_valid_in`/`m_rdy_out`, result FIFO `m_empty_out`/`m_rden_in`). Thread order is preserved ("There is
no way for one thread to 'jump ahead' of another", programming guide, "Spatial computing"). The designer's only
stage controls are escape hatches: `barrier` ("all statements before the barrier ... executed before all
statements after"), library `stages<N>()` (= N `barrier`s, library/base/system.k:17), `[[schedule(N)]]`/`atomic`
(block fits in N stages), `[[latency(N)]]` on functions (guide, "Scheduling", "Function attributes"). So "moving a
statement to another stage" = moving it across a `barrier`/`stages<N>()`.

**Design** (same function as the XLS one): `step(x)`: `y = x*x+3`; `stages<2>()`; `w = y*7+x`; `z = w^(w>>3)`;
`atomic { r = _acc + z; _acc = r; }`; `return r ^ y`. Exported class; testbench feeds 40 inputs back to back (and a
variant with random valid/rden backpressure), logs results and the cycle of each.

| variant | edit | builds | transactions (no BP / BP) | first result |
|---|---|---|---|---|
| base | as above | yes | (reference) `000000cc c2448b81 97ac8c24 ...` | cycle 12 |
| later | `y = ...` moved after `stages<2>()` | yes | same / same | 13 |
| earlier | `w`,`z` moved before `stages<2>()` | yes | same / same | 12 |
| more | `stages<5>()` | yes | same / same | 15 |
| none | no `stages` | yes | same / same | 11 |
| `--register-ratio=2` / `=8` (no stages) | compiler flag only | yes | same / same | 11 / 8 |
| pastuse | `y` moved after its consumers | **error**: `Symbol name not in scope: y` | | |
| split | `a = _acc; stages<2>(); r = a + z; _acc = r;` (no atomic) | yes, no warning | **DIFF** (`c2448cf1` vs `c2448b81` from the 2nd txn) / DIFF | 13 |
| splitref | same without `stages<2>` (no atomic) | yes | same / same | 12 |
| atomstages | `stages<2>()` inside the `atomic` | **error** 34: "Control-flow, fan_out, DSP, and memory operations within atomic blocks are not supported" | | |

1/2. Moving a feed-forward statement later or earlier across a barrier: compiles with no other edits; every
transaction identical, with and without backpressure; latency changes (or not: the compiler's own packing absorbed
"earlier"). Cycle-for-cycle outputs are not preserved (first result at 11..15).
3. Moving past a consumer: compile error (lexical scope; imperative sequential semantics).
4. Feedback (a class member read in one stage and written in a later one, i.e. a previous-transaction reference):
moving the write (or the read) across a barrier silently changes results: thread n+1 reads `_acc` before thread n
has written it (the guide's own `res = sum * 6` example, "Scheduling constraints"). `atomic` prevents the split,
but then you can't place stages inside it (error); a member's read-after-write within one thread does see the new
value (toolchains/kanagawa/README.md). There's no relative-transaction reference construct; correctness of
cross-thread state relies on `atomic`/`[[schedule(N)]]`, which the compiler checks only by refusing barriers in it.
5. Nothing else had to change: exported-method interfaces are valid/ready + result FIFO, so the caller is
latency-insensitive and the system's transactional behavior is unchanged when the pipeline deepens. `[[latency(N)]]`
methods (fixed-latency, no FIFO) can't contain `stages<>`/`barrier` (same error 34); the compiler meets N itself.

**Classification: D** — compiler schedules; designer's barrier moves preserve function for feed-forward values
(latency changes, absorbed by LI interfaces); **but** moving statements that touch shared member state across
stages is a silent behavior change unless wrapped in `atomic` (then not movable) — a B-type hole in the D model.

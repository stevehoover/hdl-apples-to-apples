# TL-Verilog: is it truly timing-abstract? -> (A), for pipesignals

Tools: `sandpiper-saas` 1.1.1 -> SandPiper 1.14-2022/10/10-beta-Pro (the SaaS's version; its when-conditions clock-gate
via `clk_gate`), M5 `\m5_TLV_version 1d`; Verilator 5.055 (`--binary`). Same 200-cycle LFSR stimulus (random
`in_valid`/`in_data`, reset for 4 cycles) for every variant; per-cycle dump of all outputs, diffed. Scratch:
/tmp/a2a-ta/tl-verilog (`base.tlv.in`, `when.tlv.in`, `wacc.tlv.in`, `ext.tlv.in`, `run.sh`, `out/*.trace`).

Base pipeline (`|pa`; `@SQ`/`@ACC` are the stages varied; outputs assigned at @4; base SQ=1, ACC=2):
```
|pa  @0  $reset = *reset;  $valid = *in_valid;  $data[7:0] = *in_data;
     @1  $hint[15:0] = >>2$acc;                                   // feedback consumer, older transaction
     @SQ $sq[15:0] = $data * $data + {8'b0, $data};                // S (feed-forward)
     @ACC $acc[15:0] = $reset ? 16'b0 : $valid ? >>1$acc + $sq : >>1$acc;   // F (accumulator, >>1 self-reference)
     @4  $res[15:0] = $sq + >>1$sq;  *out_res = $res; *out_acc = $acc; *out_hint = $hint; ...
|pb  @4  $y[15:0] = /top|pa>>0$sq ^ 16'h5a5a;  *out_b = $y;        // second pipeline, aligned by stage number
```

## Results
1. **Later**: S @1->@2; S and F both @3 (`sq3acc3`); `$res` (`ext`: `$res = $sq + >>1$sq`, output @7) @1->@5, @7
   (into otherwise-empty stages): compile, **identical every cycle**.
2. **Earlier**: S @1->@0, F @2->@1, both @0, `$res` @1->@0: **identical**.
3. **Past a consumer / before an input**: always a compile error, e.g. S @3 (F reads it @2), S @5 past `$res`@4, F @0
   (before `$sq`@1), `|pb` consumer moved to @0: `DEFERRED_ERROR(8) (EARLY-USE) ... Signal |pa$sq is used earlier than
   it is assigned.` (SandPiper exits 8; only the first such error per run was reported.)
4. **Relative references**: `>>N`/`<<N` are transaction-relative, so moves preserve them. F (with `>>1$acc`) moved
   @1..@3: identical; F @4 fails because `>>2$acc` @1 needs it by @3: `EARLY-USE ... $hint[15:0] = >>2$acc;`.
   `$peek = <<1$data` (next transaction's) @2 -> @1, @4: identical; @0: EARLY-USE. `$res = $sq + >>1$sq` follows S.
   Cross-pipeline: `$ANY = /top|pa>>3$ANY` in `|pb@1` (= `|pa@4`) carried `$sq`; S @1->@4 identical on valid
   transactions, S @5: `EARLY-USE ... $ANY = /top|pa>>3$ANY;`. Moving `|pb`'s consumer `$y` @4->@2/@1 (output still @4):
   identical after the pipeline fills (see caveats).
   When-conditions: S under `?$valid` @1 -> @0, @2: identical every cycle; S @4: 64 cycles differ, but only in outputs of
   *invalid* transactions (masked by valid: identical). A when-conditioned accumulator
   (`?$upd @ACC $acc = $reset ? 0 : >>1$acc + $sq;`) @1/@2/@3/@0: identical; @4 (the output stage): differs only on
   invalid cycles.
5. **Nothing else changed**: no declared depth; stages exist by use (moving `$res` into empty @5 just moved staging
   flops). Interface timing is the stage of the `*out = $x;` assignment (or, in a `\TLV` macro, its callers' consuming
   stages); a value can move up to that point, and moving past it is an EARLY-USE error, not a latency change.

## Caveats (where "every output, cycle for cycle" fails)
- **When-conditioned values are don't-cares on invalid transactions** (the language's semantics; `--xinj` makes
  them X). Moving such a statement changes what an unqualified output shows for invalid transactions (the move to @4
  computes from ungated `$data` rather than holding the gated value). Valid-qualified behavior is unchanged.
- **Power-up**: before the first transaction reaches a stage, outputs come from uninitialized staging flops, whose
  number changes with the move (cycles 0-1 differed when `|pb`'s `$y` moved; X in a 4-state simulator).
- **Non-pipesignals aren't timing-abstract**: a statement reading the SV port directly
  (`$sq = *in_data * *in_data ...`) moved @1->@2 silently changed 198/200 cycles (`*` signals aren't staged). Same
  for `\SV_plus` code, and `$Var <=` state (explicit flop) semantics.
- A wrong `>>N` *offset* (vs. a move) shows only in simulation; moves never change offsets' meaning.

## Classification
**(A) invariant by construction and checked**, for pipesignals including feedback (`>>N`, `<<N`, `$ANY`,
cross-pipeline `>>N` alignment): all legal moves kept every output identical, and every illegal move (past a
consumer, before an input, past a feedback reader's `>>N` window) was an EARLY-USE error. Language-level (SandPiper),
not library. Bounds: when-conditioned values are only preserved on valid transactions (by definition); `*sv` signals
and `\SV` code are outside the abstraction.

Docs: TL-X spec (https://tl-x.org: pipestages, `>>`/`<<` alignment, when-conditions as don't-care); SandPiper
`--help` (`--xinj`); repo toolchains/tl-verilog/README.md (cross-pipeline `>>0` alignment, NO-ALIGN).

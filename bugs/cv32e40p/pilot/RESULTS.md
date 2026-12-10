# Pilot results

Two raters (separate AI agents, Claude Opus 5.5, same instructions, not seeing each other's work) classified 20
CV32E40P bugs (`bugs.txt`): forwarding and hazards, interrupt and debug interactions, decode and illegal-instruction
handling, CSRs, hardware loops, SystemVerilog pitfalls, representation and performance.

## Agreement

| Field | Agreed (of 20) |
|---|---|
| Primary root-cause class | 20 |
| In scope for this repo's RISC-V design | 20 |
| Impact | 20 |
| Cross-module | 17 |
| Trigger count | 13 (static defects counted 0 vs 1; now a rule) |
| Preventing and reducing properties, identical | 15 |

The five property disagreements all involve `pipeline-control`, `typed-validity` or `atomic-actions`, whose effect
depends on how a fluent user would restructure the design (434: one rater said they prevent, the other that they
reduce; 449, 722, 889: one rater listed `pipeline-control` as reducing; 887: one rater added `typed-validity`). The
SPEC's rules now settle these (they reduce, unless they'd replace the faulty code outright).

Both raters are the same model with the same instructions, so this shows the scheme is consistent, not that
independent experts would agree; a human spot-check, or a rater from another model, would test that.

## Findings so far

- **12 of 20 bugs have no language property that would prevent or reduce them**: spec gaps, missing cases (decode,
  CSR fields, illegal encodings), wrong conditions, and interrupt/debug/clock-gating coincidences. This matches the
  literature's null hypothesis (LITERATURE.md section 4).
- **The 3 prevented bugs are all SystemVerilog structural pitfalls**: a combinational loop introduced by a fix
  (#190, `loop-check`), a blocking assignment in `always_latch` (#756, `no-nb-pitfall`) and an inferred latch
  (#901, `no-latches`).
- **The rest are pipeline interactions** (an incomplete squash, stale operands behind multicycle units,
  write-port conflicts), which pipeline constructs, validity types or atomic rules would make less likely but not
  impossible.
- **6 of 20 are in scope** for this repo's RISC-V design (106, 190, 434, 722, 756, 901).

Likelihood per HDL (consensus: unlikely if both raters list a property as preventing and the HDL has it; less
likely if either lists a property the HDL has, in full or part), all 20 bugs:

| Unlikely / less likely / similar | HDLs |
|---|---|
| 3 / 5-6 / 11-12 | Bluespec, XLS, SpinalHDL |
| 3 / 2 / 15 | Hardcaml, Chisel, Amaranth |
| 2 / 5 / 13 | TL-Verilog, Spade |
| 2 / 0-2 / 16-18 | Clash, Veryl, Filament |
| 1 / 2-7 / 12-17 | Kanagawa, Silice, ROHD, PyMTL3, PipelineC, Pyrope |
| 0 / 1-2 / 18-19 | VHDL, DFHDL, MyHDL |
| 0 / 0 / 20 | SystemVerilog (the baseline) |

Twenty bugs are too few to rank HDLs; the pilot's purpose is the method.

<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-28, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

I added clock-gating ratings for all five HDLs and wrote three `@low-power` variants (Silice, XLS, PipelineC). All three pass simulation. Kanagawa and Filament rate 0, so they get no variant.

## Ratings (in `toolchains/<hdl>/features.toml`, plus a short note in each README's Use section)

| HDL | Level | Mechanism |
|---|---|---|
| **XLS** | 2 | Codegen gives each pipeline register a load enable from its stage's validity (`p0_x <= p0_stage_done ? x : p0_x`, input valid and not stalled). These are enables, not clock gates. XLS has no gating construct (`gate!` only zeroes data). Proc state loads every cycle unless written conditionally. |
| **Silice** | 2 | In algorithm pipelines, a stage's registers load only while the stage holds valid data, so bubbles don't load (enables, checked in generated code). Explicit gating also works: bind an instance to any `uint1` as its clock (`<@gclk>`), with a clock gate imported from Verilog (Silice has no gate primitive). |
| **PipelineC** | 1 | A function called under `if (c)` is clock-enabled by `c`: the callee gets a `CLOCK_ENABLE` port and its registers update only when it is set (checked with a test). This comes from control flow, not validity, and emits enables, not gates. |
| **Kanagawa** | 0 | Its docs describe automatic gating (`--clock-gating=1` for idle pipeline stages, `=2` for control flow), but 1.4.0 rejects any level above 0: "Invalid -- clock gating level must be equal to 0", because it isn't implemented in the CIRCT backend yet (`config.cpp` L177-181). Pipeline data registers load every cycle. |
| **Filament** | 0 | No gating construct. `Register`/`Prev` write enables follow the invocation's event, but `Delay` and `ContPrev` load every cycle. Validity is static, and the tutorial advises against fine-grained gating. |

I was torn on XLS and Silice: both derive enables from validity, but neither emits gates. I rated them 2 because you said derived enables for pipeline registers count. Neither ring can use that mechanism, because the ring's registers are state with feedback, not a pipeline. If 2 should require actual gate cells, both drop to 0 (XLS) or 1 (Silice). The notes say this.

## `@low-power` variants vs. base

| Variant | Clock gates | Area (µm²) | Power (mW) | Tool-gated area | Tool-gated power |
|---|---|---|---|---|---|
| silice@low-power | 4 | 2521.2 | 0.4272 | 2521.2 | 0.4272 |
| silice (base) | 0 | 2434.8 | 0.4883 | 2434.8 | 0.4883 |
| xls@low-power | 0 | 3378.2 | 0.5915 | 2854.0 | 0.4108 |
| xls (base) | 0 | 2830.2 | 0.5122 | 2900.3 | 0.517 |
| pipelinec@low-power | 0 | 3173.0 | 0.5504 | 2522.4 | 0.4276 |
| pipelinec (base) | 0 | 2434.8 | 0.4883 | 2434.8 | 0.4883 |

- **Silice** creates real gates. Each stop's packet register is a `pkt_reg` instance clocked by `<@gclk>`. The gate comes from an imported `clk_gate.v` (the sky130 `dlclkp_1` cell under `` `ifdef SYNTHESIS``, a latch model otherwise). It matches `tl-verilog@low-power`'s area, with lower power.
- **XLS** emits enables only. Unchanged packets are held with `Slot { valid: false, ..regs[i] }`. Per-stop conditional writes aren't possible because an array state element is a single register.
- **PipelineC** also emits enables only (`if (fwd) next[i].data = pkt.data;`). Its numbers are identical to `systemverilog@low-power`. Its clock-enable feature can't apply here: the ring's registers are read every cycle, and in PipelineC a call both reads and writes its state.

The XLS and PipelineC variants are enables-only. Their headers say why the language's own mechanism doesn't fit (the SPEC allows enables "failing those"). Drop them if you'd rather follow the SPEC's "omit for enables-only" line.

## Gotchas
- Silice: a parent output bound to an instance output must be `output`, not `output!`. Binding `clock` to the imported module warns "inconsistent bit-widths", which is harmless.
- Variants that build their own gate (Silice here, and `tl-verilog@low-power` too) get no iCE40 LUT count. The iCE40 synthesis doesn't define `SYNTHESIS`, so it gets the latch model and fails yosys `check -assert`.
- Kanagawa's online docs URL in its features.toml links (`microsoft.github.io/kanagawa`) returns a 404. The clock-gating docs are at `github.com/microsoft/kanagawa/blob/v1.4.0/doc/effective-kanagawa.md#clock-gating`.

## Requested shared changes
- `flow/compare.py`: the iCE40 synthesis needs to handle code that creates its own clock gate, for example a define that selects a flop-friendly gate model.
- Optional, in `features.toml` level 2: say whether compiler-derived enables (not gate cells) count. That would settle the XLS and Silice ratings.

Nothing is committed. I didn't write a draft commit message to `.git/SQUASH_MSG`: one already exists, and other agents share the repo.

Files are in /home/steve/repos/hdl-apples-to-apples:
- designs/ring/silice@low-power/ (ring.si, clk_gate.v, adapter.sv)
- designs/ring/xls@low-power/ (ring.x, codegen.flags, adapter.sv)
- designs/ring/pipelinec@low-power/ (ring.c, adapter.sv)
- toolchains/{silice,xls,pipelinec,kanagawa,filament}/features.toml and README.md

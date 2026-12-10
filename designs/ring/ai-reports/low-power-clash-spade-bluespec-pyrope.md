<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-28, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

All four HDLs rate **clock-gating level 1**, and I wrote a `@low-power` variant for each, plus `bluespec@classic`. All six new builds pass the testbench (`--no-record` only). Nothing is committed. I left the repo's existing `.git/SQUASH_MSG` alone because it is the whole-repo draft and other agents are working here; it needs a line for the clock-gating dimension, the `@low-power` variants and `@classic`.

## Ratings and variants
Numbers are from each `result.json`: clock gates as written / after the flow's tool-gating, area as written / tool-gated, power as written / tool-gated.

| HDL | Mechanism | Base | `@low-power` |
|---|---|---|---|
| Bluespec | gated clock imported as a cell | 0 gates, 2434.8 µm², 0.488 mW, 1.47 ns | 4/4 gates, 2521.2/2521.2 µm², 0.427/0.427 mW, 1.43 ns |
| Pyrope | `Clock(...)` gate, bound to the sky130 cell | same as Bluespec base | 4/4 gates, 2521.2 µm², 0.427 mW, 1.43 ns |
| Clash | `autoReg` enables only | 3285.7 µm², 0.481 mW | 0/4 gates, 3694.8/3044.2 µm², 0.516/0.325 mW |
| Spade | compiler pass, enables only | 3348.2 µm², 0.551 mW | 0/4 gates, 3623.5/2972.9 µm², 0.560/0.414 mW |

- **Bluespec:** clocks are values in the language, and the `Clocks` library has `mkGatedClockFromCC`. That library gate can't serve the ring: its condition is a register, so `setGateCond` only takes effect the next cycle, and rules touching registers on the gated clock only fire while it's on.
  - The variant instead imports a clock-gate cell with `import "BVI"` (`output_clock`, `ancestor`) and puts each packet register on its own gated clock. The cell is `ClockGate.v`: sky130's `dlclkp_1` under `SYNTHESIS`, otherwise a latch and AND.
  - The gate isn't exported, so bsc treats the clock as always on. Exporting it would gate the whole rule and add enable logic.
- **Pyrope:** `Clock(clock_pin=clk, enable=en)` is a language construct.
  - Because each register needs its own clock and arrays of `wire`s aren't supported, the variant has one `stop` module per stop, each holding the ring register it reads.
  - Pyrope also gates a stateful child that is called inside an `if`, which is close to level 2. Its outputs are only visible in cycles it's called, so it doesn't fit the ring.
- **Clash:** Clash 1.x has no gated clocks; its changelog says 1.0 removed them because they were only enable lines.
  - The variant is the base with `autoReg` instead of `register` plus `deriveAutoReg ''Packet`. That splits each `Maybe` register into a valid bit and a payload register enabled only on `Just`.
  - Untouched by synthesis it's larger than the base, partly because the payload register keeps a reset to `x`.
- **Spade:** there is no gated-clock construct, but an opt-in compiler pass derives enables from `Option` validity.
  - The variant only adds `#[optimize(split_compound_regs, enum_clock_gating)]` to the base. The split pass is needed first because the gating pass ignores array registers.
  - The pass is documented only in the 0.9.0 changelog.

Clash and Spade were the hardest to place: both derive the enable from validity, which is close to level 2, but they produce enables rather than clock gates, so I took level 1.

## Bluespec Classic vs BSV
Same netlist: identical sky130 cell list, 167 cells, 2434.8 µm², 0.488 mW. `Ring.bs` is 20 core lines / 244 tokens against BSV's 17 / 294, and 33 / 366 / 1029 chars in total against 38 / 510 / 1299.

## Gotchas
- **LiveHD's inline gate:** it emits each Pyrope gate as a latch plus AND, which Yosys maps to discrete cells. That isn't counted as a clock gate, uses 2536 µm² and 0.464 mW, and reports a 6.27 ns critical path because of the latch's half-cycle timing. LiveHD has no option to emit a gate module, so `toolchains/pyrope/build.sh` now swaps the inline gates for a `clock_gate` module that the design supplies in `clock_gate.v`.
- **BH syntax:** `in` and `data` are reserved, so the ports are `input`/`output` (and the adapter changes) and the field is `payload`. `.` is field selection, not function composition. `._read` is implicit only on plain identifiers, so I used `readVReg`. An `interface` expression inside a lambda needs explicit braces.
- **Spade split pass:** it gives every element the whole array's reset value. It's harmless here because every element resets to `None`.
- **iCE40:** synthesis fails `check -assert` on designs with latches (Bluespec and Pyrope `@low-power`, and `tl-verilog@low-power` already), so there's no LUT count for them.

## Shared edits and requests
- I made the one permitted shared edit: added the `".bs"` line to `LANGS` in `flow/metrics.py`.
- I also changed my own `toolchains/bluespec/build.sh` and `toolchains/pyrope/build.sh` to compile `*.bs` and copy design `*.v` files into `gen/`.
- **Request:** re-run `tl-verilog@low-power`. Its recorded power (0.494 mW, above its base) looks stale: the structurally identical Bluespec and Pyrope variants give 0.427 mW with the same 2521.2 µm².
- **Request:** decide how the iCE40 step should handle latch-based gates, e.g. skip it or report n/a.
- **Request:** add `bluespec@classic` and the four `@low-power` variants to the README's HDL table or the report as you see fit.

## Files
New, in `/home/steve/repos/hdl-apples-to-apples/designs/ring/`:
- `bluespec@low-power/` (Ring.bsv, ClockGate.v, adapter.sv)
- `bluespec@classic/` (Ring.bs, adapter.sv)
- `clash@low-power/` (Ring.hs, adapter.sv)
- `spade@low-power/` (src/main.spade, swim.toml, adapter.sv)
- `pyrope@low-power/` (ring.prp, clock_gate.v, adapter.sv)

Edited, in `/home/steve/repos/hdl-apples-to-apples/toolchains/`:
- `{bluespec,clash,spade,pyrope}/features.toml`
- `{bluespec,clash,spade,pyrope}/README.md`
- `bluespec/build.sh`
- `pyrope/build.sh`

Plus `/home/steve/repos/hdl-apples-to-apples/flow/metrics.py` (the `LANGS` line).

<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-28, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

All eight HDLs now have a clock-gating rating. Four rate 1 and have a working `@low-power` ring: Chisel, SpinalHDL, ROHD and Amaranth all pass simulation. The other four rate 0 and have no variant. Nothing is committed. I did not write a `SQUASH_MSG` draft, because other agents share this repo (it has no commits yet) and I'd overwrite their drafts.

## Ratings
| HDL | Level | Mechanism |
|---|---|---|
| Chisel | 1 | `withClock(gate) { RegNext(pkt) }`. Gated clocks are first-class, and there's a `chisel3.util.circt.ClockGate` intrinsic. `RegEnable` gives a plain enable. |
| SpinalHDL | 1 | Clock domains are values: clock-enable domains (`ClockDomain(clockEnable=)`, `ClockEnableArea`) and gated domains (`spinal.lib.ClockGating`, `cd.copy(clock=)`). |
| ROHD | 1 | rohd_hcl 0.3.5 has a `ClockGate` component with a `ClockGateControlInterface` whose `gatedClockGenerator` hook lets you plug in a real cell. |
| Amaranth | 1 | `EnableInserter(en)(module)` turns a module's domain into a clock-enable domain. It's only register enables and there's no gate primitive. The taxonomy lists clock-enable domains at level 1; the note explains the caveat. |
| Hardcaml | 0 | Per-register `reg spec ~enable`. `Reg_spec.override ~global_enable` is close to a clock-enable domain but undocumented beyond its signature, so I took the lower level. |
| DFHDL | 0 | `if (en) r.din := x`. Nothing for gating or enables in 0.23.3. |
| MyHDL | 0 | Enables are ordinary `if`s; a gated clock would be hand-written logic. |
| PyMTL3 | 0 | Ordinary logic (stdlib `RegEn`); `update_ff` always uses the implicit `clk`. |

## `@low-power` results (from `result.json`; I reran each base with `--no-record`)
| Variant | clock_gates | sky130_area_um2 | power_mw | sky130_cg_area_um2 | power_cg_mw |
|---|---|---|---|---|---|
| Base (all four, identical) | 0 | 2434.8352 | 0.4883 | 2434.8352 | 0.4883 |
| chisel@low-power | 4 | 2521.168 | 0.4273 | 2521.168 | 0.4273 |
| spinalhdl@low-power | 4 | 2521.168 | 0.4272 | 2521.168 | 0.4272 |
| rohd@low-power | 4 | 2521.168 | 0.4272 | 2521.168 | 0.4272 |
| amaranth@low-power | 0 | 3173.0432 | 0.5504 | 2522.4192 | 0.4276 |

- The Amaranth variant's numbers match `systemverilog@low-power` exactly.
- In the three gated variants, each stop gates on `valid && !exit`, i.e. only when it forwards a packet. The TL-Verilog reference gates on `$valid` alone and measures 0.4943 mW, so these come out lower.

## Gotchas
- **Chisel:** firtool lowers the `ClockGate` intrinsic to an instance of `EICG_wrapper` but never defines that module, so the generated code fails simulation on its own. Chisel can only emit a Verilog definition through a black-box instance; I tried attaching one to a normal module and firtool rejected it. The variant therefore defines its own `ClockGate` as an `ExtModule` with `setInline`. `BlackBox` and `HasBlackBoxInline` are deprecated since Chisel 7.5. Firtool prints a harmless warning (`unprocessed annotation 'circt.VerbatimBlackBoxAnno'`) but still emits the file.
- **SpinalHDL:** `spinal.lib.ClockGating` is a plain AND with no latch. It glitches, and in simulation it can produce a spurious clock edge, so the variant uses a `BlackBox` clock gate with `setInlineVerilog` instead. A clock domain driven by a black-box output needs `.setSynchronousWith(ClockDomain.current)`; without it you get 21 "CLOCK CROSSING VIOLATION" errors.
- **ROHD:** The default `ClockGate` gate is `clk & flop(~clk, en)`, which is not a proper clock-gate cell. The variant's `Icg` module uses ROHD's `SystemVerilog` mixin to supply its own Verilog for the cell; its Dart body only serves ROHD's own simulation.
- **Amaranth:** Make the enable a `Signal`. If it's an expression, the enable logic gets copied into each per-stop submodule as extra ports.
- All three gate modules map to `sky130_fd_sc_hd__dlclkp_1` under `` `ifdef SYNTHESIS`` and use the latch-plus-AND behaviour otherwise, as the TL-Verilog reference does.

## Requested shared change
- **iCE40 synthesis fails for every design that instantiates the sky130 cell, including `tl-verilog@low-power`.** This is why `ice40_luts` is missing for the Chisel, SpinalHDL and ROHD variants. yosys-slang appears to predefine `SYNTHESIS` even without `-D`, so the iCE40 read sees the sky130 instance. The fix would be in `flow/compare.py`'s iCE40 `read_slang` step: undefine `SYNTHESIS` there, or use a separate macro (e.g. `SKY130`) in the specs.

Files are in /home/steve/repos/hdl-apples-to-apples:
- New variants: `designs/ring/{chisel,spinalhdl,rohd,amaranth}@low-power/`. Each has the source plus `adapter.sv`; ROHD also has its pubspec and analysis_options files.
- `[features.clock-gating]` added before `native-sim` in `toolchains/<hdl>/features.toml` for all eight HDLs.
- A clock-gating note added at the end of the Use section in `toolchains/<hdl>/README.md` for all eight HDLs.

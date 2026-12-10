<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-29, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

Both HDLs are done and pass everything. In `bin/compare riscv <hdl> --no-record`, Sim, Gate sim and Gate sim (tool clock-gated) all PASS for both. All 41 programs pass with the expected cycle counts (bench_cycles=6170). Nothing was recorded, no build.sh or toolchain scripts changed, and git wasn't touched.

**Files** (under /home/steve/repos/hdl-apples-to-apples):
- `designs/riscv/pipelinec/riscv.c` and `adapter.sv`
- `designs/riscv/filament/riscv.fil` and `adapter.sv`
- `toolchains/pipelinec/README.md` and `toolchains/filament/README.md` (gotcha notes)

**Results** (from build/riscv/<hdl>/result.json; SystemVerilog from its current result.json for reference):

| | SystemVerilog | PipelineC | Filament |
|---|---|---|---|
| Core / total tokens | 1754 / 1819 | 1796 / 1870 | 6241 / 6368 |
| Build | — | 46 s | 0.49 s |
| Generated Verilog lines | 156 | 9265 | 7233 |
| Verilate | 16.5 s | 82 s | 19.4 s |
| sky130 cells | 6335 | 7548 | 7429 |
| Area (µm²) | 70640 | 68752 | 68188 |
| Flops | 1361 | 1361 | 1359 |
| Critical path (ns) | 19.07 | 15.72 | 14.13 |
| Power (mW) | 9.16 | 8.22 | 8.39 |
| Tool clock gates | 36 | 4 | 3 |
| Tool-gated power (mW) | 4.48 | 8.16 | 8.45 |
| iCE40 LUTs | 3145 | 4212 | 4241 |

**Cross-language finding: register-file write-through and clock gating.** Both my implementations get write-through by reading each register's value after this cycle's write:
- In PipelineC, WB writes `regs[wb.rd]` before ID reads `regs[...]`, so C's sequential semantics give it for free.
- In Filament, the read muxes take the write mux outputs.

Because the reads share the write mux, yosys keeps the register-file flops as plain flops, not enable flops. SystemVerilog uses a separate bypass compare, so its register file gets enable flops.
- As a result, tool clock gating finds 3–4 gates instead of 36, and tool-gated power is about 1.8x SystemVerilog's.
- I checked the cause: moving the PipelineC write after the reads turns them back into enable flops (1,056 `$_DFFE_`).

I kept the natural idiom in both languages and recorded this in both READMEs. Switching to an explicit bypass would be a small change in either language, if you'd rather compare like for like on power.

**PipelineC**
- **Idioms:** one per-cycle `#pragma MAIN_MHZ` function.
  - Static locals hold the state: the PC, struct pipeline registers named for the stage they feed, and `static uint32_t regs[32]` with `regs[0] = 0;` each cycle.
  - Decode, ALU, branch-taken, load-extend and forward are pure functions.
  - Each stage computes into locals (C99 designated initializers work with run-time values), then all registers update at the end; a final `if (reset)` clears the PC and valid bits.
  - Opcodes are `#define`s; bit fields use the width-named builtins (`i(31,25)`, `uint7_uint5()` to concatenate, `uint8_4()` to replicate).
- **Easy:** control, hazards and forwarding read like C. The stall and squash logic is a few lines, and the core is about the same size as SystemVerilog's (1796 vs 1754 tokens).
- **Hard or awkward:**
  - No `switch`, so the ALU and loads are `if`/`else` chains.
  - Comparing an enum constant with an integer crashes the compiler (`UnboundLocalError`).
  - `x(hi, lo)` slicing on a struct field (`mem.result(1, 0)`) fails with a Python exception ("Bad func name?").
  - The B and J immediates are nested concatenation builtins.
  - PipelineC elaborates each distinct operator from its own C model, a few seconds apiece, so the build takes ~40–46 s (the ring takes 3–4 s). The output is 72 modules, which Verilator takes 52–82 s to build.
- **Automatic pipelining** isn't used: the CPU is a feedback loop, and stateful functions aren't pipelined.

**Filament**
- **Timing approach (as for the ring):** every signal is in ['G,'G+1] of an invocation that repeats every cycle, and all state is in the trusted `ContPrev` primitive. The header comment explains why it can't be written as an instruction-per-invocation pipeline with honest `Delay` registers:
  - forwarding reads older instructions' later stages;
  - the PC and register file are state carried across invocations;
  - the load-use stall and squashes make an instruction's stage timing data-dependent, and timeline intervals are static.
  - So the types check widths and structure, not the pipeline's timing.
  - Filament's own RISC-V example (`apps/frisc`) is written the same way, with its register file in Verilog; mine is all Filament.
- **Idioms:**
  - A recursive mux tree `Pick[W, K]`, used for the register-file reads and for the ALU, load and store results selected by funct3.
  - `Is[W, V]` to compare with a constant, since constant arguments aren't allowed.
  - `Hold[W]`, a register that keeps its value on a stall.
  - A `RegFile` built from a for-loop over ContPrev registers plus muxes.
  - Components for Decode, Compare, Alu, BranchTaken, LoadExtend, StoreFormat and Forward.
  - With no structs, every pipeline-register field is its own instance (about 19 for ID/EX).
  - Valid bits are folded into per-stage `writes` and `stores` flags, which is why it has 1359 flops instead of 1361; cycle behaviour is unchanged.
- **Easy:** it compiled and passed on the first try, and builds in 0.5 s with SMT checks.
- **Hard:**
  - Every gate is an instance, so the core is 3.6x SystemVerilog's tokens (the ring was 2x).
  - The recursive `Pick` only type-checks after adding `assume N == pow2(K);`, which makes the compiler add facts about `pow2` for the solver.
  - `Mux` selects its *first* input when `sel` is 1.
  - `ContPrev[W, 0]` resets to `'x`, so each reset clobbers the register file.
  - Output is 7.2k lines across 59 monomorphized components.

**README notes added**
- PipelineC:
  - the write-through idiom and its clock-gating cost;
  - no `switch`;
  - the enum crash;
  - designated initializers;
  - the bit-slice builtins and the struct-field slicing gotcha;
  - output size and Verilator time;
  - build time for the CPU, also in the Makerchip latency note.
- Filament:
  - the primitive quirks (`Mux` polarity, no constant ports, `ContPrev` reset to `'x`);
  - the `pow2` assume hint;
  - output size;
  - a paragraph on the RISC-V core next to the ring's "Why the ring's timing isn't in its types", including the register-file clock-gating finding.

The coordinator's mid-task testbench fix (expected counts off by one) was already in place for all my runs, and every program passed. I dropped my `!reset` gating of `dmem_wstrb` after the spec relaxation.

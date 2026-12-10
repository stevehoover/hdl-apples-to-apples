<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-30, verbatim: the controlled re-run of this HDL in a clean copy of the repo, without the coordinator's implementation (METRICS.md "Working with an AI"). Primary data for ANALYSIS.md "Working with an AI". -->

**Status: Sim PASS, Gate sim PASS (and the tool-gated gate sim PASS). All 41 programs pass with the expected cycle counts; bench_cycles = 6170.** This is from the final `bin/compare riscv systemverilog --no-record` run, recorded in /tmp/fair/sv/repo/build/riscv/systemverilog/result.json.

**Tokens (result.json):** core 1684 tokens / 139 lines; total 1781 tokens / 151 lines / 3911 chars.

**Other numbers from that run:**
- lint_warnings 0, flops 1390 (992 of them are the register file), reset_bits 218.
- sky130: 5501 cells, 69265 µm², critical path 25.87 ns, logic depth 37, power 9.64 mW.
- Tool-gated: 58505 µm², 4.74 mW, 36 clock gates.
- iCE40: 3200 LUTs.

An earlier identical-logic run (before I renamed the module) gave 5673 cells and a 19.48 ns critical path. Synthesis and timing numbers therefore move noticeably with trivial changes.

**Files** (nothing committed, per instructions):
- /tmp/fair/sv/repo/designs/riscv/systemverilog/riscv.sv: module `riscv`, with BEGIN-CORE/END-CORE around everything except the port header and the two output `assign`s.
- /tmp/fair/sv/repo/designs/riscv/systemverilog/adapter.sv: a one-line `riscv_dut` wrapper (`riscv riscv (.*);`), same as the VHDL one. The first version named the module `riscv_dut` with no adapter. Verilator's DECLFILENAME lint then counted 1 warning, because the file is named riscv.sv. Using the adapter, as the ring does, brought the count to 0.
- /tmp/fair/sv/repo/toolchains/systemverilog/README.md: added two language gotchas under "Use".
- No extra build glue was needed; the existing build.sh just copies the sources.

**Main idioms used:**
- `typedef enum logic [6:0]` whose values are the real RV32I opcodes, so decoding is `opcode_e'(instr[6:0])`.
- Packed structs for the pipeline registers (`id_t`, `ex_t`, `mem_t`, `wb_t`), each named for the stage it feeds. Bubbles have rd = 0, so there are no valid bits.
- `function automatic` for decode, alu and branch-taken, plus a forwarding function that reads module-level `mem`/`wb`.
- Assignment patterns with named fields and `default:` (e.g. `'{op: ..., default: '0}`).
- `localparam ex_t BUBBLE = decode('{pc: '0, instr: NOP})`, a constant function call.
- `inside {...}` for opcode sets (reads-rs1, reads-rs2, writes-rd).
- Sign extension with `word_t'(signed'(...))`.
- One `always_comb` per stage, each computing the next stage's struct.
- One `always_ff` that advances the pipeline with an if/else-if chain: redirect, then stall, then advance. Reset comes last as an override (last assignment wins), so the flops without reset get no hold mux.
- Reset clears only `pc` and `id.instr`. The spec's 5-cycle reset flushes the other stages as bubbles; the gate sim passed this way.
- The register file is `word_t regs [32]` in its own `always_ff`, with write-through and the x0 check done in ID's read.

**What was easy or hard for a CPU pipeline in SV:**
- **Easy:**
  - **Decode:** the enum plus field slicing reads like the ISA manual.
  - **Forwarding:** a 3-line priority function.
  - **Register file:** an unpacked array.
  - **Stall/flush:** a priority if/else in the clocked block.
  - **Memory interface:** strobe and lane replication come out of `{4{b}}` and `<<`.
- **Hard:** both bugs I hit were SV semantic traps, not microarchitecture mistakes. The design was right on the first compile apart from these.
  1. **Static initializers:** a variable declared with an initializer inside `always_comb` (`word_t sd = ..., word = ...;`) is static, initialized once at time 0. The flow's simulation build doesn't flag it; only `verilator -Wall` did (IMPLICITSTATIC). I caught it in a manual lint before simulating.
  2. **Signedness in `?:`:** in `alt ? $signed(a) >>> n : a >> n`, the unsigned arm makes the whole expression unsigned, so SRA shifted in zeros. lui, sra, srai and bench failed until I cast the signed arm (`word_t'($signed(a) >>> n)`). No tool warned about this.
- With those fixed, it was 3 simulation iterations and 2 full-flow runs. Cycle counts matched exactly on the first run that got the results right.

**Documentation consulted:** the repo only (README.md, the hdl-comparison-dev SKILL.md, designs/riscv/SPEC.md, the testbench, the VHDL reference, toolchains/systemverilog/README.md and build.sh, designs/ring/systemverilog, METRICS.md "Core regions", and flow/compare.py for how gate sim is run), plus my own knowledge of the IEEE 1800 rules. I did no web lookups.

**Observations for comparing HDLs:**
- There is no generation step, so build time is ~0.01 s and the "generated" code is the source itself.
- SV's enum, struct and function features cover the whole pipeline without packages or a second file.
- Its weaknesses are implicit semantics (static lifetime by default in procedural blocks; signedness and width set by the surrounding expression) that the language accepts silently.
- Verilator's `-Wall` catches the first trap but not the second.
- yosys-slang accepted everything, including the constant-function localparam and assignment patterns with enum fields.

## Recorded results

`bin/compare riscv systemverilog` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | systemverilog | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 1,812 / None / None / 1,897 / 1,897 | 1,812 / None / None / 1,897 / 1,897 |
| sky130 area (µm²) / flops | 70,264 / 1,361 | 70,264 / 1,361 |
| Logic depth | 30 | 30 |
| Power / tool-gated power (mW) | 9.1508 / 4.463 | 9.1508 / 4.463 |

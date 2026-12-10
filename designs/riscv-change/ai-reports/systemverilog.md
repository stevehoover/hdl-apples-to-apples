# RISC-V change study: SystemVerilog

Starting point: `designs/riscv/systemverilog/riscv.sv`, a single module. It has packed-struct pipeline registers
named for the stage they feed (`id_t`, `ex_t`, `mem_t`, `wb_t`), one `always_comb` per stage, and one `always_ff`
that advances the pipeline. Reset is a last-assignment override of the valid bits. Every step passed its testbench
on the first simulation. There was no failed compile or simulation, and no tool problem with the language.

## Step 1: RV32E (`NREGS` parameter)

- **Changes:**
  - The module became `riscv #(parameter int NREGS = 32, localparam int RW = $clog2(NREGS))`.
  - The three index-width declarations in the structs, the two function argument types (`read_reg`, `forward`), the
    register array bound (`[1:NREGS-1]`) and the three field slices in decode (`i[7 +: RW]` and so on) all use them.
  - A new `riscv_dut` wrapper below `END-COMPONENT` instantiates `riscv #(.NREGS(16))` with `.*`. This is the
    pattern the ring already uses, in the same file.
- **Scope:** about 9 lines, all of them type or width edits. Nothing was threaded through the design; the struct
  typedefs carry the width everywhere.
- **Easy:** a parameter-derived `localparam` in the parameter port list, plus packed structs, so each width is
  declared once per struct. Default 32 lints clean as top too.
- **Hard:** nothing. The one cost is the wrapper. The delivered module must be RV32E while the parameter defaults to
  32, so a parameterized module needs a second module to bind it, and that repeats the port list.

## Step 2: Zba and Zbb

- **Changes, all additive (no existing line changed):**
  - A `bitmanip_t` enum: `BASE` plus 20 operations, with `ror` and `rori` sharing `ROR`.
  - One enum field in `ex_t`.
  - In ID, one `casez` on `{opcode, instr[31:20], funct3}`, with `?` wildcards for the `rs2` field. Its patterns read
    like the encoding tables.
  - In EX, a `unique case (ex.bitmanip)` placed after the base ALU case, overriding it (`BASE: ;`).
  - A small `clz` function.
- **Scope:** local: one new decode block and one new ALU block. Forwarding, the stall rule (the unary ops are
  `OP_IMM`, which already reads only `rs1`) and result routing all needed no change.
- **Easy:** SV built-ins carry several of the operations:
  - `$countones` gives `cpop`.
  - The streaming operator gives `rev8` (`{<<8{a}}`) and `ctz` (bit-reverse `{<<{a}}`, then `clz`).
  - Replication gives `orc.b` and the sign extensions.
  - `$signed` gives min and max.

  Verilator and yosys-slang both accepted all of it, including a streaming concatenation used as a function argument.
- **Hard:** nothing.

## Step 3: No forwarding from MEM

- **Changes:**
  - Deleted the MEM line of the `forward` function.
  - The stall condition `ex.load` became `ex.reg_write`, and its comment was updated.
- **Scope:** 2 places. No other logic was used only by MEM forwarding. `mem.reg_write` and `mem.rd` still feed WB.
- **Easy:** both the forwarding priority and the hazard are each one expression.
- **Hard:** nothing.

## Step 4: Branches resolved in MEM

- **Changes:**
  - `mem_t` gained `redirect` and `target` fields.
  - EX now computes `jump`, the taken decision without the valid bit. It loads `jump` and the existing `target` into
    the MEM register through the existing named-field assignment pattern.
  - A MEM-stage `redirect = mem.valid && mem.redirect` drives the PC (from `mem.target`) and the squashes.
  - The squash gained one term: the EX→MEM load is now `valid: ex.valid && !redirect`.
- **Scope:** about 6 places, but all along the one path (EX compute, MEM struct, MEM redirect, `always_ff`). The
  existing redirect/stall priority in the `always_ff` already gave "redirect wins over stall".
- **Easy:** adding a pipelined signal is just a struct field plus a named field in the stage's assignment pattern.
  The compiler checks the names.
- **Hard:** nothing.

## Step 5: Data-memory wait states

- **Changes:**
  - New `dmem_ready` port on `riscv` and on the `riscv_dut` wrapper. The wrapper's `.*` picks it up.
  - A `hold` signal in MEM: `mem.valid && (mem.load || mem.store) && !dmem_ready`.
  - The four stage transfers in the `always_ff` are wrapped in `if (!hold) begin ... end`.
- **Behavior:**
  - The hold is a real hold path. Every pipeline register, including the PC and WB, keeps its value.
  - A waiting store keeps driving its outputs, and the WB instruction keeps forwarding to EX. It must: with no MEM
    forwarding, EX may depend on the WB instruction.
  - Stall, bubble and redirect take no effect during a hold because they sit inside the guarded block.
  - The register-file write stays outside the guard and repeats harmlessly.
  - Reset still overrides, because it comes last.
- **Scope:** effectively 4 places. The wrapping re-indents 13 lines, which is formatting only. Nothing in the
  individual stages changed.
- **Easy:** one clocked block for the whole pipeline. A global hold is therefore a single `if` around it, and the
  last-assignment-wins reset is unaffected.
- **Hard:** the port list appears twice (core and wrapper), so it has to be edited twice.

## Overall

- **Absorbed well:**
  - **Pipeline depth (step 4) and the interface change (step 5):** the struct-per-stage registers and the single
    `always_ff` make both cheap.
  - **Removed forwarding (step 3):** one line.
  - **Zba/Zbb (step 2):** purely additive.
- **Absorbed less well:** step 1, mildly. The parameter is easy, but delivering a non-default value forced a wrapper
  module, and with it a duplicated port list that step 5 then had to edit twice.
- **Design choices kept:**
  - Pipeline registers load every cycle when not held, as in the base.
  - Only valid bits and the PC are reset. The new `mem.redirect` is qualified by `mem.valid`, so it needs no reset.
  - Step 5 adds a hold path rather than reloading.
- **Change sizes (core):** step-by-step `bin/change-step` reported 0 tokens and 0 hunks for every step. The likely
  cause, from reading `flow/change.py` (I didn't run a test of it), is that its `files()` uses
  `git ls-files -co --exclude-standard` on the snapshots under the ignored `build/` directory, so it finds no files
  there. Recomputing with the snapshots' actual files (same `diff_metrics`) gives:

  | Step | Added tokens / lines | Removed tokens / lines | Hunks |
  |---|---|---|---|
  | 1 | 132 / 9 | 116 / 9 | 7 |
  | 2 | 1041 / 56 | 0 | 5 |
  | 3 | 18 / 1 | 40 / 2 | 2 |
  | 4 | 115 / 9 | 84 / 5 | 6 |
  | 5 | 31 / 4 | 3 / 1 | 4 |

- **Deviations:** none. Step 5 was recorded twice: the second time only to shorten an over-long header comment
  line.
- **Lint:** Verilator `-Wall` gives one `DECLFILENAME` warning, for `riscv_dut` in `riscv.sv`. The base had the same
  warning.

## Recorded results

`bin/compare riscv-change systemverilog` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | systemverilog | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 2,906 / None / None / 3,018 / 3,125 | 2,906 / None / None / 3,018 / 3,125 |
| sky130 area (µm²) / flops | 60,524 / 882 | 60,524 / 882 |
| Logic depth | 28 | 28 |
| Power / tool-gated power (mW) | 6.9217 / 4.5026 | 6.9217 / 4.5026 |

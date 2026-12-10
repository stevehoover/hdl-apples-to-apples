# RISC-V change study: changing an existing core

Each language's [RISC-V core](../riscv/SPEC.md) changed, a step at a time, as an engineer maintaining it would change
it for a next version: a size parameter, added logic, removed logic, a deeper pipeline for timing and an interface
change that cuts across the pipeline. It measures how hard a language makes changing existing code (rather than
writing it): how much code each change touches, how scattered the edits are, and what it took to get each step
working. Measures: `../../METRICS.md` "Change studies".

The design is the [RISC-V core](../riscv/SPEC.md) with the five changes below, applied in order; each step's
behavior is that spec's, as amended by the steps up to it. Steps are cumulative, and each has its own testbench
(`change.toml`): steps 1-4 `tb@step1`-`tb@step4`, step 5 (the finished design) `tb`.

## The steps

1. **Register count as a parameter; RV32E** (a size parameter). The register file's number of registers, `NREGS`,
   becomes a parameter of the core in the language's natural form (a module parameter, generic, constructor or
   function argument, ...), defaulting to RV32I's 32 and correct for it. The delivered `riscv_dut` is RV32E:
   `NREGS = 16` (`x0`-`x15`); instructions naming `x16`-`x31` have unspecified behavior, so register indices may be
   narrowed to `$clog2(NREGS)` bits throughout. The programs are compiled for RV32E.
2. **Zba and Zbb** (added logic): `sh1add`, `sh2add`, `sh3add`; `andn`, `orn`, `xnor`, `clz`, `ctz`, `cpop`, `max`,
   `maxu`, `min`, `minu`, `sext.b`, `sext.h`, `zext.h`, `rol`, `ror`, `rori`, `orc.b`, `rev8`, with their RISC-V
   semantics (RV32 encodings; `zext.h` is `pack` with `rs2 = 0`). Each executes in EX in one cycle, and its result
   is forwarded like any ALU result. The register-register ones read `rs1` and `rs2`; `rori` and the unary ones
   (`clz`, `ctz`, `cpop`, `sext.b`, `sext.h`, `zext.h`, `orc.b`, `rev8`) read `rs1` only (for the stall rule).
3. **No forwarding from MEM** (removed logic, for timing): EX's source operands come from the instruction in WB
   (any result, including load data), else the value read in ID; the MEM-to-EX forwarding path is removed. In its
   place, the load-use stall becomes a stall on any dependency on the instruction in EX: if the instruction in EX
   writes a nonzero `rd` that the instruction in ID reads, ID and IF hold for one cycle and a bubble enters EX
   (loads are no longer a special case).
4. **Branches resolved in MEM** (a deeper pipeline, for timing): a taken branch, JAL or JALR redirects fetch when it
   is in MEM rather than EX: the next fetch is from its target, and the three younger instructions (in IF, ID and
   EX) are squashed, whatever stall is in effect. Each taken control transfer costs three cycles. The decision and
   the target are computed in EX (from the operands as forwarded there) and carried to MEM in pipeline registers,
   so that the redirect starts from flip-flops: the point of the change.
5. **Data-memory wait states** (an interface change across the pipeline): a new input, `dmem_ready`, after
   `dmem_rdata`. A load or store in MEM completes in a cycle in which `dmem_ready` is 1; in a cycle in which MEM holds
   a load or store and `dmem_ready` is 0, the whole pipeline holds: no instruction advances, IF fetches the same PC
   again, and no stall or bubble takes effect (the hold takes precedence). A waiting store keeps presenting its
   `dmem_addr`, `dmem_wstrb` and `dmem_wdata`, and the memory writes in the cycle `dmem_ready` is 1; a load's
   `dmem_rdata` is valid in that cycle. `dmem_ready` is ignored when MEM holds no load or store. (WB's register write
   may repeat during a hold: it writes the same value.)

```systemverilog
module riscv_dut (
   input  logic        clk, reset,
   output logic [31:0] imem_addr,
   input  logic [31:0] imem_data,
   output logic [31:0] dmem_addr,
   output logic [3:0]  dmem_wstrb,
   output logic [31:0] dmem_wdata,
   input  logic [31:0] dmem_rdata,
   input  logic        dmem_ready   // (Step 5.)
);
```

## Testbenches and programs

Each step's testbench runs [the RISC-V testbench](../riscv/SPEC.md)'s checks (each program's result and exact
cycle count) with its step's programs, built by `programs/build.sh`: the `riscv-tests` rv32ui suite and `bench`
compiled for RV32E (step 1: 41 programs), plus the rv32uzba and rv32uzbb suites, with `bench` compiled to use them
(steps 2-5: 62 programs). Step 5's testbench drives `dmem_ready` from a pseudo-random sequence, restarted with each
program, so that cycle counts stay exact: ready in about 3/4 of cycles, else not ready for 1-3 cycles (`dmem_rdata`
is X when not ready). The expected cycle counts come from a reference implementation (`tb/reference/step<k>/`, the
SystemVerilog core changed step by step; not a measured implementation, and not for the implementations' authors
to read) and agree with the measured SystemVerilog implementation, written independently.

Validation: each step's reference passes its testbench (`bench`: 6174, 6142, 6696, 7374 and 7529 cycles), and the
riscv design's SystemVerilog passes step 1's, as does step 1's reference at `NREGS = 32`. Broken cores fail: a wrong
`clz`, `ctz`, `cpop`, `orc.b`, `sh3add`, `rol` or `rori` (step 2); stalling only for loads without MEM forwarding
(step 3); redirecting from EX, or from MEM without squashing EX (step 4); ignoring `dmem_ready` for stores or for
loads, or letting a stall bubble EX, or WB advance, during a hold (step 5). Step 3's testbench can't check that MEM
forwarding is removed: with its stall, the instruction in MEM never supplies an operand to the one in EX, so the path
is dead.

## Doing the study

- Start from the language's own RISC-V implementation: `bin/change-step riscv-change <hdl> 0` copies it into
  `designs/riscv-change/<hdl>/`. Then make each change in order, and when its testbench passes, record it:
  `bin/change-step riscv-change <hdl> <step>` (it simulates with the step's testbench and records the step only if it
  passes; iterate with `bin/compare riscv-change <hdl> --tb step<k>` before that).
- Change the code as the engineer maintaining it would: keep its structure where it still fits, restructure only
  what a change needs, and keep it idiomatic, as a fluent user of the language would write it. Don't rewrite it.
- Keep the base implementation's alignment with the study's designer choices (`../../METRICS.md` "Interpreting
  synthesis differences"; e.g. hold paths for enables, control-only reset) in what you change and add; keep the core
  and component markers current.

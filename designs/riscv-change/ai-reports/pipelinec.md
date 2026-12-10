# PipelineC: RISC-V change study

All five steps were recorded on their first simulation, except step 1, where the first build failed (see below).
Every step stayed in the one file, `riscv.c`. The core is written clock by clock: a `riscv()` function whose
`static` locals are the registers, with struct pipeline registers named for the stage they feed, and pure helper
functions. That structure fit every step: nothing had to be restructured.

## Steps

1. **RV32E (`NREGS`).** C has no generics, and PipelineC's convention for a parameterized stateful block is a macro
   that declares a function per specialization. Wrapping the whole core in a multi-line macro would have been a
   rewrite, so `NREGS` is a preprocessor parameter instead: `#ifndef NREGS / #define NREGS 32`, with
   `#define NREGS 16` ahead of the component for `riscv_dut`. The legacy CLI has no `-D`, so the value has to be
   defined in the source.
   - **Index width.** Register indices are `reg_t`, which needs `CLOG2(NREGS)` bits. PipelineC's types are named
     for their width (`uint4_t`), and the preprocessor can't compute a type name, so an `#if NREGS > 16 / > 8`
     chain picks the type.
   - **Edits.** The type change touched the three structs' `rd`/`rs1`/`rs2` fields, `forward()`'s argument and
     `regs[NREGS]`. Decode's `i(11, 7)` slices truncate silently into `reg_t`, so they didn't change.
   - **Hard:** the first try, `typedef uint4_t reg_t;`, failed. PipelineC treats a typedef of an integer type as a
     distinct type ("reg_t != uint5_t ... Implement nasty casty?"), so the alias is a `#define`.
   - **Checked:** the design also passes step 1's testbench at the default `NREGS = 32`.
2. **Zba/Zbb (added logic).** Local to decode and the ALU.
   - **Decode:** the 1-bit `alt` field became `funct7` (`instr[31:25]` for OP and for funct3 001/101, else 0, so
     that OP-IMM immediates don't alias funct7 codes).
   - **ALU:** the `if`/`else` chain gained branches ahead of the RV32I cases, one per funct7 group: sh*add,
     min/max, the unary group (selected by the rs2 field, which is the low bits of `b`), rotates, zext.h, orc.b and
     rev8. The RV32I cases kept their structure, with ANDN/ORN/XNOR folded in as an inverted `b`.
   - **New helpers:** three pure functions (`clz`, `ctz`, `cpop`), written as unrolled `for` loops. Rotates are
     slices of `{a, a}` shifted (`uint32_uint32` concatenation). rev8 is nested width-named concatenation builtins.
     orc.b is a loop.
   - **Plumbing:** one call site changed (the ALU now also takes `use_imm`, to tell rol from the OP-IMM unary
     group). No stall or forwarding change was needed. zext.h is an OP instruction with `rs2 = x0`, and the
     dependency checks already ignore x0.
   - **Easy:** loops unroll, and C reads naturally for counts and byte loops.
   - **Awkward:** with no `switch`, it's another `if`/`else` chain. The build grew from ~27 s to ~37 s because each
     new operator is elaborated separately.
3. **No forwarding from MEM (removed logic).** Two edits.
   - `forward()` lost its MEM case and its `mem_t` argument, at its definition and its two calls.
   - The stall's `ex.is_load` became `ex.reg_write`.
   - Nothing else became dead: `mem_t`'s fields are all still used by MEM and WB.
4. **Branches resolved in MEM (deeper pipeline).** Local, because pipeline registers are structs.
   - `mem_t` gained `taken` and `target`. EX computes both into `to_mem`, with `target` loaded only when taken
     (`.target = mem.target` default plus `if (taken)`, a hold path).
   - MEM computes `redirect` and `target` from the register.
   - The clocking section adds one line to squash EX (`mem.valid = to_mem.valid & !redirect`). The existing IF/ID
     squash and PC mux just take MEM's `redirect` instead of EX's.
   - **C ordering pitfall, avoided:** MEM's `target` is copied to a local before `mem = to_mem`, because a register
     read after its update in the body sees the new value.
5. **Data-memory wait states (interface).**
   - **Interface:** a new `riscv()` argument, plus a `DECL_INPUT(uint1_t, dmem_ready)` port and its pass-through
     in `riscv_dut` (there is no adapter.sv).
   - **Core:** one `dmem_wait` wire in MEM, and `if (!dmem_wait) { ... }` around the existing register updates. WB's
     register-file write stays outside the hold, so it repeats, as the spec allows. Reset stays after the hold, so
     it takes precedence.
   - **Easy:** because the whole cycle is one function body with all register updates at the end, "the whole
     pipeline holds" is a single enclosing `if`. A stage-by-stage design would have needed an enable threaded
     through every stage. The study counts the re-indentation as formatting, so the core change is +33 tokens.

## Overall

- **Absorbed well:**
  - Removing logic (step 3).
  - Moving the redirect a stage later (step 4).
  - The global hold (step 5).
  - Why: the clock-by-clock style keeps each stage's logic together, with register updates in one block, and
    struct pipeline registers make carrying a new field a one-line change.
- **Absorbed less well:**
  - The size parameter (step 1). C has no type-level parameters, PipelineC's types are named for their widths, and
    its typedef handling is quirky, so the parameter is preprocessor macros, with an `#if` chain for the index width
    and an in-source definition of the delivered value.
  - Zbb (step 2) is the largest change, but only because of the instructions themselves; it stayed local.
- **Deviations:**
  - `NREGS` is a macro rather than a function or type parameter. The reason is in a comment and above.
  - The core's index type is narrowed only for `NREGS` from 5 to 32. Smaller `NREGS` still uses 3-bit indices,
    which is correct, just not narrowed.
- **Tool problems:**
  - The typedef-as-distinct-type error.
  - No `-D` on the CLI.
  - Both are noted in toolchains/pipelinec/README.md.
  - Builds take ~35-40 s per iteration, and Verilator ~1 minute.
  - The flow's `sim.vcd` is ~1.1 GB, so I deleted it.

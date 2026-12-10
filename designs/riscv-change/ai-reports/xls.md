# RISC-V change study: XLS (DSLX)

Starting point: `designs/riscv/xls/riscv.x`. It's one impl-style proc whose state is the PC, four pipeline-register
structs (`Fetched`, `Decoded`, `Executed`, `Retired`) and `regs: u32[32]`. Each stage is a pure function (`decode`,
`forward`, `execute`, `store`, `load`), and `next` wires them together and writes the next state. The adapter maps
`riscv_dut`'s ports onto the proc's channels, and `codegen.flags` schedules the proc as one stage with no I/O flops.

Every step passed its testbench on its first simulation. There was one tool problem: `toolchains/xls/build.sh`
built nothing for this design (see Tool problems).

## Step 1: RV32E (`NREGS` parameter)

- **Changes:**
  - The proc became `proc Riscv<NREGS: u32 = {u32:32}, RW: u32 = {std::clog2(NREGS)}>`, so `NREGS` defaults to 32
    and `RW` is derived from it. This also added `import std;`.
  - The three structs holding register indices became parametric (`Decoded<RW>`, `Executed<RW>`, `Retired<RW>`),
    with `uN[RW]` fields.
  - All seven functions that take those structs or the register file gained `<RW: u32>` (or `<NREGS, RW>`)
    parametrics: `read_reg`, `decode`, `forward`, `execute`, `store`, `load`. Their call sites infer them.
  - Every `u5:0` literal (4 of them) became `uN[RW]:0`. Decode now slices the fields once and narrows them
    (`i[7:12] as uN[RW]`).
  - The proc's state types, `impl Riscv<NREGS, RW>` and the initial values were updated to match.
  - A new wrapper top `pub proc riscv` spawns `Riscv<u32:16>`, because codegen needs a concrete top. It sits outside
    the core and repeats the four channel parameters.
- **Scope:** 18 core hunks. The change was threaded through the whole file. This was by far the most scattered step.
- **Checked:** the default works. `Riscv::new(...)`, with no arguments, passes the step 1 testbench at 32 registers.
- **Easy:** a derived parametric (`RW = {std::clog2(NREGS)}`) with a default. Parametric inference at call sites
  meant no call site changed.
- **Hard:** DSLX has no module-level parameter scope that structs and functions can share.
  - Each struct and each function carries the width as its own parametric.
  - Typed literals (`u5:0`) name the width, so each one changed too.
  - SystemVerilog-style "declare the width once per typedef" isn't available.

## Step 2: Zba and Zbb

- **Changes:**
  - `AluOp` grew from a `u3` enum (indexed by funct3) to a `u5` enum of 30 operations. RV32I's 8 operations keep
    their funct3 values, so `funct3 as u5 as AluOp` still decodes them.
  - `Decoded.alt` (the SUB/SRA bit) became `alu: AluOp`.
  - A new `alu_op(reg, funct7, funct3, rs2)` does the decode: one `match` on the tuple `(reg, funct7, funct3)`, with
    literal and `_` patterns, read top to bottom like the encoding tables. A nested `match rs2` handles the unary
    operations.
  - `alu` lost its `alt` argument and gained 22 arms. They're mostly one-liners using builtins (`clz`, `ctz`) and
    the stdlib (`std::popcount`, `std::max`/`std::min` on `s32` or `u32`, `std::rotl`/`std::rotr`).
  - `orc.b` is `map(a as u8[4], orc_byte) as u32`, with a small `orc_byte` helper. `rev8` is a concatenation of
    byte slices.
- **Scope:** 10 hunks. The new code is mostly in two functions. Removing `alt` touched the struct, decode, `alu`'s
  two call sites and the initial value.
- **Easy:**
  - Tuple matches with wildcards express the decode directly.
  - The enum match is exhaustive once it names all 30 members (no `_` arm needed).
  - The stdlib covered `cpop`, rotates and min/max.
- **Hard:** nothing beyond verbosity (typed literals in every pattern). Folding SUB/SRA into the enum was a small
  restructure. Keeping `alt` beside a new op field would have been less clean.

## Step 3: No forwarding from MEM

- **Changes:**
  - `forward` lost its `mem` argument and branch. So did `execute`, at both of its `forward` calls and at its own
    call site.
  - The stall condition dropped `ex.op == Opcode::LOAD &&`.
  - Comments were updated.
  - Nothing else only served MEM forwarding: `mem.result` still feeds the store and the load.
- **Scope:** 5 small hunks, and the net change removed code.
- **Easy:** the forwarding sources were explicit function arguments, so removing one is mechanical, and the
  parameter lists show every dependency.
- **Hard:** nothing.

## Step 4: Branches resolved in MEM

- **Changes:**
  - `Executed` gained `redirect: bool` and `target: u32`.
  - `execute` returns only `Executed` (it used to return a `(Executed, redirect, target)` tuple) and fills the two
    new fields.
  - In `next`, the redirect is `mem.valid && mem.redirect`, and fetch goes to `mem.target`.
  - The value written to `mem` gets the same squash as `ex`: `Executed { valid: executed.valid && !redirect,
    ..executed }`.
  - The redirect already took priority over the stall, so the existing PC and `id` updates needed no change.
  - The initial value gained two fields.
- **Scope:** 7 small hunks, local to the struct, `execute` and `next`.
- **Easy:** moving a value into a pipeline register means adding a struct field. Struct update syntax (`..x`) makes
  squashing one more stage a one-liner, in the same style as the existing ones.
- **Hard:** nothing.

## Step 5: Data-memory wait states

- **Changes:**
  - The receive on the data memory's response channel became conditional and blocking:
    `recv_if(join(), self.dmem_rdata, access, u32:0)`, where `access` means MEM holds a valid load or store.
  - The adapter gained the `dmem_ready` port and drives `_dmem_rdata_vld` from it (it used to be `1'b1`).
- **Scope:** one core hunk (2 lines plus a comment), plus the adapter.
- **How it works:** XLS's channel semantics do the rest. Until a predicated blocking receive is valid, the activation
  can't complete. So no state is written, and the whole pipeline holds, with no extra hold logic.
  - IF re-fetches the same PC. WB's write doesn't repeat. Stalls and squashes don't take effect, because their state
    writes don't happen.
  - The store keeps presenting its request, because the request is computed combinationally from the held state.
  - In the generated Verilog, `p0_stage_done` includes `_dmem_rdata_vld | ~access` and gates every state register's
    load enable.
- **Easy:** this was the language's best fit. A wait state is exactly what a channel handshake is.
- **Hard:** nothing.

## Overall

- **Absorbed well:**
  - **Steps 3 and 4:** the stages are pure functions with explicit inputs and struct outputs, so moving or removing
    a path means editing an argument list and a struct.
  - **Step 5:** the core's memory interface was already a channel, and a stall is the channel's own backpressure.
    The interface change cut across the pipeline in the spec, but in DSLX it was one line, because the proc's
    activation is all-or-nothing.
- **Absorbed poorly:**
  - **Step 1:** a size parameter had to be threaded as a parametric through every struct and function that mentions
    a register index, and through each typed literal. It also needed a concrete wrapper proc.
  - **Step 2:** cost tokens rather than structure. DSLX's typed literals (`u7:0b0100000`, `u3:0b100`) make a decode
    table bulky.
- **Deviations:** none from the study's choices that I'm aware of.
  - The pipeline registers are proc state and are written on every completed activation, as in the base design.
  - The new `Executed.target` is loaded every cycle, like the base design's other pipeline-register fields.
  - XLS still forces reset on all state, including the register file (see the base design's report), and that's
    unchanged here.
- **Tool problems:**
  - `toolchains/xls/build.sh` took the top's name from the design's directory name (`riscv-change`). It found no
    `.x` file, generated nothing, and wrote an empty `build.log`, so `bin/compare` said "build failed".
  - I fixed it in `build.sh`. When there is no `dropin`, it now uses `change.toml`'s `base` (`riscv`), falling back
    to the directory name. The fallback tolerates a missing `change.toml`, and the ring still builds.
  - This is outside the files the brief lists, but without it nothing builds. Noted in `toolchains/xls/README.md`.
  - No compiler errors or miscompiles came up in any step.

## Recorded results

`bin/compare riscv-change xls` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | xls | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 3,615 / None / None / 3,878 / 4,135 | 2,906 / None / None / 3,018 / 3,125 |
| sky130 area (µm²) / flops | 73,390 / 914 | 60,524 / 882 |
| Logic depth | 37 | 28 |
| Power / tool-gated power (mW) | 7.3021 / 5.4855 | 6.9217 / 4.5026 |

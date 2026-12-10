# RISC-V change study: Kanagawa

The base (`designs/riscv/kanagawa/riscv.k`) is RTL in Kanagawa syntax: a `[[latency(0)]] tick` method computes one
cycle, the pipeline registers are `optional<struct>` class members, the memories are callbacks, and free `inline`
functions (decode, forward, alu, redirect, load/store lanes) do the work. All five steps kept that structure. Each
step passed its testbench on the first or second compile (bench: 6174, 6142, 6696, 7374, 7529 cycles).

## Step 1: register count as a parameter (RV32E)

- `class Riscv` became `template <auto NREGS = 32> class Riscv`; `uint32[NREGS] _regs`; `RiscvDut` instantiates
  `Riscv<16>`.
- Register indices are `index_t<NREGS>` (the library's "wide enough for 0..N-1" alias): the three pipeline-register
  structs that carry them (`Decoded`, `Executed`, `Retired`) became struct templates, and so did the seven free
  functions that take them (`decode`, `forward`, `result`, `redirect`, `wstrb`, `wdata`, `load`), each gaining a
  `template <auto NREGS>` line and `<NREGS>` on its struct types. The narrowing itself is free: assigning the
  instruction's 5-bit field to `index_t<NREGS>` truncates silently; ID's register-file read casts explicitly.
- Not local: 17 hunks, because the parameter is a type parameter of everything that touches a register index, and
  the structs and functions are free-standing, outside the class (as the base wrote them), so a class-level `using
  Reg = index_t<NREGS>` can't reach them. Deduction helped: callers write `forward(r, val, wb)` without `<NREGS>`;
  only `decode<NREGS>(...)` (nothing to deduce from) names it. Checked at the default too: `Riscv<>` passes step 1's
  testbench.

## Step 2: Zba and Zbb

- The ALU's operation, previously `cast<AluOp>(funct3)` plus an `alt` bit (instr[30]), is now decoded in ID into a
  30-value `AluOp` enum (`Decoded.alu_op` replaces `alt`), by a new `decode_alu_op` (a `switch` on funct7 with
  `mux(funct3, ...)` rows; OP-IMM's unary ops by the rs2 field). That replaced the old 3-bit enum and its use in
  `result`; the ALU `switch` grew from 8 to 30 cases plus an `orc_b` helper.
- The library's `data.bits` supplied most of Zbb: `rotl`, `rotr`, `highest_one`/`lowest_one` (clz/ctz, as
  `optional` indices), `pop_count`, `reverse_bytes` (rev8). `sext.b/h` reuse the core's `sext` template; `orc.b` is a
  `static for` over `cast<uint8[4]>`.
- Local to decode and the ALU (12 hunks, all additions there); nothing else changed: the forwarding and the stall rule
  already treat OP-IMM as reading `rs1` only, and `zext.h`'s `rs2 = 0` never matches.
- Friction: a call's result can't be member-accessed (`highest_one(a).value` is a parse error), so `msb`/`lsb` are
  bound to `const`s first. Widening arithmetic made `(a << 3) + b` correct without width bookkeeping (the assignment
  truncates).

## Step 3: no forwarding from MEM

- `forward` lost its `mem` parameter and its MEM line; the load-use stall dropped its `op == LOAD` term, becoming a
  stall on any dependency on EX. 4 hunks, local. Nothing else was MEM-forwarding-only (MEM's `result` still feeds
  `dmem` and WB).

## Step 4: branches resolved in MEM

- `Executed` gained `optional<uint32> target` (the existing `redirect` function's result, computed in EX); the
  squash moved from EX to MEM (`mem.is_valid && m.target.is_valid`, both flip-flops), `_pc` takes `m.target.value`,
  and EX's instruction no longer enters MEM on a squash (`_mem = make_optional(ex.is_valid && !squash, ...)`). ID
  and EX were already squashed through the existing `squash` term. 5 hunks, local.
- Easy: an `optional` field in a pipeline-register struct carries "taken, and where" as one value, and sequential
  semantics with `const` snapshots of the registers mean moving the decision a stage later is just reading it from a
  different snapshot.

## Step 5: data-memory wait states

- The `dmem` callback now returns `optional<uint32>` (valid = ready) in both `Riscv` and `RiscvDut`; the adapter
  gained the `dmem_ready` port and packs `{dmem_rdata, dmem_ready}` into the callback's result port.
- The hold: one `const bool hold` in MEM and an `if (!hold)` around the existing pipeline-register updates (indented,
  otherwise unchanged); reset still follows and overrides. A held pipeline loads nothing (`_wb` holds, so WB's
  register write repeats with the same value), and IF refetches the held PC. 2 core hunks plus the callback
  declarations and the adapter.
- Easy: "the whole pipeline holds" is one enclosing `if`, since every register is written in one place, and the
  ready/data pair is the library's `optional`, so no new port plumbing beyond the adapter.

## Overall

- Absorbed well: steps 3-5 (small, local edits to one method), and step 2's operations (library bit functions,
  enums, `switch`, `mux`). The tick-per-cycle style makes pipeline-structure changes cheap: all state updates are
  together at the end of `tick`, so a squash moving a stage or a global hold touch a handful of lines.
- Absorbed poorly: step 1. The register-index width is a type, and Kanagawa's types for it live in free-standing
  struct and function templates, so the parameter threads through every struct and function that carries a register
  index (most of the core's declarations), even though no logic changed.
- Deviations: none from the study's designer choices. The base's pattern of loading a pipeline register's payload
  whatever its valid bit (`make_optional(valid, x)`) is kept for the new `target` field.
- Tool problems: none new beyond the parse error above (noted in `toolchains/kanagawa/README.md`, with the
  template-parameter and `optional` callback idioms).

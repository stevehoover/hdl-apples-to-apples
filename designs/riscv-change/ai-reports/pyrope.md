# RISC-V change study: Pyrope

Starting point: `designs/riscv/pyrope/riscv.prp`, one file. It has a one-hot `enum Kind`, a tuple `type` per
pipeline register (named for the stage it feeds), one `reg` of each in `pub mod riscv`, `wire`s for the backward
signals (stall, redirect, target), small `comb`s (`forward`, `alu`, `taken`), a `reg regs:[32]U32:[ordering="fwd"]`
write-through register file, and a `pub mod riscv_dut` wrapper that renames the clock and reset. Everything stayed in
the one file; no adapter, no `build.sh` change. Steps 1, 3 and 4 passed on their first build; step 2 took two failed
builds (syntax/typing, below); step 5 passed first time.

## Step 1: NREGS parameter, RV32E

- `pub mod riscv<NREGS=32>`: a constant generic with a default, bound by the wrapper as `riscv<NREGS=16>(...)`.
- A body-local `type Reg = Unsigned(bits=std.clog2(NREGS))` names the index width once. The file-scope tuple types
  that carry register numbers (`Ex`, `Mem`, `Wb`, `Write`) became parameterized aliases `type Ex<R> = (..., rd:R)`,
  used as `Ex<Reg>`; `forward` became `comb forward<R>(r:R, ...)` with `R` inferred from its typed arguments.
- The three field extracts narrow with `wrap const ra:Reg = instr#[15..<20]` (5 hunks in the core, 2 more in the
  wrapper and its comment). The register file became `[NREGS]U32`.
- Default checked: the wrapper at the default (`riscv(...)`, 5-bit indices, 32-entry memory) also passes step 1's
  testbench. lhd emits both `module riscv` (the default) and the `NREGS=16` binding.
- **Easy:** generics with defaults and parameterized tuple aliases are first-class; the width lives in one alias.
- **Hard:** the tuple types sit at file scope, outside the generic's scope, so they had to become generic themselves
  (a `<R>` on four types and on `forward`) rather than just reading `NREGS`. Moving them into the `mod` body would
  have worked too but would have restructured more.

## Step 2: Zba and Zbb

- **Decode (ID, one field):** `Ex.alt:Bool` (instr[30]) became `f7:U7`: instr[31:25] for OP and for OP-IMM's shift
  group (funct3 1 and 5), else 0, so that `addi`-style immediates can't select a Zb operation. The stall rule needed
  nothing: OP-IMM already reads only `rs1`, and `zext.h`'s `rs2` is x0.
- **ALU:** `alu(funct3, f7, imm, a, b)` keeps its `match funct3`; each arm with new operations got an inner
  `match f7` (parallel, exclusive) whose `else` is the base operation. `imm` (a constant at each of the two call
  sites) separates OP-IMM's unary group from `rol`, the one encoding clash at funct3 = 1, funct7 = 0b0110000.
  `sh*add`, `andn`/`orn`/`xnor`, min/max (on shared `sa`/`sb` signed views), `zext.h`, rotates
  (`(a << sh) | (a >> (32 - sh))`, no width games thanks to unlimited-precision integers plus `wrap`), `orc.b` (a
  4-iteration `for`) and `rev8` (a bit-packing tuple) are a line each.
- **Unary group:** a new `comb unary(sel, a)` with one `for` loop computing `clz`, `ctz` and `cpop` as `mut`
  accumulators, then a `match sel`.
- 8 hunks, all in the ALU plus the one decode field and its two call sites. Local.
- **Easy:** expression `match`es nest; `#sext[0..<8]`, slices and tuple packing make the byte/halfword operations
  short; comptime `for` loops over runtime bits are natural for the bit counts.
- **Hard:** binary literals must be written `0ub0100000` (`0b...` is an error); a concat as a `match` arm's value is
  rejected ("concat's destination must declare ... width") although the `match` is assigned to a typed output, so
  `rev8` is bound to a typed `const` first. The loops nearly tripled the generated Verilog (756 to 2,094 lines).

## Step 3: No forwarding from MEM

- `forward` lost its MEM operand and arm; the `mem_w` constant (MEM's write, only used by forwarding) and its two
  call-site arguments went. `Write` stays for WB's write (forwarding and the register-file write).
- The stall dropped `ex.kind == Kind.Load`, so it now stalls on any dependency on EX's instruction.
- 4 hunks, all local; a net removal.

## Step 4: Branches resolved in MEM

- `Mem` gained `redirect:Bool` and `target:U32`. EX's decision and target moved from the `redirect`/`target` wire
  assignments into the `mem` tuple assignment; MEM now drives the wires: `redirect = mem.valid and mem.redirect`,
  `target = mem.target`. `mem.valid` gained `and not redirect` to squash EX. IF's and ID's squash, and the redirect's
  priority over the stall, were already there.
- `mem.redirect` is a payload bit qualified by the reset `mem.valid`.
- 3 hunks. The `wire`s made the move a matter of changing who drives them; IF's code didn't change.
- (Step 4 loaded `mem.target` every cycle. Step 5 fixed that, below.)

## Step 5: Data-memory wait states

- New `dmem_ready:Bool` input on `riscv` and `riscv_dut` (and passed through the wrapper's call).
- A new `wire hold`, driven in MEM: `mem.valid and mem.kind in (Kind.Load, Kind.Store) and not dmem_ready`.
- Hold paths: IF's `elif not stall` became `elif not (stall or hold)` (a load or store in MEM never redirects, so
  `redirect` needn't test it); the `ex`, `mem` and `wb` assignments are wrapped in `if not hold { ... }`. Store
  outputs and the WB register write needed no change (a held store keeps presenting; WB's write repeats).
- Also fixed here: the MEM target register had loaded a don't-care every cycle since step 4. It now holds
  (`target=mem.target` in the tuple, then `if ex.valid and jump { mem.target = ... }`), a separate `const jump`
  holding the decision. Step 5 was re-recorded once to include that fix (its `records` is 2).
- 8 hunks: the signal had to reach every stage register, but each stage needed only a guard.
- **Easy:** a `wire` assigned in MEM and read in IF; `if not hold` around a whole-tuple assignment is the hold path.
- **Hard:** nothing in the language; one ordering detail (a field assignment after the tuple assignment overrides it)
  worked as hoped.

## Overall

- **Absorbed well:** the parameter (generics with defaults, parameterized type aliases), the removal (deleting a
  `comb` operand and a stall term), the deeper pipeline (`wire`s for backward signals mean moving a signal's driver
  to a later stage doesn't touch its readers), and the hold (one `wire`, a guard per stage). Pyrope's `wire` +
  tuple-per-stage structure kept every step local to the code it concerned.
- **Absorbed less well:** Zba/Zbb was the largest change (+918/-317 core tokens), mostly inherent new logic; the
  friction was syntactic (signed binary literals, typing a concat in a `match`). Step 1 had to thread a type generic
  through four file-scope tuple types and a `comb` because those types can't see the `mod`'s generic.
- **Deviations:** the `mem` tuple still loads `data` and other payloads every cycle, as the base does; only the new
  `target` field got a hold path. `f7` (like the base's `alt`) loads every cycle as part of `ex`.
- **Tool problems:** none blocking; README gotchas added (generic defaults emit both modules, `0ub` literals, concat
  in a `match` arm, `for`-loop counts and generated size, field-after-tuple override).

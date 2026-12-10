# RISC-V change study: MyHDL

Starting point: `designs/riscv/myhdl/riscv.py`. It is a single `@block riscv_dut` (flat ports, so no adapter) with one
`@always_comb` generator per piece of stage logic. The pipeline registers are `Bundle` interfaces (objects whose
attributes are signals), built by `decoded()`/`executed()`/`retiring()` factories. A generic `register` block makes one
`dff` sub-block per field, with an optional hold. Valid bits and the PC are in one `@always_seq` with a synchronous
reset. Every step passed its testbench, and only step 2 had a failed build (one conversion error). There were no tool
problems beyond that.

## Step 1: RV32E (`nregs` block argument)

- **Changes:**
  - `riscv_dut` gained `nregs=32`. A block's non-signal arguments are elaboration parameters, not ports.
    `r = (nregs - 1).bit_length()` is the index width.
  - The three bundle factories take `r` for `rd`/`rs1`/`rs2`. The register-file list has `nregs` entries.
  - The instruction's shadow slices for `rd`/`rs1`/`rs2` are narrowed to `i(7 + r, 7)` etc., so every index is `r`
    bits from decode on.
  - `__main__` converts with `nregs=16`. I also checked `nregs=32` against step 1's testbench: it passes.
- **Scope:** 4 core hunks. Local: the factories carry the width to every stage.
- **Easy:** Python is the elaboration language. A keyword argument is the natural parameter, and the generated
  Verilog is specialized (`regs [0:16-1]`), with no parameter in the port list.
- **Hard:** nothing. The factories were module-level functions, so they gained an argument rather than closing over
  the parameter.

## Step 2: Zba and Zbb

- **Changes:**
  - A second `enum`, `Zb` (`NONE`, `SHADD`, `MINMAX`, `ROT`, and the eight unary operations), and a `zb` field in
    `decoded()`. Funct7/imm constants sit beside the existing opcode and funct3 ones.
  - Decode adds nested `if`s on the new `funct7`/`funct12`/rs2-field shadow slices under the OP and OP-IMM branches.
  - `SHADD`, `MINMAX` and `ROT` are refined by `funct3` in EX, as the base ALU uses `funct3`.
  - `andn`/`orn`/`xnor` needed no decode: they are funct7 `0100000` (bit 30), which the base decode already carries
    as `alt` (as for `sub`/`sra`). The ALU's XOR/OR/AND branches gained an `if ex.alt:` with `~op_b`.
  - A new `@always_comb bitmanip` generator computes the `zb` result. `result()` gains one `elif ex.zb != Zb.NONE`.
    Forwarding needed nothing, and neither did the stall rule: the unary ops are OP-IMM, which already reads only
    `rs1`.
- **Operations:**
  - `clz`/`ctz`/`cpop` are `for` loops over bits on a generator variable (`intbv(0, min=0, max=33)`). `ctz` uses
    `downrange`.
  - `orc.b` sets a 4-bit per-byte "nonzero" variable in one bit loop and spreads it in another (`zb.next[k] =
    nonzero[k // 8]`).
  - `rev8` is an elaboration-time `ConcatSignal` of `a`'s byte slices, like the immediates.
  - Rotates are `(a << s) | (a >> (32 - s))`.
  - `sext`/`zext` reuse the slicing and `.signed()` from the load path.
- **Scope:** 14 hunks, all additive except the three logical-op branches. Local to decode, the EX ALU and the result
  mux. Nothing was threaded.
- **Easy:** `enum` plus `if`/`elif` decode reads directly. Generator variables and loops make the counting
  operations a few lines each, and they convert to synthesizable `for` loops.
- **Hard:**
  - The one failed build was a known gotcha. Writing min/max's comparison as a conditional expression inside `!=`
    crashed conversion (`'IfExp' object has no attribute 'signed'`). Splitting it into an `if`/`else` on a `bool`
    variable fixed it.
  - The convertible subset rules out a loop-variable slice (`a[8*k+8:8*k]`), so the per-byte operations are bit
    loops or elaboration-time `ConcatSignal`s rather than the obvious byte loop.
  - There is no record or `case` table decode, so the encodings are spread over `if` chains.

## Step 3: No forwarding from MEM

- **Changes:**
  - `forward` lost its `mem` argument and its MEM branch, and the two instantiations lost `mem`.
  - `hazard` dropped `ex.kind == Kind.LOAD`, so it stalls on any EX instruction that writes a nonzero `rd` that ID
    reads. Its comment was updated.
- **Dead logic:** none beyond that. `mem.load` and `mem.result` are still used by the MEM stage itself.
- **Scope:** 4 small hunks: the block, its two calls, and the stall condition.
- **Easy:** forwarding was already a small block per operand, so removing the path was deleting one branch and an
  argument.

## Step 4: Branches resolved in MEM

- **Changes:**
  - `executed()` gained `jump` and `target` fields. `control_transfer` in EX now drives `exe.jump`/`exe.target`
    instead of `redirect`/`target` wires, and the standalone `target` signal is gone.
  - A new MEM generator `jump` drives `redirect = mem.valid and mem.jump`, so the redirect and its target come from
    the EX/MEM flops.
  - In `control`, the PC loads `mem.target`, and `mem.valid` takes `ex.valid and not redirect`, which squashes EX.
    IF and ID were already squashed by redirect, and redirect already took priority over the stall.
- **Scope:** 10 hunks (one is a re-wrapped line from step 2). Mostly local: the new fields travel in the existing
  EX-to-MEM `register`, because `register` is generic over a bundle's fields. No new register logic was written.
- **Easy:** adding a field to a stage's bundle factory adds its flip-flops automatically.
- **Deviation:** `mem.target` loads every cycle, like the rest of the base design's reset-less payload registers,
  rather than holding when no jump is in EX. Holding only it would need a separate `register` with its own hold
  signal. I kept the base implementation's per-stage register structure.

## Step 5: Data-memory wait states

- **Changes:**
  - A `dmem_ready` port after `dmem_rdata` (a block argument; `__main__` passes a `bool` signal).
  - A new MEM generator `wait_state` drives `dmem_wait`.
  - The ID register's `hold` ORs in `dmem_wait`. The ID/EX, EX/MEM and MEM/WB `register`s get `hold=dmem_wait`.
  - The body of the `control` `@always_seq` (PC and valid bits) is wrapped in `if not dmem_wait:`, so the hold takes
    precedence over stalls, bubbles and redirects.
  - A waiting store keeps its address, strobes and data because the MEM register holds. WB repeats its write.
- **Scope:** 5 hunks. The hold reaches every stage, but through one argument per `register` call plus one
  enclosing `if`. The re-indent of `control` is the only non-local edit.
- **Easy:** the `register`/`dff` blocks already had an optional hold. Port direction is inferred, so adding an input
  was one argument with no declaration.
- **Hard:** `@always_seq` has no clock-enable form, so the valid bits needed an enclosing `if` and a re-indent.
  Avoiding `wait` as a signal name (it's a Verilog keyword, and MyHDL doesn't check names) took a longer name.

## Overall

- **Absorbed well:**
  - The size parameter (step 1): a keyword argument specializes the converted module.
  - Pipeline additions (steps 4 and 5): fields added to a bundle factory get flip-flops from the generic `register`
    block, and a hold reaches every stage register through an argument.
  - Removing forwarding (step 3): forwarding was a small block per operand.
- **Absorbed less well:**
  - Zba/Zbb (step 2) was the largest change, as it is for every language, and MyHDL adds friction. The convertible
    subset is narrow (no conditional expressions inside operations, no loop-variable slices, no records or decode
    tables), so the bit tricks take bit loops or elaboration-time `ConcatSignal`s, and decode is long `if` chains.
  - Simulation and conversion disagree silently on widths. Rotates rely on Verilog sizing and `modbv` wrapping
    agreeing, which they did here.
- **Deviations:**
  - `mem.target` loads every cycle (step 4), consistent with the base design's unheld payload registers.
  - The register file still isn't reset, and the valid bits/PC are the only reset state.
- **Tool problems:** one conversion crash, already in the README (`IfExp` inside a comparison). I added a README
  note that loop-indexed bit selects and generator variables convert fine, which is what the counting and per-byte
  operations rely on.

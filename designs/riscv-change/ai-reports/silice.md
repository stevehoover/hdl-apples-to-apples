# RISC-V change study: Silice

Starting point: `designs/riscv/silice/rv32i.si`. It is one `rv32i` unit whose `always` block holds the pipeline
`IF -> ID -> EX -> MEM -> WB`:

- variables assigned in a stage trickle down to later stages;
- `^=` assignments carry hazard, redirect, target and bypass signals back to earlier stages in the same cycle;
- IF holds by re-assigning its unit-level `pc`/`instr`/`valid` (reading them gives ID's values);
- a `main` unit wraps it for the host framework (`riscv_dut.framework.v`, unchanged throughout).

Everything stayed in `rv32i.si`.

## Step 1: NREGS parameter, RV32E

- `NREGS` became an instantiation parameter, the natural form for Silice. The unit defaults it in Lua
  (`$$if not NREGS then NREGS = 32 end`) and derives `$$RW = clog2(NREGS)`. `main` instantiates
  `rv32i cpu<NREGS=16>`.
- The register file became `xregs[$NREGS$]`.
- Six register-number declarations became `uint$RW$`. The three bitfield reads are sliced
  (`Rtype(instr).rs1[0,$RW$]`) rather than truncated silently.
- I checked the default: with `main`'s parameter removed, the core builds 32 registers and passes step 1's
  testbench.
- **Easy:** the parameter is a Lua variable, spliced anywhere. Unlike module parameters, the top unit needs no
  wrapper, since `main` already is one.
- **Hard:** nothing much. As in the base, widths are spelled per declaration, so narrowing touched each one (3
  hunks).

## Step 2: Zba and Zbb

All in EX, plus decode:

- **Decode (ID):** the bitfield's `unused1, alt, unused2` became `funct7`. ID decodes `funct7`, masked to OP and to
  OP-IMM's shift group (funct3 `?01`), and derives `alt` from it. `alt` now also selects ANDN/ORN/XNOR, which reuse
  the base logic ops with an inverted operand (`logic_b`).
- **ALU (EX):** the `switch (funct3)` became the `default` of a new `switch (funct7)`. Its arms:
  - `sh*add`: `(a << funct3[1,2]) + op_b`;
  - min/max: one `?:` over shared `lt`/`ltu`, which `slt`/`sltu` now also use;
  - `zext.h`, `orc.b`, `rev8`: concatenations and replications;
  - rotates: an indexed part-select of `{a, a}`;
  - the unary ops: a nested `switch` on the rs2 field.
- **Bit counts:** `clz` and `ctz` are `$$for`-generated priority chains, in which the last assignment wins under
  sequential semantics. `cpop` is a Lua-built sum (`$table.concat(bits, ' + ')$`).
- The stall rule needed nothing: the unary ops and `rori` are OP-IMM, which reads only `rs1`.
- **Easy:** nested `switch`es with block bodies. Lua generation replaces loops and functions, which Silice's always
  blocks lack.
- **Hard:**
  - Accumulating `cpop = cpop + a[i,1]` in the `$$for` was rejected as "a combinational cycle" (one build
    failure), so the sum is built in Lua instead.
  - Declarations had to stay before the switches, because of the base's trickle bug.
  - The step passed on its first simulation.

## Step 3: No forwarding from MEM

- I deleted `mem_rd`/`mem_result` and their `^=` in MEM, and EX's forwarding lost its MEM arm.
- `ex_load_rd` became `ex_rd` (`valid ? rd : 0`, no longer only for loads).
- **Bug exposed (one failed simulation, `auipc`):** IF gave the hazard priority over a redirect for its `valid`.
  That was harmless while only loads stalled. A JAL in EX now both writes `rd` and redirects, so the squashed
  instruction survived. IF's `valid` now gives the redirect priority (`~redirect & (hazard ? valid : 1)`).
- **Local:** 6 small hunks. The MEM bypass was two `^=` wires and one ternary arm.

## Step 4: Branches resolved in MEM

- EX computes `jump`, which trickles to MEM. It is declared before the switches, because of the trickle bug.
- MEM drives `redirect ^= valid & jump` and `target`.
- EX squashes its own instruction on a redirect (`valid = valid & ~redirect`).
- IF and ID needed nothing: their redirect handling already had priority (step 3).
- **The target register (a Silice pitfall):** I first wrote `if (valid & jump) { jump_target = ...; }` on a
  unit-level variable, to hold it otherwise. It simulated correctly, but the generated Verilog loaded the target
  every cycle and the `if` was empty. For a variable first assigned in a stage, the unassigned value is the stage's
  uninitialized input, so Silice treats it as don't-care. `jump_target vv= ...` (an "after pipeline" register that
  later stages read the next cycle) gives a register with a real hold path.
- **Easy:** trickling. Carrying `jump` to MEM is just using it there.
- **Size:** 4 hunks.

## Step 5: Data-memory wait states

- **The language gap:** this step hit a limit of the base's construct. A pipeline in an always block has no stall:
  - `stall` is rejected there;
  - every trickling register loads every cycle;
  - wrapping the pipeline in `if (~hold)` doesn't help (I checked: its registers still shift).
- **The idiom used:** the one the base already used for IF, also used by Silice's ice-v swirl (`instr = hold ?
  exec.instr : instr`). Each stage holds by re-assigning what it passes on from the next stage's values, published
  back with `^=`. Each pipeline register's input is then `hold ? Q : new`, a hold path as the study requires.
- **What changed:**
  - **Interface:** `dmem_ready` was added to `rv32i`'s and `main`'s ports, plus a `$$pin.dmem_ready` line for the
    framework.
  - **The hold signal:** `hold ^= valid & (load | store) & ~dmem_ready` in MEM.
  - **IF:** `hold` added to IF's three hold conditions and the PC's.
  - **ID→EX and EX→MEM:** Lua lists of the variables crossing each boundary (20 and 8, with widths) generate:
    - the `ex_*`/`mem_*` wire declarations;
    - the `^=` publishing at the top of EX and MEM;
    - an `if (hold) { ... }` re-assignment block at the end of ID and EX.
  - **MEM→WB:** one line (`if (hold) { rd = wb_rd; result = wb_result; }`), because WB already published those.
- The published `ex_valid`/`ex_rd` replaced step 3's `ex_rd` wire in the hazard.
- **One build failure:** that `ex_rd` name clash.
- **Determinism:** I first iterated Lua tables keyed by name with `pairs()`. The generated Verilog then changed from
  build to build (Lua 5.3 seeds its hashes), which would make synthesis results irreproducible. The lists are now
  ordered (`ipairs`).
- **Hard:**
  - The change had to be threaded through every stage boundary: 10 core hunks, the most of any step.
  - Its size scales with the number of pipeline variables rather than the number of stages. Lua generation keeps
    that to one list entry per variable, but the list duplicates knowledge the trickling otherwise infers.
  - Any variable missing from a list would silently fail to hold. I checked the generated Verilog's pipeline
    registers against the lists.
- **Easy:** everything else (hold priority over stall/bubble, a waiting store's outputs, WB's repeated write) fell
  out of holding the registers.

## Overall

- **Absorbed well:**
  - the parameter (step 1: Lua splicing, and `main` is already the wrapper);
  - the removal (step 3);
  - the deeper pipeline (step 4). Trickling makes carrying a value one stage further free, and `^=` makes a
    later-stage redirect a one-line move.
  - The added logic (step 2) was the most code but stayed in EX's `switch`.
- **Absorbed poorly:** the pipeline-wide hold (step 5). Silice's pipeline construct is what keeps the base compact
  (no stage-register declarations), and it is exactly what can't hold in an always block. The alternatives were
  worse:
  - an algorithm pipeline's `stall` bubbles the next stage and brings an FSM and start-up cycles;
  - explicit per-stage registers would be a rewrite;
  - clocking the core from a clock gate (as the ring's `@low-power` variant does) would change the hardware.
- **Silently wrong or surprising (each caught by reading the generated Verilog, not by simulation):**
  - the dropped conditional assignment (step 4);
  - the nondeterministic Lua iteration (step 5).
- **Deviations:** none from the spec.
  - Designer choices kept: control-only reset; the jump target and all pipeline registers hold rather than load
    during a hold; the jump target loads only for a redirecting jump.
  - As in the base, the payload registers still load during bubbles: trickling registers have no enable other than
    the hold built here.
  - `clz`/`ctz`, being locals with constant initializers, also get dead reset registers in the generated Verilog
    (never read; synthesis removes them, like the base's `alu` register).
- **Tool problems:** no tool bugs beyond the pitfalls above. Gotchas added to `toolchains/silice/README.md`:
  - the parameter default;
  - no hold for always-block pipelines;
  - `vv=` for held registers;
  - conditional re-assignment of locals;
  - `pairs()` nondeterminism.

# RISC-V change study: Veryl

Starting point: `designs/riscv/veryl/src/riscv.veryl`, one module. It has an `Opcode` enum, a struct for each
pipeline register (named for the stage it feeds), reset valid bits beside them, `let` declarations and
`case`/`switch`/`if ? :` expressions for each stage's logic, one `always_ff` with `if_reset` for the control state,
and an unreset `always_ff` for the payloads. Each step passed its testbench on its first simulation, after `veryl
fmt`/`veryl check` were clean. Everything stayed in the one file (`src/riscv.veryl`); `Veryl.toml` didn't change.

## Step 1: NREGS parameter, RV32E

- The module became `Riscv #(param NREGS: u32 = 32)`, with `const RW: u32 = $clog2(NREGS)`.
- `RW` replaced the 5-bit register-index width in the three structs (5 fields), the two functions' arguments, and
  the three `instr[...]` field slices (`instr[15+:RW]`). The register file became `[NREGS]`.
- `riscv_dut` is now a thin wrapper, `inst u: Riscv #(NREGS: 16)`, outside the component markers, as the ring's
  `ring_dut` is. Its reset port became `rst`, as in `Ring`; the wrapper keeps the spec's `reset` name.
- I checked the default by simulating with `NREGS: 32` too: step 1's testbench passes.
- **Easy:** a module parameter and a derived `const` are SystemVerilog's; struct fields sized by a module constant
  just work.
- **Hard:** a value parameter can't be overridden on the top module that the flow instantiates without parameters.
  So the step adds a wrapper (the extra hunks in "total"). Narrowing touches every declaration of an index, because
  the original spelled `logic<5>` in each place rather than naming the width once.

## Step 2: Zba and Zbb

All the changes are in EX's ALU, plus one decode line. No new control signal was needed. The stall rule didn't
change: OP-IMM already reads only `rs1`, and `zext.h`'s `rs2` is x0.

- **Decode:** EX's `alt` bit (instr[30]) became `funct7`: instr[31:25] for register-register ops and for OP-IMM's
  shift group (funct3 `?01`), else 0. Masking it keeps `addi` and friends' immediates from selecting a Zb op.
- **ALU:** `alu` became a `case ex.funct7` whose `default` arm is the old `case ex.funct3`. The new arms:
  - `sh*add`: `(a << funct3[2:1]) + b`;
  - min/max: one line over the shared `lt`/`ltu`, which `slt`/`sltu` now also use;
  - `zext.h`, `orc.b`, `rev8`: concatenations, with `repeat` for `orc.b`;
  - rotates: one `{a, a} >> rot_amt` shifter, with a left rotate as a right rotate by `0 - shamt`;
  - the unary ops: a separate `let unary` (a `case` on the `rs2` field).
- `andn`/`orn`/`xnor` are the base logic ops with `op_b` inverted when `alt` is set (`logic_b`).
- **Bit counts:** `clz`, `ctz` and `cpop` are three small functions with `for` loops.
- **Easy:** expression-oriented `case` nests naturally (a `case` as a `default` arm), and `repeat` and concatenation
  cover the byte ops in one line each.
- **Hard:** nothing in the language. I wrote the loops rather than use `$std`'s `lzc`/`countones`: those would need a
  bundle build target, and `countones` is a module, not a function. A nested `if ? : case {...}` came out badly from
  `veryl fmt`, so the unary ops got their own `let` (README).

## Step 3: No forwarding from MEM

- `forward` lost its MEM arm. It is now one `if ? :` on the existing `wb_writes`, the same test `read_reg` uses.
- The stall dropped its `ex.op == Opcode::LOAD` term.
- Nothing else used the MEM path: `mem.result` still drives `dmem_addr` and WB.
- **Two hunks, purely local.** The `switch` expression made the removal a matter of deleting an arm.

## Step 4: Branches resolved in MEM

- `MemReg` gained `jump` and `target`.
- EX's `redirect` became `jump`, the decision without the valid bit. `redirect` moved to MEM as
  `mem_valid && mem.jump`, so the redirect starts from flip-flops.
- The PC takes `mem.target`, and `mem_valid` gains `&& !redirect` to squash EX. IF and ID were already squashed by
  `redirect`, and its priority over `stall` was already there.
- The target register loads only `if ex_valid && jump` (a hold path), so it doesn't load don't-cares. `mem.jump` is
  a payload bit, qualified by the reset `mem_valid`.
- **Easy:** the pipeline register is a struct, so carrying two more values across is two field declarations and two
  assignments. Because the signal kept the name `redirect`, the control block hardly changed.
- **Six hunks**, all short.

## Step 5: Data-memory wait states

- `dmem_ready` was added to both modules' ports and to the wrapper's instance (a `name,` connection).
- `hold` is one `let` in MEM.
- The control `always_ff`'s `else` became `else if !hold`. That holds the PC and all the valid bits, so the hold also
  overrides the stall's bubble.
- The payload `always_ff` is wrapped in `if !hold`.
- Nothing else is needed:
  - a waiting store keeps presenting its outputs because MEM holds;
  - a redirect can't coincide with a hold (MEM holds a load/store, not a jump);
  - WB's write repeats harmlessly.
- **Easy:** one enable on each of the two sequential blocks, because all state is in those two blocks. The re-indent
  counts as formatting.

## Overall

- **Absorbed well:**
  - the removal (step 3) and the interface change (step 5), because forwarding is one `switch` and all advancing
    state is in two `always_ff` blocks: one enable each;
  - the deeper pipeline (step 4), because the pipeline registers are structs.
- **Most code:** the added logic (step 2). Expression `case`s keep the ALU compact, but there's no library function
  for bit counts that a plain directory build can use, so `clz`/`ctz`/`cpop` are hand-written loops.
- **Most scattered:** the parameter (step 1). Index widths were spelled out per declaration, and the flow's
  parameterless top needs a wrapper module.
- **Deviations:** none from the spec. Where they're designer choices:
  - the payloads stay unreset, and the valid bits reset;
  - `mem.target` loads only for a valid taken transfer;
  - the base design's other payload registers still load every advancing cycle, as before.
- **Tool problems:** none. `veryl check` gave no warnings at any step. I added the README notes on `+:` slices and
  `veryl fmt`'s layout of nested `if ? :`/`case` expressions.

## Recorded results

`bin/compare riscv-change veryl` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | veryl | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 2,339 / None / None / 2,452 / 2,656 | 2,906 / None / None / 3,018 / 3,125 |
| sky130 area (µm²) / flops | 59,617 / 909 | 60,524 / 882 |
| Logic depth | 36 | 28 |
| Power / tool-gated power (mW) | 6.9932 / 4.3223 | 6.9217 / 4.5026 |

# RISC-V change study: DFHDL

All five steps are recorded. Steps 1, 3, 4 and 5 passed on the first simulation. Step 2 took three builds: one Scala
type error and one compiler crash, both covered under step 2 below. The bench took 6174, 6142, 6696, 7374 and 7529
cycles. All changes are in `designs/riscv-change/dfhdl/Riscv.scala`, the only source file. `RiscvDut`, the
`riscv_dut` subclass, plays the adapter's role, and its ports come from the design, so step 5 needed no separate
wiring. The design stays in the RT domain throughout, with explicit per-stage struct registers, as in the base.

## Per step

**1. NREGS parameter, RV32E.** (8 core hunks, all small)
- **The parameter.** `Riscv` became `class Riscv(val nregs: Int = 32)`, and `RiscvDut` extends `Riscv(nregs = 16)`.
  I also checked that the core passes step 1's testbench at the default of 32.
- **Forced deviation.** DFHDL's natural parameter form is an `Int <> CONST` design parameter, which survives as an
  SV `parameter`. I couldn't use it, because 0.23.3 can't size a struct field from one. With `UInt[W.type]` fields
  over a `CONST` width, Scala compiled but elaboration crashed (`None.get` in `DFType.widthUNSAFE`). Separately,
  `UInt.until(N)` of a `CONST` is typed `UInt[Int]`, which a `UInt[CLog2[N.type]]` field rejects. So `nregs` is a
  Scala elaboration-time parameter, and the generated module is specialized, with no `parameter`. A comment in the
  code says so, and the toolchain README records it.
- **Threading the width.** Because the field widths depend on the parameter, the three structs that carry a register
  index (`Decoded`, `Executed`, `Retiring`) moved from top level into the design body. Their fields are typed
  `UInt[idxW.type]` for `val idxW = clog2(nregs)`.
- **Other edits:**
  - A `reg(lsb)` Scala lambda slices the narrowed index fields.
  - `read`'s parameter type changed.
  - The register file became `UInt(32) X nregs`.
  - The zero `rd` became `d"$idxW'0"`.
- **What DFHDL made easy:** once the width was a Scala `Int`, everything followed: widths are ordinary Scala
  values, and `d"$idxW'0"` interpolates a parametric width.
- **What it made hard:** the parameter form that the language advertises didn't work for structs. The step's size
  comes mostly from moving the structs into the design.

**2. Zba and Zbb.** (6 hunks, almost all additions: +1180/-35 core tokens)
- **Decode.** A new `ZbOp` enum (`Base` plus 20 operations, with `rori` mapped to `Ror`) gets a new `Decoded.zb`
  field. ID decodes it with a `match` on the instruction word using wildcard bit patterns
  (`case b"0110000_00000_?????_001_?????_0010011" => Clz`), so the decode table reads like the ISA manual. It is
  emitted as an SV `case (i) inside`.
- **EX.** `clz` and `ctz` are `VAR`s with a design-body `for` loop: a default, then last assignment wins. `cpop` is a
  Scala `reduce` over 32 one-bit `toUInt(6)` values. The operations are one `match` on `ex.zb`.
- **Result mux.** The final `else result := alu` of the existing assignment chain became `else ex.zb match`, a
  `match` statement where each case assigns `result` (`case Base => result := alu`).
  - I first wrote a `zbAlu` `match` expression with `case Base => alu`. It crashed the compiler ("Received two
    different patches for the same member"). This is the base's known crash: a branch that is directly a value
    defined by another `if`/`match` expression.
  - The statement form avoids the crash, at the cost of repeating `result :=` in every case. `max`/`min` use `.sel`
    for the same reason, since `opB` is itself an `if` expression.
- **Type error.** `a(15, 0).uint` failed: slicing a `UInt` already gives a `UInt`.
- **Stall rule.** No change was needed. `zext.h` "reads" `x0`, which never matches.
- **What DFHDL made easy:**
  - bit-pattern matching for decode;
  - Scala-level generation (`for`, `reduce`) for clz, ctz and cpop;
  - tuple concatenation for rev8 and orc.b;
  - the enum.
- **What it made hard:** the crash bug, which dictated the shape of the result logic.

**3. No forwarding from MEM.** (2 hunks, net removal)
- The forwarding loop lost its `mem` branch, and its comment was updated.
- The stall lost `ex.op == Load`.
- Nothing else became dead:
  - `mem.load` still selects WB's data;
  - `mem.result` is still the address and WB's value;
  - `mem_valid` still gates stores and feeds `wb_valid`.
- The change was entirely local.

**4. Branches resolved in MEM.** (6 hunks)
- **The new register.** `redirect` changed from an EX combinational `val` into a reset `Bit` register (control
  state), declared with the valid bits. It is loaded with `ex_valid && !redirect && (taken transfer)`, so the
  redirect is a flip-flop.
- **The target.** It is carried to MEM in a new `Executed.target` field: one field plus one constructor argument.
- **Pipeline control.** The existing advance logic already gave `redirect` priority over `stall` for IF, ID and EX.
  The only new squash is `mem_valid.din := ex_valid && !redirect`, and `pc.din` now takes `mem.target`.
- **Comment.** The reset comment was updated.
- **What DFHDL made easy:** the change stayed local, because the advance logic is written in one place.

**5. Data-memory wait states.** (2 hunks; +27 core tokens, plus re-indentation)
- **The interface.** A `dmem_ready = Bit <> IN` port was added after `dmem_rdata`.
- **The hold.** In MEM, `val hold = mem_valid && (mem.load || mem.store) && !dmem_ready`.
- **Applying it.** Every control-register update, and every pipeline-payload load in the no-reset region, is wrapped
  in `if (!hold)`. The register-file write is left outside, so WB's write repeats during a hold.
- **Enables.** The generated SV has `if (~hold)` around both domains' updates, so the enables come from the hold
  path, as the study's choices require.
- **What DFHDL made easy:** wrapping existing assignments in a conditional was enough, because `.din` assignments
  take the hold path by default. This was cheap because the base gathers all pipeline advancement in one section.
- **What it made hard:** the base had to split that section across two domains (reset and no-reset), so the
  condition appears twice.

## Overall

- **Absorbed well:**
  - **Step 3**, removing logic.
  - **Step 5**, the hold, because all pipeline-register writes are already in one place and conditional `.din`
    assignment gives hold paths.
  - **Step 4**, a new reset register and a struct field.
  - **Step 2.** The added logic was natural: bit-pattern decode, an enum, and Scala-generated clz, ctz and cpop.
- **Absorbed poorly:**
  - **Step 1.** The natural `Int <> CONST` parameter isn't usable once it has to size struct fields. The fallback, a
    Scala parameter, forced the payload structs into the design body.
  - **Step 2 had to work around a compiler crash**, which decided the code's shape (a `match` statement with
    `result :=` in each case instead of a `match` expression).
- **Deviations:**
  - `nregs` is a Scala parameter, not an SV `parameter`. The delivered module is specialized at 16.
  - The structural choices are otherwise the base's: unconditional payload loads into the always-written stage
    registers, and a control-only reset, now including `redirect`.
- **Tool problems (all in 0.23.3, and added to `toolchains/dfhdl/README.md`):**
  - the `CONST`-width struct-field crash and typing;
  - the known "two different patches" crash, here triggered by `case Base => alu`;
  - slicing a `UInt` gives a `UInt`.
  - Builds took about 27 to 32 s each (scala-cli without a server).

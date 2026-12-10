# riscv-change: Bluespec (BSV)

`designs/riscv-change/bluespec/Riscv.bsv` (one file, as the base; no adapter: `riscv_dut` is a BSV wrapper module).
All five steps passed their testbenches with the reference's cycle counts (bench: 6174, 6142, 6696, 7374, 7529).

## Step 1: register count as a parameter (RV32E)

- **What changed:** `nregs` is a numeric type parameter of the core's interface and module (`Riscv#(nregs)`,
  `mkRiscv`), the BSV way to size types. The index type became `RIdx#(numeric type nregs) = Bit#(TLog#(nregs))`.
  - That parameter then had to be threaded through every type and function that carries an index: the `ToEx`,
    `ToMem` and `RegWrite` structs, the register declarations, the `RWire`, and `readReg`/`forward`.
  - The register file is `mkRegFileWCF(1, fromInteger(valueOf(nregs) - 1))`.
  - The instruction struct keeps 5-bit fields, which `decode` and ID's register reads `truncate`.
  - `riscv_dut` instantiates `Riscv#(16)`.
  - 14 core hunks: the largest change, though all of it mechanical.
- **Hard:**
  - Every `truncate` from the 5-bit field to `TLog#(nregs)` needed a proviso, `Add#(_, TLog#(nregs), 5)`, on both
    `decode` and `mkRiscv` (T0065, which does name the missing proviso).
  - A polymorphic module can't be `(* synthesize *)`, so `mkRiscv` lost its own Verilog module and is now inlined
    into `riscv_dut`.
  - Type parameters have no default value: the core is "correct at 32" in that `Riscv#(32)` passes step 1's
    testbench (checked), but nothing defaults to 32 (noted in a comment).
- **Easy:** the register-file bounds and the index width follow from the type. Narrowing needed no edits to the
  stall/forwarding comparisons, because they compare `Maybe#(RIdx#(nregs))`.

## Step 2: Zba and Zbb

- **What changed:** two places.
  - `decode` now passes `funct7` in place of the `alt` bit: instr[31:25] where it selects the operation (OP, and
    OP-IMM's shifts and Zbb ops), else 0.
  - The `alu` function gained an outer `case (funct7)` over the new groups:
    - `sh*add` uses `funct3[2:1]` as the shift amount;
    - min/max;
    - `zext.h`;
    - rotates are `{a, a} >> s`;
    - the unary ops use the Prelude's `countZerosMSB`/`countZerosLSB`/`countOnes`;
    - `orc.b` and `rev8` use `map`/`reverse` over a `Vector#(4, Bit#(8))`.
  - The base ops are the `default` arm. ANDN/ORN/XNOR are the base AND/OR/XOR with `b` inverted under `alt`.
  - EX's call passes `ex.op == OpImm`, because ROL and the unary ops share an encoding except for the opcode.
  - No change was needed for the stall rule: `zext.h`'s `rs2 = x0` never matches a destination, and the unary ops
    are OP-IMM, which reads only rs1.
- **Easy:** the library bit functions and `Vector` packing made each op a one-liner. The change stayed in the
  decode/ALU functions.
- **Hard:**
  - A `case` expression item that begins with `(` fails to parse (P0005, reported at the following operator).
  - A `case` expression's items can't hold an `if`.
  - So the ALU became a `case` statement with `return`s.

## Step 3: no forwarding from MEM

- **What changed:** 3 hunks.
  - `forward`'s MEM arm was deleted (nothing else used it).
  - The stall dropped `ex.op == Load`.
  - ID's hazard is now masked by a redirect (`squashed`).
- **Bug found:** a stall previously coincided only with a load in EX, which never redirects. Now a JAL whose link
  the next instruction reads stalls in the same cycle as it redirects. `doFetch (!stall)` then dropped the redirect,
  and the `auipc` test failed (34 cycles vs 36). A redirect must override the stall.
- **Easy:** removing the path was one line. The stall is still a `PulseWire` guarding the fetch rule.

## Step 4: branches resolved in MEM

- **What changed:** 3 hunks.
  - `ToMem` gained `Maybe#(Word) redirect` (the target, `Valid` if taken).
  - EX computes `jump` and `target` and writes them into `mem`.
  - `doMemory` sends the existing `redirect` `RWire` from the register.
  - EX squashes its own instruction on a redirect (`memValid <= exValid && !isValid(redirect.wget)`).
- **Easy:** ID and IF already squashed on `redirect`, so they needed no change. Neither did step 3's "redirect
  overrides stall". The scheduler accepted the wire moving to an earlier rule with no warnings, because MEM is
  scheduled before EX, ID and IF anyway. A `Maybe` field in the unreset payload register expresses "redirect, and
  where" as one value.

## Step 5: data-memory wait states

- **What changed:**
  - A new always-enabled method `dmemReady` writes a `BypassWire`.
  - `doMemory` sends a new `PulseWire hold` when MEM's load or store isn't ready; otherwise it updates WB's
    registers, which gives them a hold path.
  - The EX, ID and IF rules gained `!hold` as their rule guard. A rule that doesn't fire leaves every register it
    writes unchanged, so the whole hold is those guards.
  - WB's rule is unguarded, so its write repeats, as the spec allows.
  - In `riscv_dut`, the `dmem` method gained a `dmem_ready` argument, which becomes the port after `dmem_rdata`.
- **Easy:** "the whole pipeline holds, and no stall or bubble takes effect" fell out of rule guards. A rule that
  doesn't fire also doesn't send `stall`, so nothing further was needed.
- **Hard:**
  - My first version computed `hold` at module level from `mem` and used it in all four rules' guards. That forced
    every guarded rule before `doExecute`, which writes `mem`, contradicting ID's position after EX. bsc reported
    G0010 and then G0021 (`doDecode` can never fire).
  - Moving the computation into MEM's rule, with a `PulseWire`, fixed it. Backward signals must come from the rule
    that reads the register, a rule the base design already followed for its other wires.
  - The wire couldn't be named `dmemReady`, the method's name (T0011).

## Overall

- **Absorbed well:**
  - Control changes (steps 3-5) were small, local edits: 3, 3 and 7 core hunks.
  - The rule-per-stage structure with backward wires made "squash", "stall" and "hold" each one wire plus guards
    or masks.
  - Step 5's pipeline-wide hold was essentially rule guards.
  - Added logic (step 2) stayed in pure functions.
- **Absorbed poorly:**
  - The size parameter (step 1) was the most scattered change. BSV sizes through types, so the parameter is a type
    parameter that every struct, wire, function and register declaration carrying an index must name.
  - It also needed provisos for the narrowing and cost the core its synthesized boundary.
- **The scheduler:** it caught the one structural mistake (step 5) at compile time, rather than in simulation. Step
  3's redirect-versus-stall bug was a real behavioral issue that surfaced only in simulation.
- **Deviations:**
  - There is no default for `nregs` (BSV type parameters have none).
  - `mkRiscv` is no longer a separate Verilog module: polymorphic modules can't be synthesized boundaries.
  - Otherwise the study's designer choices are kept:
    - hold paths on WB's registers, and on all stages via rule enables;
    - control-only reset (the new `redirect` field is in the unreset `mem` payload);
    - dead MEM forwarding removed.
- **Tool problems:** none beyond the gotchas above, which I added to `toolchains/bluespec/README.md`. bsc's
  existing G0046 reset-boundary warnings are unchanged.

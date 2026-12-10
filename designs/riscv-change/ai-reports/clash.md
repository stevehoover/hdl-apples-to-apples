# Clash: RISC-V change study

The base is `designs/riscv/clash/Riscv.hs`: one pure function per stage (`decode`, `execute`, `memory`, `dmemPort`,
plus `readReg`, `forwarded`, `loadUse`, `writeReg`), wired in `riscv`'s `where` block with one register per stage.
Every register is a `Maybe`, and `Nothing` is a bubble. All five steps stayed in that one file and kept its
structure. Each step passed its testbench at the reference cycle counts (`bench`: 6174, 6142, 6696, 7374, 7529).

## Step 1: register count as a parameter (RV32E)

- **Change:** the register count became a type-level `Nat` `n`. Register numbers are `Index n`
  (`type Reg n = Index n`), and the register file is `Vec n Value`. `riscv` takes an `SNat n` argument, Clash's usual
  way to pass a size (`riscv d16` in `topEntity`). The decoder narrows the 5-bit fields with `unpack . resize`, so
  indices are `CLog 2 n` bits (4 at 16).
- **Threading:** `n` had to be threaded through every type and function that carries a register number:
  - the `Decoded n` record and the `InMem n`/`InWb n` tuples
  - every stage function's signature, nine of which gained a `KnownNat n` constraint
  - the register file's `delay (replicate nregs undefined)`

  That came to 12 core hunks, almost all in signatures. No logic changed: `Index n`'s width follows from the type, and
  the typelits plugins solved the `CLog` widths without extra constraints.
- **Default:** Haskell arguments have no defaults, so the "default 32" is `riscv d32`, noted in a comment. I checked
  that d32 passes step 1 (and step 5) by temporarily building with it.
- **Easy:** the type checker found every place that needed `n`. **Hard:** only the signature churn.

## Step 2: Zba and Zbb

- **Change:** 21 constructors were added to the `AluOp` enum, with one `alu` case each.
- **Decoding:** `aluOp` used to decide on `funct3` plus bit 30. It is now a `case` on `(funct7, funct3)` pairs, with
  base-ISA fallbacks keyed on `funct3` alone.
  - OP-IMM passes a `funct7` only for its shifts (`f3 == 1 || f3 == 5`); for other `funct3` values those bits are
    immediate bits.
  - The unary ops (OP-IMM, funct7 `0110000`, funct3 1) are picked by a nested `case` on the rs2 field.
  - `orc.b` and `rev8` are matched by their `funct7`.
- **Stall rule, unchanged code:** the unary ops and `rori` read only `rs1` because OP-IMM already zeroes `rs2`.
  `zext.h` (an OP with an rs2 field of 0) gets `rs2 = x0`.
- **Datapath:** most of it is library functions: `countLeadingZeros`, `countTrailingZeros`, `popCount`, `rotateL`/`R`,
  signed/unsigned `max`/`min`, and the base's `widen` helper for `sext.b`/`sext.h`/`zext.h`. `orc.b`/`rev8` are a
  `map`/`reverse` over `Vec 4 (BitVector 8)`.
- **Locality:** the change stayed inside the enum, `decode` and `alu` (5 hunks). Forwarding needed no change.
- **Easy:** an ADT plus pattern matching on tuples of literals makes the encoding table read like the spec.
- **Hard:** one type error: an `orc.b` `map` whose lambda returns only literals had an ambiguous element type, fixed
  by annotating the `Vec`. Also, the counting functions return `Int`, so `fromIntegral` leaves 64-bit nets in the
  Verilog for synthesis to trim.

## Step 3: no forwarding from MEM

- **Removed:**
  - `execute` lost its MEM argument.
  - `forwarded` lost the MEM source, along with the tuple projection and the `<|>` priority that only it used. It is
    now a guard on WB only.
  - The `Control.Applicative` import went with it.
- **Stall:** `loadUse` became `dependsOnEx`: it dropped its `op = Load{}` pattern, because a non-writing instruction's
  `rd` is already 0.
- **Bug found:** the first attempt failed `auipc`. A JAL in EX whose own target (the next instruction, in ID) reads
  the link register now raises a stall at the same time as the redirect. The base's `pc` enable (`not stall`) then
  dropped the redirect. In the base, loads never redirect, so the two never coincided. Fix: `pc`'s enable became
  `redirecting .||. not stall` (a redirect takes precedence).
- **Locality:** 6 hunks.
- **Easy:** deleting the MEM path was mostly deleting arguments, and the compiler pointed at each caller.

## Step 4: branches resolved in MEM

- **Change:** two lines.
  - EX's redirect output is renamed `exRedirect` and registered into a new `redirect = register Nothing (mux
    redirecting (pure Nothing) exRedirect)`. That register is the old signal's name, so everything that read
    `redirect` (the PC mux, the ID/EX squashes, the stall precedence) now reads it from MEM, from a flip-flop.
  - `inMem` gained the same squash, so the instruction in EX dies too.
- **Locality:** 2 hunks.
- **Easy:** recursive `where` bindings make "move this signal one stage later" a rename plus one register. The
  `Maybe` target carries the decision and the target in one register.

## Step 5: data-memory wait states

- **New logic:**
  - an `accessing` predicate on `InMem`
  - `advance = dmemReady .||. not . accessing <$> inMem`
  - `fetch = advance .&&. (redirecting .||. not <$> stall)`, shared by `pc` and `idValid`
- **Enables:** every pipeline register takes `advance` as its enable. The `register Nothing x` calls became
  `regEn Nothing advance x`, and the existing `regEn`/`delayEn` enables were ANDed with it.
- **Register file:** unchanged; the spec allows WB's write to repeat during a hold.
- **Ports:** `riscv` and `topEntity` gained the `Signal Bool` argument, and the `Synthesize` annotation gained the
  `dmem_ready` port name. There is no adapter.
- **Locality:** 5 core hunks. Total-file hunks also include this step's rewrap of the header comment and a reorder of
  step 2's `Rol`/unary guard (for line length).
- **Hard:** the natural Clash idiom for "one enable for everything" is the hidden `Enable`, via `andEnable`. But
  `andEnable` scopes over an expression, not over a `where` block's bindings, and `advance` depends on `inMem`, a
  register inside the block. Using it would have meant splitting `riscv` into two functions (or wrapping each
  register), so I added the enable to each register explicitly.

## Overall

- **Absorbed well:**
  - Added logic (step 2): enum, pattern-match decode, library bit functions.
  - Retiming the redirect (step 4): one register, because backward signals are lazy `where` bindings.
  - Removing a path (step 3): delete the arguments and let the type checker find the callers.
- **Absorbed poorly:**
  - The size parameter (step 1) is small in logic but touches every signature, because the register-number type now
    carries `n`.
  - The global hold (step 5) touches every register line because the hidden enable can't be narrowed for a group of
    bindings without restructuring.
- **Deviations:**
  - There is no default value for `n`: Haskell has no default arguments, so `riscv d32` is RV32I (noted in a comment).
  - Pipeline registers are still `Maybe`s under reset, as in the base (`Nothing` is a bubble); payload `x`s are
    unchanged in kind.
- **Tool problems:** none beyond the ambiguous-type error. Builds took 13-18 s each. Two notes were added to
  `toolchains/clash/README.md`: the `Int` results and the literal-only `map` annotation, and `andEnable`'s scope.

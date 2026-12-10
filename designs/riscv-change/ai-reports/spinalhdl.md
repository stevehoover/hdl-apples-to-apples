# RISC-V change study: SpinalHDL

Starting point: `designs/riscv/spinalhdl/Riscv.scala`. It uses the Pipeline API (`spinal.lib.misc.pipeline`): a
`StageCtrlPipeline` with one `CtrlLink` per stage, and `Payload`s that the builder registers from the stage that sets
them into every later stage that reads them. Hazards are stage requests (`haltWhen`, `throwWhen`, `terminateWhen`),
and forwarding is `bypass`. Every step passed its testbench on its first simulation. There were no failed builds
and no tool problems. All the changes are in the one file, inside the core region, except step 5's bus field.

## Step 1: RV32E (`nregs` parameter)

- **Changes:**
  - `case class Riscv(nregs: Int = 32)`: a constructor parameter, which is the natural form for a Scala-embedded HDL.
  - `val regBits = log2Up(nregs)`.
  - The `RD` payload's width, the `Mem` depth, and the three field slices (`i(15, regBits bits)`, and so on) use them.
  - `Main` elaborates `Riscv(nregs = 16)`.
- **Scope:** 4 core hunks of about 5 lines, plus the `Main` call. Nothing was threaded through the design. Each
  payload's type is declared once and the builder carries it to every stage, so the width changed in one place.
- **Easy:** elaboration-time Scala values. No wrapper module was needed: `Main` picks the delivered configuration.
  I also checked the default: `Riscv()` (32 registers) passes the final testbench.
- **Hard:** nothing.

## Step 2: Zba and Zbb

- **Changes, all additive (one line changed: `RESULT`'s default arm):**
  - A `BitOp` `SpinalEnum`: `NONE` plus 16 operations. `SHADD` covers sh1add/sh2add/sh3add, `MIN`/`MAX` cover the
    signed and unsigned forms (`funct3` picks), and `ROR` covers `rori`.
  - The enum carries its own decode table: a `Seq` of element -> `MaskedLiteral` (`M"0110000_00000_-----_001_-----_0010011"`),
    written field by field like the ISA's encoding tables.
  - One `BITOP` payload.
  - In ID, two lines: a default of `NONE`, and a `for` loop of `when(i === encoding)`.
  - In EX, a `BITOP.mux(NONE -> alu, ...)` that feeds `RESULT`'s default arm. It uses library helpers
    (`CountLeadingZeroes`, `CountTrailingZeroes`, `CountOne`, `rotateLeft`/`rotateRight`), and `subdivideIn(8 bits)`
    for `orc.b`/`rev8`.
- **Scope:** 5 hunks, about 32 lines. Local to the decoder and EX. Forwarding and the stall rule needed nothing,
  because the new ops are `OP`/`OP_IMM` and those already read the right registers.
- **Easy:**
  - Masked literals make the decode a data table that a Scala loop turns into logic.
  - The payload reached EX without a pipeline-register edit.
  - The library has the bit-count primitives.
- **Hard:** nothing. The change was the largest by tokens (+757), almost all of it the encoding table and the
  operation mux.

## Step 3: No forwarding from MEM

- **Changes:**
  - EX's `bypass(src)` lost the MEM term.
  - The load-use stall became a dependency stall. It now reuses the existing `writes(execute, r)` helper, so the
    `load` test is gone.
- **Scope:** 2 hunks, a net removal (+76/-116 tokens).
- **Dead logic:** `memory.up(RESULT)` was the only extra use, and it remains MEM's address source. MEM's
  `bypass(RESULT)` (load data) is still needed for WB.
- **Easy:** the stall is still just `haltWhen`.
- **Hard:** one interaction to check. The stall can now coincide with a redirect: a JAL/JALR in EX whose `rd` the
  instruction in ID reads. I read the library source to confirm the outcome. `throwWhen`'s default (`usingReady =
  false`) makes the upstream `StageLink` forget its transaction, so the flush wins over the same stage's halt.

## Step 4: Branches resolved in MEM

- **Changes:**
  - Two new payloads: `REDIRECT` (taken: jump, or branch and condition true) and `TARGET`. EX computes them.
  - MEM drives the existing `redirect`/`target` wires from them (`isValid && memory(REDIRECT)`, `memory(TARGET)`).
  - A third squash: `throwWhen(redirect)` in EX.
- **Scope:** 4 hunks, about 7 lines. The pipeline registers that carry the decision to MEM came free: the builder
  registers `REDIRECT`/`TARGET` because MEM reads them. So the redirect starts from flip-flops (`TARGET`, `REDIRECT`,
  and MEM's valid).
- **Easy:** this is exactly what the Payload model is for. Moving a decision one stage later means reading it in
  that stage, plus one more flush request.
- **Hard:** nothing.

## Step 5: Data-memory wait states

- **Changes:**
  - `DmemBus` gained `val ready = Bool()`, as an `in` in `asMaster`. The port is `dmem_ready`, after `dmem_rdata`,
    through the existing `noIoPrefix()` naming.
  - The stage list was named (`val stages`).
  - In MEM, `waiting` (a valid load or store and `!ready`) is applied as `stages.foreach(_.haltWhen(waiting))`.
- **Scope:** 3 hunks, about 6 lines. The hold is one line, not threaded per stage.
- **Halting every stage:** halting only the last stages wasn't enough. A `StageLink` collapses bubbles: an empty
  downstream stage takes the upstream one even under back-pressure. So with a halt only at MEM/WB, instructions would
  advance into bubbles during the hold, and the hold must not move anything. A halt on every stage keeps each
  bubble a bubble.
- **What the halts do:**
  - They take precedence over ID's dependency stall: ID's own halt doesn't change anything, and no bubble can load.
  - WB repeats its register write during a hold, which the spec allows.
  - The fetch PC holds because `down.isFiring` is low.
  - A waiting store keeps presenting `wstrb`, because MEM stays valid.
- **Easy:** a whole-pipeline hold is a stage request, so the interface change didn't cut across the pipeline in
  the source.
- **Hard:** knowing about bubble collapsing (the library's default) and choosing the per-stage halt. `StageLink` has
  `withoutCollapse()`, but `StageCtrlPipeline` builds the links itself, and I kept that construct.

## Overall

- **Absorbed well:**
  - The pipeline-shaped changes, steps 3 to 5. The Pipeline API makes stalls, flushes and holds into one-line stage
    requests.
  - Payloads make moving a computation's consumer to a later stage free, with no pipeline-register edits (step 4).
  - The size parameter (step 1) was a few width edits, because each payload's type is declared once.
- **Less well:**
  - Step 2's added logic is ordinary combinational code, about as long as in any HDL.
  - The library's implicit semantics mattered twice, and both times I needed the library source. In step 3, a halt
    and a flush in the same stage. In step 5, bubble collapsing, which ruled out a single-stage halt.
- **Deviations:**
  - Payload pipeline registers load on every `isReady`, even for bubbles, so they load don't-cares rather than
    holding. That is the base implementation's (and the API's default) behavior, unchanged here. `StageLink` has
    `withPayloadHold()`, but `StageCtrlPipeline` creates the links, and I didn't change that construct.
  - WB repeats its write during a hold.
- **Tool problems:** none. I added three notes to `toolchains/spinalhdl/README.md`:
  - bubble collapsing and the every-stage hold;
  - halt plus throw in one stage;
  - masked-literal decode and the bit-count helpers.

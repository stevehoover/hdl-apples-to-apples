# RISC-V change study: Amaranth

Starting point: `designs/riscv/amaranth/riscv.py`. It is a `wiring.Component` (`RiscV`) with one signature per
memory port, wrapped by `RiscvDut`, which has flat ports and its own clock domain. The pipeline registers are
`data.Struct` layouts named for the stage they feed. Each stage is a block of `m.d.comb` statements, mostly
`m.Switch` on enums. One `m.d.sync` block advances the pipeline. Every step passed its testbench on the first
simulation. There were no failed builds and no tool problems.

## Step 1: RV32E (`nregs` constructor argument)

- **Changes:**
  - `RiscV.__init__(self, nregs=32)` stores the count before calling `super().__init__()`. The register-file
    `Memory` gets `depth=self.nregs`.
  - The three `data.Struct`s that hold register indices (`Decoded`, `Executed`, `Retiring`) moved into a class
    factory, `stage_layouts(rw)`. Their field annotations are unchanged except that `rd`/`rs1`/`rs2` are `rw` bits.
    `elaborate` calls it with `ceil_log2(self.nregs)`.
  - ID's register reads and the stall comparison now use the narrowed `dec.rs1`/`dec.rs2` rather than the
    instruction's 5-bit fields. `.eq` truncates the instruction's fields into them, which a comment notes.
  - `RiscvDut` instantiates `RiscV(nregs=16)`. I also checked the default (`RiscV()`) against step 1's testbench:
    it passes.
- **Scope:** 8 core hunks, mostly widths. Nothing was threaded through the design: the layouts carry the width.
- **Easy:** a constructor argument is the natural Amaranth parameter, and `Memory`'s read-port address width follows
  its depth. The wrapper already existed, so delivering 16 was a one-word edit.
- **Hard:** `data.Struct` annotations are evaluated when the class is created, so a layout can't depend on an
  instance parameter. The structs had to move into a function (a re-indent) or be rewritten as `StructLayout`
  dicts. I kept the `Struct` syntax inside a factory.

## Step 2: Zba and Zbb

- **Changes, all additive:**
  - A `BitOp` enum (`NONE` plus 20 operations, with `ror` and `rori` sharing `ROR`). A `bitop` field in `Decoded`.
  - In ID, a `m.Switch(bits)` whose cases come from a Python list of `(BitOp, pattern...)` entries. Each pattern is
    the instruction-encoding row as a string with `-` wildcards and spaces between fields
    (`"0110000 00000 ----- 001 ----- 0010011"`). The table reads like the spec's encoding tables. Unmatched
    instructions keep `NONE`, the comb default.
  - In EX, a second `m.Switch(ex.bitop)` after the base ALU switch. Amaranth's last-assignment-wins for comb
    statements lets it override the base result. A `leading_zeros` helper builds a 32-entry `Mux` priority chain in
    a Python loop.
- **Operations:**
  - `ctz` is `leading_zeros(a[::-1])` (a bit-reversing slice).
  - `cpop` is `sum(a)`.
  - `orc.b` and `rev8` are generator expressions over `a.word_select(k, 8)` inside `Cat`.
  - Rotates slice a shifted `Cat(a, a)`.
  - min/max use `as_signed()` comparisons.
- **Scope:** local: 4 hunks (enum, field, decode table, ALU block). Forwarding, the stall rule and result routing
  were unchanged. The unary ops are `OP_IMM`, which already reads only `rs1`. `zext.h`'s `rs2` field is `x0`, which
  never stalls or forwards.
- **Easy:** Python as the meta-language. The decode table is data and the loop emits the cases. `[::-1]`, `sum`,
  `Cat` of generators and `replicate` express the bit tricks in one line each.
- **Hard:** there's no built-in for `clz`/`ctz` and no variable rotate (`rotate_left` takes a constant), so both
  are hand-built.

## Step 3: No forwarding from MEM

- **Changes:**
  - `forward` lost its MEM `Mux` (it now forwards from WB only).
  - The stall lost its `ex.op == Opcode.LOAD` term, and gained a comment.
- **Scope:** 2 hunks. Nothing was used only by MEM forwarding: `mem.rd`, `mem.result` and `mem_valid` all still feed
  WB or dmem.
- **Easy:** both rules are single expressions.
- **Hard:** nothing.

## Step 4: Branches resolved in MEM

- **Changes:**
  - `Executed` gained `transfer` (a taken branch, JAL or JALR) and `target` fields.
  - EX's `redirect` became `transfer`, the decision without the valid bit.
  - A MEM-stage `redirect = mem_valid & mem.transfer` now drives the PC (from `mem.target`) and the squashes.
  - The squash gained one term: `mem_valid.eq(ex_valid & ~redirect)`.
  - `mem.target` loads under `with m.If(transfer)` and holds otherwise.
- **Scope:** 7 hunks, all along the one path (layout, EX, MEM, sync block). The existing `m.If(redirect)` /
  `m.Elif(~stall)` already gave the redirect priority over the stall.
- **Easy:** a pipelined value is a struct field plus one `.eq` in the sync block. Struct fields of a
  `reset_less` signal stay reset-less automatically.
- **Hard:** nothing.

## Step 5: Data-memory wait states

- **Changes:**
  - A `ready` member on the `dmem` signature, plus a `dmem_ready` port and its wiring in `RiscvDut`.
  - In the core, `advance = ~(mem_valid & (mem.load | mem.store) & ~dmem.ready)`.
  - `elaborate` returns `EnableInserter(advance)(m)` instead of `m`.
- **Behavior:**
  - Every `sync` register gets the enable, which is a real hold path: the PC, all stage registers and the valid
    bits. Stalls, bubbles and redirects therefore take no effect during a hold.
  - The register-file write port is gated too. The spec allows either.
  - Reset still overrides the enable, as I checked in the generated Verilog.
  - A waiting store keeps presenting its outputs, because `mem` holds.
- **Scope:** the core change is 1 hunk (3 lines). No pipeline statement changed or was re-indented. The interface
  added 4 more hunks.
- **Easy:** `EnableInserter` is Amaranth's clock-enable construct. Applied to the module being returned, it turns a
  whole-pipeline hold into one line.
- **Hard:** the port is declared twice: in the `dmem` signature and as a flat `RiscvDut` member with its wiring.

## Overall

- **Absorbed well:**
  - **The interface change (step 5):** `EnableInserter` made it the smallest core change of the five.
  - **Zba/Zbb (step 2):** purely additive. The decode table and Python-generated logic kept it compact and close to
    the spec.
  - **Removed forwarding (step 3) and pipeline depth (step 4):** the struct-per-stage registers and the single sync
    block keep both local.
- **Absorbed less well:** the size parameter (step 1), mildly. Class-based `data.Struct` layouts can't see a
  constructor argument, so the parameterized layouts became a class factory.
- **Deviations / design choices:**
  - As in the base, pipeline registers load every cycle when not held. The new `mem.target` is an exception: it
    loads only for a taken transfer and holds otherwise, per the hold-rather-than-don't-care rule.
  - Only the PC and valid bits are reset.
  - Step 5's hold also gates the register-file write. Repeating it would be equally correct.
- **Tool problems:** none. I added one README note: `EnableInserter` can wrap the module `elaborate` returns, reset
  still wins, and memory writes are gated too.
- **Recording:** after recording step 5, I moved its `END-CORE` marker below the `return EnableInserter(...)` line,
  which is now core logic, and re-recorded step 5 (the current step). Its log entry shows two records.

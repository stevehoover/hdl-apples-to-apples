# RISC-V change study: Chisel

All five steps are recorded, and each passed its testbench on the first or second simulation. The bench took 6174,
6142, 6696, 7374 and 7529 cycles. All changes are in `designs/riscv-change/chisel/Riscv.scala`, the only source
file. `RiscvDut`, the `riscv_dut` wrapper, plays the adapter's role.

## Per step

**1. NREGS parameter, RV32E.**
- `Riscv` became `class Riscv(nregs: Int = 32)`: a Scala constructor argument, Chisel's natural parameter.
  `RiscvDut` instantiates `new Riscv(nregs = 16)`.
- `regBits = log2Ceil(nregs)` sizes the register file, `Mem(nregs, ...)`.
- The narrowed indices had to be threaded into the pipeline-register bundles. `Decoded`, `Retiring` and `Executed`
  each gained a `(regBits: Int)` constructor parameter (`Executed` passes it to `Retiring`), and each of their three
  instantiations passes it.
- A `reg(lsb)` helper slices the three index fields from the instruction.
- Size: 8 core hunks, all small. Elaboration is Scala, so the default (32) and 16 need no generate constructs. The
  Chisel plugin clones parameterized bundles automatically, so no `cloneType` was needed. The cost is the plumbing:
  a bundle can't see the module's parameter, so the width goes into every bundle type that carries a register index.

**2. Zba and Zbb.**
- A new `ZbOp` `ChiselEnum` (`Base` plus 20 operations) holds its decode table: `BitPat -> ZbOp` pairs, written
  with two small helpers for the OP and OP-IMM formats. `rori` maps to `Ror`.
- ID decodes with a single `MuxCase` over the table, into a new `Decoded.zb` field.
- EX gained `zbAlu`, a `MuxLookup` on `zb` whose default is the existing RV32I `alu`. The writeback mux's default
  changed from `alu` to `zbAlu`. Everything else stayed as it was.
- The library covered every operation: `PriorityEncoder` (clz and ctz, over `1 ## Reverse(a)` or `1 ## a`, which
  gives 32 for zero), `PopCount`, `rotateLeft`/`rotateRight` with a dynamic amount, `Fill`, `Cat` of a `Seq` (for
  `rev8` and `orc.b`), and signed comparisons via `asSInt`.
- The change was local: 5 hunks, nearly all of it new lines.
- My one bug: a mistyped `zext.h` `BitPat`, which the zext_h test caught.
- The stall's operand-read rule needed no change. `zext.h` is an OP instruction with `rs2 = 0`, so its "read" of
  `x0` never matches a nonzero `rd`.

**3. No forwarding from MEM.**
- `forward` went from a two-way `MuxCase` to one `Mux` from WB.
- The stall lost its `ex.bits.op === Load` term.
- Size: 2 hunks, net removal. Nothing else became dead. `mem.bits.load` still selects load data in WB, and the
  `writes` helper is still used for WB (forwarding and write-through).

**4. Branches resolved in MEM.**
- `Executed` gained `redirect` and `target`.
- EX computes `transfer`, the taken branch or jump, as before but without `ex.valid`, and loads it into MEM. `target`
  is loaded only on a transfer (`when(transfer)`), so it holds otherwise.
- In MEM, `redirect = mem.valid && m.redirect` drives the PC mux.
- The squash adds one term: `mem.valid := ex.valid && !redirect`. The existing ID and EX squash logic was reused
  unchanged.
- Size: 6 small hunks. Bundles made it easy, since the new fields just ride along in the `mem` register.

**5. Data-memory wait states.**
- `DmemPort` gained `val ready = Input(Bool())`. The bundle is connected with `<>` in the wrapper, so the
  `dmem_ready` port appeared with no wiring change.
- The hold is `val hold = mem.valid && (m.load || m.store) && !io.dmem.ready`, and the existing "advance the
  pipeline" block is wrapped in `when(!hold) { ... }`. With last-connect semantics, unassigned registers keep their
  value, so every stage (PC, IF/ID, EX, MEM, WB) holds. This also gives the hold precedence over stall and redirect,
  with no other edits.
- Store outputs and WB's register write are combinational from the held registers, so they stay presented, or
  repeat, during the hold.
- Size: 3 core lines, 2 hunks (the re-indent of the wrapped block is formatting). It passed first time.

## Overall

- **Absorbed well:**
  - The interface change (step 5): bundle ports plus `when`-scoped last-connect turn a cross-pipeline hold into one
    wrapper.
  - Removed logic (step 3).
  - The deeper redirect (step 4): bundle fields are cheap to add to a pipeline register.
  - Added logic (step 2): `ChiselEnum`, `BitPat` and the `chisel3.util` bit utilities make the decode and the ALU
    table-like and local. Its large token count is mostly the 20 operations and their encodings themselves.
- **Absorbed less well:**
  - The size parameter (step 1). Scala parameters are natural, but the register-index width had to be threaded
    through every bundle class that carries an index. That was the most scattered change (8 hunks) for the least
    behavior.
  - A shared `case class` config would be the usual remedy in a larger design.
- **Deviations:**
  - The opcode-to-`ZbOp` decode is a `MuxCase` over `BitPat`s rather than `chisel3.util.experimental.decode`'s
    truth-table minimizer, which is heavier to write for 21 entries.
  - The pipeline payload registers still load every cycle, as in the base design. Only the new `target` register
    has an added hold path.
- **Tool problems:** none. I added one brief note on BitPat decode, dynamic rotates and `when(!hold)` to
  `toolchains/chisel/README.md`.

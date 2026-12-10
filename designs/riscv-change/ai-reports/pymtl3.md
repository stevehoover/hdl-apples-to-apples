# RISC-V change study: PyMTL3

`designs/riscv-change/pymtl3/riscv.py`, changed from `designs/riscv/pymtl3/riscv.py` (one file, no adapter). All five
steps passed their testbenches and were recorded; bench cycles 6174, 6142, 6696, 7374, 7529, matching the spec.

## Step 1: register count as a parameter (RV32E)

- `construct(s, nregs=32)`, the natural PyMTL3 form of a parameter; `__main__` builds `RiscV(nregs=16)` as
  `riscv_dut`. It also passed step 1's testbench at the default 32.
- The register index width `r = clog2(nregs)` reaches three places: the stdlib `RegisterFile(nregs=nregs)` (which sizes
  its own address ports), the decode slices (`inst[15:15 + r]`, a Python closure constant the translator accepts in
  an update block), and the `rd`/`rs1`/`rs2` fields of three pipeline records.
- The records were the only structural change. `@bitstruct` classes are module-level types with fixed field types,
  so the three holding register indices moved into a function, `pipeline_records(Reg)`, called in `construct()`
  with `mk_bits(r)` (the class bodies are unchanged apart from indentation). It's an idiomatic Python solution, but it
  is a restructuring a module-parameter language wouldn't need.
- Easy: everything below the records was untouched, since `Bits` comparisons with literals size themselves.

## Step 2: Zba and Zbb

- Decode (ID): the `alt` bit (instr[30]) became a decoded `funct7` field, set for OP and for OP-IMM's shifts, and 0
  for the others, so that OP-IMM's immediates don't alias the funct7 codes. No change to the register-read rules
  was needed: `zext.h`'s `rs2` is `x0`, which never stalls or forwards.
- Execute: one new update block, `count` (clz/ctz/cpop as `for` loops over `s.a`'s bits), and new `elif` arms at the
  head of the existing `arithmetic` if-chain, one per funct7 group (SH_ADD, MIN_MAX, ZEXT_H, ORC_B, REV8, ROT, with
  the unary ops under OP-IMM ROT selected by the rs2 field). The existing XOR/OR/AND arms gained `~op_b` under `alt`,
  for xnor/orn/andn. The new funct7/rs2 codes are module-level `Bits7`/`Bits5` constants, as the base's opcodes are.
- The change stayed local: the decode block, one record field, and EX's ALU. Result forwarding needed no change.
- Hard (3 failed attempts out of 4):
  - One was my own missing import.
  - An integer expression of a loop variable (`31 - i`) is sized to its value (5 bits) and rejected as a `Bits6`
    assignment, so it has to be `Bits6(31 - i)`.
  - `sext(reduce_or(x), 8)` passed PyMTL3's checks but translated to invalid SV (`( | a[31:24] )[0]`), which only
    Verilator caught. orc.b became a loop of `Bits8` conditionals over byte slices.
  - Lacking helper functions in update blocks, every operation is spelled out inline.
  - Rotates are `(a >> n) | (a << (32 - n))`, because the subset has no rotate. Signed min/max reuse the base's
    sign-flip comparison, because there are no signed types.

## Step 3: no forwarding from MEM

- Removed the MEM arm from each of the two forwarding chains in `forward` (written out per operand, as the base
  was), and dropped the `opcode == LOAD` term from `hazard`'s stall.
- Nothing else became dead: `s.mem.result` and `s.mem.rd` still feed the memory port and WB.
- Three hunks; trivially local.

## Step 4: branches resolved in MEM

- The `Executed` record gained `redirect` and `target` fields, so the decision and target ride the existing
  `s.mem <<= s.exe` transfer to MEM. The `branch` block now writes them into `s.exe` (PyMTL3 allows two update
  blocks to write different fields of one bitstruct wire) instead of the `s.redirect`/`s.target` wires; the
  `s.target` wire was removed.
- `s.redirect` became a one-line lambda connection in MEM (`s.mem_valid & s.mem.redirect`). The PC loads
  `s.mem.target`, and `mem_valid` gained the `~s.redirect` squash.
- Local: the record, the `branch` block, one connection and two lines of the `pipeline` block. Whole-record pipeline
  registers made the extra stage of carrying free.

## Step 5: data-memory wait states

- New `InPort` `dmem_ready` in the interface region, which puts it after `dmem_rdata` in the translated module (no
  adapter needed).
- One lambda connection defines the hold: `mem_valid & (load | store) & ~dmem_ready`.
- In the single `@update_ff` block, the control registers' `else:` became `elif ~s.hold:`, and the data registers'
  transfers went under `if ~s.hold:`. Those are hold paths, so a hold freezes the whole pipeline (PC included), and
  stalls, bubbles and redirects don't take effect.
- The store strobes and data are combinational from `s.mem`, so a waiting store keeps presenting them.
- Local: four small hunks, because all of the pipeline's state is in one `update_ff` block.

## Overall

- **Absorbed well:**
  - Steps 3-5. With one sequential block and whole-record pipeline registers, removing a path, moving a decision
    one stage, or holding the whole pipeline are a few-line edits in one place each.
  - Lambda connections (`s.x //= lambda: ...`) suit one-line control signals.
- **Absorbed less well:**
  - Step 1. Parameterizing a record's field widths meant converting module-level `@bitstruct` classes into a type
    factory, the only restructuring in the study.
  - Step 2. It's the largest change, as for any language. The translatable subset makes it wordier: no signed types,
    rotates or helper functions in update blocks.
  - The tool is inconsistent here: its type checks are strict about integer widths, but it let through `sext` of an
    expression, which it then translated to invalid SV.
- **Deviations:** none from the designer choices. Pipeline data registers hold under stalls and holds (`if` hold
  paths); reset touches only the PC and valid bits. `count` uses `for` loops, which translate to SV `for` loops in
  `always_comb`.
- **Tool problems** (recorded in `toolchains/pymtl3/README.md`):
  - Invalid SV from `sext`/`zext` of an expression.
  - Loop-variable integer expressions are sized to their value.
  - The parameterized-bitstruct pattern.

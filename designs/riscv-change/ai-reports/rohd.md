# RISC-V change study: ROHD

All five steps pass their testbenches and are recorded (bench: 6174, 6142, 6696, 7374 and 7529 cycles, matching the
reference). Everything is in `designs/riscv-change/rohd/riscv.dart`. The core is built on ROHD's `Pipeline`: each
stage is a Dart closure returning `Conditional`s, and `p.get(x)` / `p.get(x, n)` is a stage's own copy of a pipelined
signal, or a later stage's. There is no adapter.

## Step 1: RV32E (`nregs` parameter)

- **What:** a named constructor argument, `{int nregs = 32}`. `main` builds the delivered `riscv_dut` with
  `nregs: 16`. `regBits = nregs.log2Ceil` sizes the pipelined `rd`, and a local helper,
  `reg(field) => field.getRange(0, regBits)`, narrows the 5-bit `Instr` fields wherever a field is used as a
  register index. The register list and the write loop run to `nregs`.
- **Where:** 8 core hunks, all small. They are scattered because every use of `rd`/`rs1`/`rs2` as an index had to be
  wrapped in `reg(...)`: the ID read and `rd`, the stall compare, and the EX forwarding. Mismatched widths would have
  failed at elaboration, so the compiler found them.
- **Easy/hard:** easy. A size parameter is just a Dart constructor argument, and the register file is a Dart list
  comprehension, so its size follows `nregs` with no generate construct. The `Instr` `LogicStructure` keeps the
  encoding's 5-bit fields, since the immediates are built from them, so the narrowing is a helper at the use sites
  rather than a property of the record. I also checked the default (32): it passes step 1's testbench.

## Step 2: Zba and Zbb

- **What:** all in EX. A stage-local `f7` holds `funct7` where it selects an operation (register-register
  instructions and immediate shifts) and 0 elsewhere. It replaces the base's 1-bit `alt`. A Dart helper,
  `byF7(base, {funct7: result, ...})`, emits a `Case` on `f7` whose default is the base operation. Each of the eight
  existing funct3 `CaseItem`s now calls it with a map of its variants, so the decode table reads per funct3, as in
  the ISA tables. A second `Case` on the `rs2` field selects Zbb's unary operations (`unary`, under funct7 `0x30`
  with funct3 1, except for `rol`). The bit-manipulation functions are Dart list operations that build hardware:
  - `ctz`: a `fold` of a priority mux chain.
  - `clz`: `ctz(a.reversed)`.
  - `cpop`: a `reduce` of 6-bit adds.
  - `orc.b` and `rev8`: a list of bytes, `rswizzle`d or `swizzle`d.
  - Rotates: built from two shifts.
- **Where:** 4 hunks, all in EX plus the signal declarations, so the change stayed local. ID needed nothing: the
  `rs1`-only instructions are OP-IMM, and `zext.h`'s `rs2 = x0` never matches a hazard.
- **Easy/hard:** Dart made this the most pleasant step. Map literals, list comprehensions, `fold` and `reduce`
  express decode tables and bit-counting trees compactly, and a local function returning a `Conditional` is an
  ordinary abstraction. Some rough edges:
  - ROHD has no rotate operator.
  - `>>` is arithmetic, `>>>` logical (Dart's convention, the reverse of what a Verilog reader expects).
  - Every constant needs `Const(v, width: n)`.
  - The Pipeline's SSA rule (a stage's own `p.get(x)` may feed only one `Conditional`) means repeated decode terms
    are re-fetched (`i().isA(...)`) or put in stage-local signals.

  It passed on the first simulation.

## Step 3: No forwarding from MEM

- **What:**
  - EX's `forward` loses its MEM term and is now one `mux` on WB.
  - The stall drops its `isA(Opcode.load)` term.
  - The `memFromEx` stage distance is removed. Nothing else served only the MEM path: `result` still feeds MEM.
- **Where:** 4 small hunks in ID and EX. Local.
- **Easy/hard:** the edit was trivial, but my first attempt failed (`auipc`). Before this step, the load-use stall
  and an EX redirect never coincided (a load doesn't jump). Now a JAL in EX and its dependent in ID do coincide. The
  Pipeline's `stalls[0]` held the ID flops, valid bit included, so the squashed instruction survived in ID and ran
  twice. The fix was to suppress the stall on a redirect. This hazard comes from `Pipeline`'s stall model: a stall
  is an enable on a stage's input flops, independent of the valid rewrites that implement squashes. Nothing in the
  abstraction ties the two together. I added it to the toolchain README.

## Step 4: Branches resolved in MEM

- **What:**
  - Two new pipelined signals, `jumps` and `target`, written in EX (`p.get(jumps) < ...`, `p.get(target) < ...`)
    in place of the old combinational `redirect` and `target`.
  - MEM drives `redirect < p.get(jumps)`, so the redirect comes straight from MEM's input flops (confirmed in the
    generated SV).
  - EX gains a squash: `p.get(valid) < p.get(valid) & ~redirect`. It comes before `jumps` is computed, so a squashed
    jump doesn't jump.
  - The PC mux takes `pipe.get(target, 3)`.
  - Because EX's valid rewrite now includes the squash, and ID's `p.get(valid, 1)` sees EX's rewritten valid, the
    stall's explicit `~redirect` from step 3 became redundant and was removed (its comment now says why).
- **Where:** 7 hunks: the declarations, EX, MEM and the PC. The change had to touch every place the redirect is
  produced or consumed, but no stage's structure changed.
- **Easy/hard:** easy. Carrying a value one stage further is what `Pipeline` is for: writing `p.get(x)` in EX
  instead of a plain signal is enough, and the pipeline adds the flops. It passed on the first simulation. The one
  subtlety is the Pipeline's semantics: a stage's rewritten value, not its input, is what other stages see.
  Sometimes that helps (the stall comes out right for free), but it's implicit.

## Step 5: Data-memory wait states

- **What:**
  - A new constructor argument and `addInput('dmem_ready', ...)` after `dmem_rdata` (the tb connects by name).
  - A stage-local `hold`, driven in MEM: a valid load or store with `~dmemReady`, gated by `~reset` so reset still
    flushes the pipeline if the memory isn't ready.
  - The Pipeline's stall list goes from `[stall, null, null, null]` to `[stall | hold, hold, hold, hold]`, freezing
    every stage including WB (whose register write repeats, as allowed).
  - The PC mux holds on `stall | hold`.
- **Where:** 4 core hunks, plus the port and `main`. Local: no signal threaded through stages.
- **Easy/hard:** this is where `Pipeline` paid off most. The per-stage `stalls` list is exactly a pipeline-wide
  hold, emitted as hold-path enables on every stage's flops. Holding the ID-to-EX flops also overrides the stall's
  bubble, with no extra logic. Redirect and hold are exclusive (MEM holds either a control transfer or a load/store),
  so the PC mux needs no priority between them; a comment says so. It passed on the first simulation.

## Overall

- **Absorbed well:**
  - The parameter (a constructor argument, with list-built register state).
  - The added ALU operations (Dart collections and closures as decode tables and bit-twiddling generators).
  - The deeper redirect: `p.get(x)` in an earlier stage adds the pipeline register.
  - The pipeline-wide hold: `Pipeline`'s `stalls` slots.
  
  Steps 3 to 5 were each 4 to 7 small hunks in the one file.
- **Absorbed poorly:**
  - Interactions between `Pipeline`'s stall enables and the hand-written valid/squash logic (step 3's failure). The
    abstraction carries data and enables, but squashing is user logic. A change that makes stalls and squashes
    coincide must be reconciled by hand, and the reconciliation in step 4 relied on the implicit "later stages see
    the rewritten value" rule.
  - Step 1 also touched every register-index use, because the encoding record can't carry the narrowed width.
- **Deviations:** none from the spec.
  - `hold` is gated by `reset`, because pipeline flops aren't reset (reset flushes by invalidating fetches), so a
    hold during reset would block the flush.
  - The register file still has no reset.
  - WB's write repeats during a hold.
- **Tool problems:** none new beyond the gotchas added to `toolchains/rohd/README.md`: `Pipeline` stall semantics,
  no rotate, `>>`/`>>>`, `int.log2Ceil`. Builds took about 2-3 s.

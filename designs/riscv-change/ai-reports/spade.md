# RISC-V change study: Spade

The core is `designs/riscv-change/spade/src/main.spade`: one file, one `pipeline(4)` with `reg;` stage markers, and
decode and ALU as pure `fn`s over enums. There is no adapter: `riscv_dut` is a `#[no_mangle(all)]` entity in the same
file. All five steps passed their testbenches on the first compile, and bench ran in 6174, 6142, 6696, 7374 and
7529 cycles. The only failed simulation was a deliberate experiment in step 3.

## Step 1: RV32E (size parameter)

- **Change**: the pipeline gained a generic with a default, `pipeline(4) riscv<#uint NREGS = 32>`, and `riscv_dut`
  sets it with `inst(4) riscv::$<NREGS: 16>`. The register file became `Memory<uint<32>, NREGS>`.
- **Threading**: the register index was a literal `uint<5>` in 8 places: `Insn`'s three fields, the `Write` alias,
  `register`, `forward` and `read_reg`. Each of those became generic over an index width `R` (`struct Insn<#uint R>`,
  `type Write<#uint R>`, `fn decode<#uint R>`, ...).
- **Pinning the width**: `R` is fixed in one place, an annotation on decode's result:
  `let insn: Insn<{uint::bits_for(NREGS - 1)}> = decode(instr);`. Inference carries it everywhere else, including
  the register file's write and read addresses (`bits(instr, 15)` narrows to 4 bits).
- **Easy**: generic defaults, type-level expressions and type inference. The parameter is one declaration plus one
  annotation.
- **Hard**: Spade can't name a derived type inside the generic helpers (they take `R`, not `NREGS`), so every
  helper's signature changed.
- **Correctness at both sizes**: I checked the default (32) with an unparameterized `inst`; it passed step 1's
  testbench before I set 16.

## Step 2: Zba and Zbb (added logic)

- **Decode**: `AluOp` gained 20 variants. `alu_op(funct3, alt)` became `alu_op(imm, funct3, funct7, rs2)`, a `match`
  on `(imm, funct7, funct3)` tuples. Zba/Zbb encodings come first, then a fallback to RV32I's funct3 table, where
  funct7 is 0 or belongs to an immediate.
- **Stall rule**: needed no decode change. The unary ops are OP-IMM, so they read only `rs1`, and `zext.h`'s `rs2`
  field is x0, so decode's `Option` makes it "reads nothing".
- **ALU**: 20 new arms, mostly one line each, reusing `less` (min/max) and the load path's `extend` (sext/zext).
- **Bit-level ops use array combinators**:
  - `clz` and `ctz` share a `fold` over `as_bits()` (`ctz` uses `.reversed()`).
  - `cpop` is a fold.
  - `orc.b` and `rev8` work on `a.as_bits().chunks::<8>()`: `bytes.map(fn |x| [x.reduce_or(); 8]).flatten().as_uint()`
    and `bytes.reversed().flatten().as_uint()`.
- **Locality**: the change stayed in decode, the enum and the ALU. The pipeline was untouched, and forwarding needed
  nothing.
- **Easy**: tuple `match` with ordered arms reads like the encoding table. Array combinators make the byte ops
  one-liners.
- **Hard**:
  - There are no or-patterns, so the RV32I fallback is a nested `match`.
  - The folds doubled the generated Verilog (2229 to 4554 lines; see the toolchain README on fold's wiring).

## Step 3: No forwarding from MEM (removed logic)

- **Removed**:
  - MEM's `bypass` value.
  - EX's two-entry writes array.
  - The `loading` signal (load-only rd).
- **Simplified**: `forward` existed to fold over several writes, youngest last. Only WB's write remains, so it now
  takes a single `Write` (a two-arm `match`).
- **Stall**: it now matches on `stage(ex).rd` instead of `stage(ex).loading`.
- **New interaction**: a taken JAL/JALR in EX writes `rd`, and the instruction it squashes in ID may read it.
  - Spade's stall (`reg[!stall]`) holds the IF/ID register, so the squashed instruction stayed in ID. The next
    cycle it was no longer squashed, and it executed.
  - The fix gates the stall with ID's own `valid` (`let stall = valid && match stage(ex).rd {...}`), computed before
    it. That reorders two lines.
  - Without the gate, step 3's testbench fails: I checked by removing it.
- **Easy**: removing a path is deleting the `stage(mem).bypass` reference and its definition. The stall is the
  same positional stage reference to a different name.
- **Hard**: Spade's built-in stall has no notion of squash. The base design's hand-carried `valid` flag must be
  threaded into the stall condition once a stall can coincide with a redirect.

## Step 4: Branches resolved in MEM (pipeline depth)

- **Change**: four stage references changed from `stage(ex).redirect` to `stage(mem).redirect`:
  - the PC mux;
  - IF's and ID's squash;
  - a new squash term in EX's `valid`.
- **Registers come free**: `redirect` is still computed in EX. Referencing it from MEM gives its pipeline-register
  copy, so the decision and the target come from flip-flops without declaring any register. The generated
  `s3_redirect` drives the PC.
- **Squash**: EX's `redirect` and `rd` already depend on its `valid`, so squashing EX also cancels its own redirect
  and writes. Step 3's gate already suppresses a stall from a squashed ID.
- **Easy**: this is Spade's strongest point here. Retiming a decision is changing which stage a name is read from;
  the 4 hunks are 4 lines.
- **Hard**: nothing.

## Step 5: Data-memory wait states (interface change)

- **Interface**: `DataBus` gained a `ready: bool` field, and `riscv_dut` a `dmem_ready` port passed into it.
- **Hold**: MEM computes `wait` (a valid load or store, and `!dmem.ready`). The MEM-to-WB marker became
  `reg[!wait];`.
- **Why one marker suffices**: in Spade's dynamic pipelines, a false condition holds that boundary and every
  earlier one, so IF re-fetches its PC via `stage.ready`. A stage's valid bit takes a bubble only when the stages
  after it advance (`valid_next = !(downstream_enable && !cond) && ...`). So during a hold the ID/EX stall's bubble
  is suppressed, and the hold takes precedence with no code.
- **During a hold**:
  - The waiting store keeps driving the bus from its held MEM registers.
  - WB gets a bubble but repeats its held instruction's register write, which the spec allows. Its write doesn't
    look at `stage.valid`.
  - `dmem_rdata`'s X is never registered.
- **Scatter**: core +7/-1 lines in one hunk. The other 3 hunks are the bus struct, the port and the bus
  construction.
- **Easy**: the cross-cutting part of this change, holding every stage and keeping the hold ahead of the stall, is
  the language's built-in pipeline-enable semantics. It needed no threading through the stages.
- **Hard**: confirming those semantics took reading the compiler's `pipelines.rs`. The book doesn't spell out how
  enables and bubbles compose.

## Overall

- **Absorbed well**:
  - Steps 4 and 5, the two that cut across the pipeline. Positional stage references made the retiming a renaming
    of 4 references. The dynamic-pipeline `reg[cond]` made the whole-pipeline hold one condition, with the
    hold-over-stall priority built in.
  - Step 3 was mostly deletion.
  - Step 2 stayed in decode and the ALU, which `match` and array combinators keep compact.
- **Absorbed less well**:
  - Step 1 touched every helper signature to make the index width generic. Inference then made the call sites free.
  - Step 3 exposed that Spade's stall has no squash. The hand-carried `valid` that the base design already needed
    must now also gate the stall.
- **Deviations**:
  - The register-file write port stays `(bool, rd, x)` with `(false, 0, 0)` for no write. As in the base, the WB
    write isn't gated by `stage.valid` during a hold (it repeats, as allowed).
  - The stall's enable still drives every register of the held boundaries, as in the base (the known fanout cost).
    The hold's enable now does the same for every boundary.
  - Design choices (control-only reset, hold paths) are unchanged: Spade's pipeline registers hold through the
    enable mux, and only `pc` is reset.
- **Tool problems**: none new. All builds succeeded on the first try; the README records the new gotchas.

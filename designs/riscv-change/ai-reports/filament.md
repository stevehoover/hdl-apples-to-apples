# RISC-V change study: Filament

The core is `designs/riscv-change/filament/riscv.fil`, one file with no adapter. As in the base design, every signal
lives in one interval, `['G, 'G+1]`, of an invocation that recurs every cycle. State lives in trusted `ContPrev`
primitives, and every gate is a component instance. So the timeline types check widths and structure, not pipeline
timing (see the file's header and the toolchain README).

Every step passed its testbench on its first successful compile. bench ran in 6174, 6142, 6696, 7374 and 7529
cycles. The failures before that:
- step 1: one type error (log2 bounds);
- step 2: one type error (pow2 sign);
- step 3: none in the design (one edit-script mismatch, nothing compiled);
- step 4: one build failure, my own over-broad text replacement;
- step 5: none.

## Step 1: RV32E (size parameter)

- **Change**: the pipeline body moved from the `#[toplevel] riscv_dut` into `comp Riscv[?NREGS=32]` (an optional
  parameter with a default). It has the same ports, and its body is unchanged apart from the header.
  - `riscv_dut` became a thin wrapper that instantiates `Riscv[16]` and connects the ports.
  - It has to be a wrapper: a parameterized top can only get its values from a `--bindings` file, and with one
    `build.sh` renames every module, so the module would no longer be `riscv_dut`.
- **Threading**: the index width `K = log2(NREGS)` (a `with { let K = ... }`) is threaded explicitly. `Decode[K]`,
  `RegFile[K]` and `Forward[K]` gained a parameter. Every 5-bit port, slice, `Eq`, `ReduceOr` and pipeline register
  for `rd`/`rs1`/`rs2` changed, about 20 places in 22 hunks.
  - `RegFile` builds `pow2(K)` registers, reads them through the existing recursive `Pick[32, K]` and decodes the
    write with `Is[K, i]`.
  - `Decode` slices the low `K` bits of each field (`Slice[32, 6+K, 7]`). The S-immediate needed its own 5-bit
    `rd` slice.
- **Easy**: parameters and widths are symbolic, and the compiler proves every width for all values. The existing
  generators (`for`, `Pick`) were already parameterized.
- **Hard**:
  - Filament has no type inference across components, so every signature carrying an index changed.
  - The solver knows nothing about `log2`. `K > 0` and `K <= 5` had to be stated as `where K > 0, K <= 5,
    NREGS == pow2(K)` on `Riscv`, which may name its `with` lets; it is checked at each instantiation (one failed
    compile).
- **Correctness at both sizes**: the default (32) passes step 1's testbench (and step 5's at the end).

## Step 2: Zba and Zbb (added logic)

- **Where**: all in `Alu`, plus two new recursive components. `Decode`, the pipeline and the stall rule are
  untouched.
  - The unary ops are OP-IMM, so they don't read `rs2`; `zext.h` reads `x0`.
  - The ALU decodes funct7 from the I-immediate already in `ex_imm` (it holds `instr[31:20]` for OP too). So Zb
    needed no new decode output or pipeline register, only two more ALU inputs (`use_imm`, `funct7`).
- **Constructs**:
  - ANDN/ORN/XNOR: one `Xor` of `b` with a sign-extended `alt`, feeding the existing and/or/xor.
  - The rest is a second funct3-indexed result bundle, `zb_result[8]`, picked by the existing `Pick` and selected
    over the RV32I result by a `zb` flag. That flag is funct7's bits 29/27/25, gated to OP and OP-IMM funct3 1/5.
  - Shared datapaths:
    - one shift-and-add for `sh1add`/`sh2add`/`sh3add`, shifting by funct3[2:1];
    - one min/max from the existing `Compare`;
    - one rotate, a `{a, a}` right shift by `shamt` or `-shamt`;
    - `sext`/`zext` from slices.
  - `clz`/`ctz` share a recursive `CountZeros[K, T]` (T chooses which half is scanned first), and `cpop` is a
    recursive `Popcount[K]`.
  - `rev8` and `orc.b` are a 4-iteration `for` over byte slices into bundles, packed by the library's
    `ConcatBundle`. It puts element 0 in the MSBs, which is exactly `rev8`.
- **Easy**: recursive, parameterized components make the counting trees short, and the type checker proves their
  slice bounds.
- **Hard**:
  - There is no `case`/match, so selection is hand-built mux chains over hand-picked funct7 bits.
  - There are no clz/popcount/rotate/bit-reverse primitives.
  - At ~1,990 core tokens, this was by far the largest step.
  - The recursion only checked after `assume H > 0;`: the solver doesn't know `pow2(K-1) > 0` (one failed compile).

## Step 3: No forwarding from MEM (removed logic)

- **Removed**: `Forward`'s three MEM ports and its MEM compare, AND and mux. Both call sites lost three arguments.
- **Stall**:
  - `hazard` now uses `ex_writes` (valid, writes, `rd != 0`), which EX→MEM already computed for `mem_writes`.
  - The load-only `ex_valid_load`/`ex_loads` gates are deleted.
  - Filament allows forward references, so using a signal defined later in the stage order needed no reordering.
- **Dead logic**: none else. `mem_writes`/`mem_rd`/`mem_result` still feed WB, and `mem_is_load` still selects WB's
  value.
- Local: 7 small hunks, a net removal (−278/+107 tokens).

## Step 4: Branches resolved in MEM (pipeline depth)

- **Change**:
  - EX's `redirect` became `taken`, which is registered into two new pipeline registers, `mem_redirect` (reset) and
    `mem_target`.
  - `next_pc` and the IF/ID squash logic read those directly instead of EX's combinational signals.
  - A new `ex_live = ex_valid & !mem_redirect` kills the instruction in EX. It replaces `ex_valid` in `taken`,
    `ex_writes` and `ex_stores`.
  - Because `ex_writes` also drives the stall, the stall correctly ignores a squashed EX instruction.
- **Easy**:
  - Every pipeline register is a named one-line instance, so adding two is two lines.
  - The existing squash/stall structure (`squash = stall | redirect`) only needed its source renamed.
- **Hard**:
  - Without a way to alias a wire, renaming `redirect` meant editing each use (4).
  - My blanket rename also hit `not_redirect.out`, a build failure.

## Step 5: Data-memory wait states (interface change)

- **Interface**: `dmem_ready` is added to `Riscv`'s and `riscv_dut`'s port lists and to the wrapper's
  instantiation.
- **Hold**:
  - `wait = (mem_loads | mem_stores) & !dmem_ready`, in MEM.
  - Every pipeline register (33: PC, ID valid, the 19 ID→EX, 9 EX→MEM, 3 MEM→WB) changed from
    `ContPrev[W, S]<'G>(x)` to `Hold[W, S]<'G>(wait.out, x)`.
  - The existing `Hold` (a mux around a `ContPrev`, used for the IF/ID registers on a stall) gained an optional reset
    parameter (`?SAFE=0`) and an output renamed to `prev`. So no reader of a pipeline register changed; only the two
    IF/ID readers went from `.out` to `.prev`.
  - The IF/ID registers' hold became `squash | wait`.
  - With every register holding, the hold takes precedence over the stall bubble, and WB's write simply repeats.
- **Valid-qualified load**: MEM needed a load flag qualified by valid. The unqualified `mem_is_load` became
  `mem_loads` (`ex_live & is_load`, reset), which also serves WB's mux.
- **Scatter**: Filament has no clock enable or register block to wrap, so the hold touches every register line,
  though not their readers. It came to 8 hunks of mostly one-for-one line replacements (−819/+981 core tokens), done
  mechanically by one regex over the core.
  - The types don't help here. A run-time stall is outside timeline types: Filament's event-driven enables are
    static, and its `Register`'s enable is its invocation event, not a signal. So the hold is just more muxes the
    types can't see.

## Overall

- **Absorbed well**:
  - The removal (step 3) and the deeper pipeline (step 4) were small and local: pipeline registers are named
    one-line instances, and forward references mean no reordering.
  - Step 1's width threading was mechanical, and the compiler proved every width symbolically.
- **Absorbed poorly**:
  - **Step 2**: no expressions, `case` or bit-manipulation primitives, so 22 instructions became ~130 lines of
    instances and mux chains.
  - **Step 5**: no enable construct, so a pipeline-wide hold means a mux on every register. It stayed manageable
    only because the base already had a `Hold` component whose output could take `ContPrev`'s port name.
  - **Step 1**: the parameterized top forced a wrapper component, because bindings rename modules.
- **Deviations**:
  - Zb's funct7 comes from the I-immediate already in `ex_imm` rather than a new decode output; the I-immediate
    holds it for OP too.
  - Pipeline registers still load every cycle except on a stall or wait, as in the base: the hold path is the
    `Hold` mux.
  - `NREGS` must be a power of 2, because the register-file read is a `pow2(K)`-input mux tree. 16 and 32 are.
- **Tool problems**:
  - The solver needs hints for `pow2`/`log2` (bounds via `where`, `assume H > 0`); noted in
    `toolchains/filament/README.md`.
  - Otherwise each compile took ~0.5 s, and errors were precise.

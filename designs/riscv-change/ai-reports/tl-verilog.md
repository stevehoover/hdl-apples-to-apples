# TL-Verilog: RISC-V change study

All five steps pass their testbenches and are recorded. Bench takes 6174, 6142, 6696, 7374 and 7529 cycles, the
reference counts. The design is still one file, `designs/riscv-change/tl-verilog/riscv.tlv`: a `\TLV cpu(...)` macro
(the component) with one `|cpu` pipeline, `@0` (IF) to `@4` (WB), and an `\SV` `riscv_dut` that instantiates it.
There is no adapter.

## Step 1: register count as a parameter (RV32E)

- **What changed:** the macro gains a last parameter, `#_nregs`. M5 gives it a default, so it is optional:
  `m5_var(NRegs, m5_if_eq(['#_nregs'], [''], 32, #_nregs))`. The index width is a second M5 variable,
  `m5_var(RegBits, \$clog2(m5_NRegs))`.
- **Where:** three uses.
  - `$rd` and `/src$reg` are `[m5_RegBits-1:0]`, sliced `$instr[7 +: m5_RegBits]`.
  - The register file's replication is `/xreg[m5_calc(m5_NRegs-1):1]`.
  - `riscv_dut` passes 16.
- **Locality:** fully local (3 core hunks). The `/xreg` replication, the indexed read `/xreg[$reg]` and the write
  decode `#xreg` all follow the range without edits.
- **Checks:** I also ran the default (no argument, 31 registers) against the step 1 testbench, and it passes.
- **Easy:** the replicated scope makes the register count one range.
- **Hard:** finding the form, which took three scratch compiles. TLV macro parameters have no declared defaults, so
  the default is an M5 conditional on an empty argument. The derived width must be an M5 variable, unquoted (quoted,
  `m5_get` is emitted verbatim). An `\SV_plus` localparam can't size pipesignals, because SandPiper's generated
  declarations are included before it.

## Step 2: Zba and Zbb

- **ID:** seven class booleans in the base's decode style (`$is_shadd`, `$is_minmax`, `$is_zexth`, `$is_rotate`,
  `$is_unary`, `$is_orcb`, `$is_rev8`), decoded from `$funct7`, `$funct3` or the 12-bit immediate.
- **ANDN, ORN and XNOR:** these reuse the base ALU. Their encoding is XOR/OR/AND with `instr[30]`, so the existing
  `$alt` flag selects an inverted `$op2_inv`.
- **EX:** the Zb results are added at the front of the `$alu` ternary chain.
  - ROL is ROR by −shamt (one 64-bit funnel shift).
  - CLZ, CTZ and CPOP share one `$countones`. CTZ is the count of the ones below the lowest one,
    `~x & (x-1)`. CLZ is CTZ of `$src1` reversed (`{<<{$src1}}`).
- **Stall rule:** no change. RORI and the unary ops are OP-IMM, which already reads only rs1. ZEXT.H's rs2 is x0,
  which never matches a nonzero rd.
- **Locality:** local to the decode and the ALU (4 hunks, all additions apart from `$alt`'s comment and the three
  logic ops). Forwarding, staging and the result path needed nothing: a new pipesignal is staged to wherever it is
  used.
- **Easy:** no pipeline-register plumbing, and SV operators (`$countones`, streaming) work inside TLV expressions.
- **Hard:** TLV expressions have no `case`, so the ALU is a long priority `?:` chain.
- **Attempts:** one failed build. Verilator rejects a streaming concatenation as a `?:` operand, so it got its own
  pipesignal.

## Step 3: no forwarding from MEM

- **What changed:** the MEM line of EX's forwarding mux (`|cpu>>1$result`) is deleted, and `>>1$is_load` is dropped
  from the stall condition, so it stalls for any dependency on the instruction in EX.
- **Locality:** two lines, local; it passed first time.
- **Dead logic:** nothing else became dead. `$result` is still MEM's address and WB's value.
- **Easy:** removing logic is deleting the reference. The staging flop it implied disappears with it.

## Step 4: branches resolved in MEM

- **What changed:** the decision (`$redirect`) and `$target` stay in EX. Only the references to them move one
  transaction older.
  - The PC mux reads `>>3$redirect`/`>>3$target` instead of `>>2`.
  - ID's squash (`$live`) adds `>>3$redirect` to `>>1` and `>>2`. It covers EX's decision (the instruction will be in
    EX when the branch is in MEM), MEM now, and MEM when this was in IF.
  - ID's hold condition adds the new term too.
- **Pipeline registers:** SandPiper stages `$redirect` and `$target` into @3 automatically, so the redirect starts
  from flip-flops (`CPU_redirect_a3`, `CPU_target_a3`) with no new code.
- **Locality:** 3 hunks, local; it passed first time.
- **Easy:** a deeper pipeline in TL-V is retiming, by changing `>>N`. This is the language's strongest case here.
- **Hard:** reasoning out each `>>N`, since an off-by-one silently changes cycle counts.

## Step 5: data-memory wait states

This is the one change that cut across the design.

- **Why it is hard in TL-V:** a TL-V pipeline advances one transaction per stage per cycle, and pipesignals have no
  hold semantics: a when-condition makes values don't-care, not held. ID already held through recirculation
  (`$instr = hold ? >>1$instr : ...`), but making every stage hold means recirculating everything each stage passes
  on (about 25 signals into EX, 9 into MEM and 3 into WB).
- **The structure I used:** each stage after ID works on its own scope, `/ex`, `/mem` and `/wb`. Each scope is loaded
  at the previous stage by one `$ANY` line, which recirculates while the pipeline holds:
  `/mem` at @2 is `$ANY = |cpu>>1$hold ? >>1$ANY : |cpu/ex$ANY;`. This is the flow library's stall-stage idiom
  inside one pipeline.
  - It gives each stage-boundary flip-flop a hold path (an enable), with no duplicated flops.
  - `$hold` is computed in MEM: `/mem$valid && (load || store) && ! $_dmem_ready && ! $_reset`. Reset overrides it
    so that reset still empties the pipeline.
  - IF refetches the same PC, and ID's existing recirculation ORs in `>>3$hold`.
  - EX's bubble from a stall is ignored during a hold, because `/ex` recirculates.
- **Edits outside the new lines:**
  - EX's and MEM's logic were re-indented into their scopes (formatting, uncounted).
  - Every cross-stage reference gained a scope: `/ex>>1$rd` in the stall, `|cpu/wb>>3$...` in the write-through
    and forwarding, `/mem>>3$redirect` at the PC, and `|cpu/wb$...` at the register-file write.
  - `riscv_dut` gains the port, and its `dmem_*` outputs read `/mem$...`.
- **Scale:** 14 core hunks, threaded through every stage, against 2-4 for the other steps.
- **Attempts:** two failures.
  - A build error (EARLY-USE): inside `/wb`, `$hold` named `/wb`'s own signal, which `$ANY` then tried to supply.
    The fix was `|cpu$hold`.
  - Every program timed out because of a SandPiper bug. `$ANY` sizes each carried signal by its *ranged* uses only,
    so `$result` (used whole and as `$result[1:0]`), `$funct3` and `$src2` were silently truncated to 2, 2 and 16
    bits. The fix gives one whole use of each an explicit range (`$result[31:0]`), with a comment.

## Overall

- **Absorbed well:**
  - Step 4 (pipeline depth) and step 3 (removed logic): both are edits to `>>N` references, and staging follows.
  - Step 2 (added logic) and step 1 (size parameter): both local. A new signal needs no plumbing, and the replicated
    register file follows its range.
- **Absorbed poorly:** step 5. A whole-pipeline hold contradicts TL-V's one-transaction-per-cycle model.
  - It forced a structural change: per-stage scopes with `$ANY` recirculation, and every cross-stage reference
    re-pathed.
  - It met a SandPiper `$ANY` sizing bug.
  - `$ANY` still kept it far smaller than recirculating each signal by name. The alternative, splitting `|cpu` into a
    pipeline per stage (the flow library's stall pipeline), would have rewritten every hazard reference.

### Deviations

None from the spec or the designer choices.

- Updates keep hold paths: the `$ANY` recirculation and ID's existing recirculation.
- Only control is reset: `$hold` is overridden in reset, and staging flops are unreset as before.
- Step 3's MEM forwarding is removed.
- One minor addition: ID's hold condition also holds the IF→ID registers for a known-squashed instruction
  (`/ex>>2$redirect`, `/mem>>3$redirect`), extending the base's hold of don't-care values to the new squash timing.

### Tool problems

- SandPiper's `$ANY` sizing silently truncates signals that are also used in part (step 5), with no warning.
- Verilator rejects a streaming concatenation in `?:` (step 2).
- The macro-default and `$clog2`-width forms took scratch compiles to find (step 1).

All are recorded in `toolchains/tl-verilog/README.md`.

## Recorded results

`bin/compare riscv-change tl-verilog` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | tl-verilog | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 2,534 / None / None / 2,611 / 2,809 | 2,906 / None / None / 3,018 / 3,125 |
| sky130 area (µm²) / flops | 59,666 / 883 | 60,524 / 882 |
| Logic depth | 34 | 28 |
| Power / tool-gated power (mW) | 6.6674 / 4.1507 | 6.9217 / 4.5026 |

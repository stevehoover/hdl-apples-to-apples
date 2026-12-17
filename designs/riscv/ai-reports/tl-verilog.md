<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-30, verbatim: the controlled re-run of this HDL in a clean copy of the repo, without the coordinator's implementation (METRICS.md "Working with an AI"). Primary data for ANALYSIS.md "Working with an AI". -->

## Status

The TL-Verilog RV32I pipeline passes the full flow (`bin/compare riscv tl-verilog --no-record`): Sim, Gate sim and the tool-gated gate sim all PASS. All 41 programs (the rv32ui suite plus bench) run in exactly their expected cycle counts; bench takes 6170 cycles.

| Measure | Value |
|---|---|
| Core | 89 lines, 1559 tokens |
| Total | 106 lines, 1726 tokens, 3153 chars |
| Build | ~2.1 s (cloud round trip) |
| Generated SV | 209 lines |
| sky130 | 7533 cells, 68523 µm², 1405 flops |
| iCE40 | 4309 LUTs |
| Critical path | 25.9 ns, logic depth 35 |
| Power | 8.48 mW (tool-gated 8.30 mW) |

There is 1 lint warning, Verilator's DECLFILENAME: the module is `riscv_dut` but the file is `riscv.tlv`, which also applies to `riscv.sv`. I compared nothing against the SV reference: there is no `results.json` yet, and I didn't run its flow.

## Files

- `/tmp/fair/tlv/repo/designs/riscv/tl-verilog/riscv.tlv` is the whole design. Its top is `riscv_dut` with the spec's flat ports, so there is no `adapter.sv` and no other build glue.
- `/tmp/fair/tlv/repo/toolchains/tl-verilog/README.md` gets two new gotchas in "Use":
  - `--clkGate` is SandPiper's default. Any when-condition instantiates a `clk_gate` module the design must supply, so ungated code with `?$valid` needs `--clkAlways` on the version line.
  - SV system functions must be written `\$signed(...)` inside TLV expressions.
- `build.sh` was unchanged.

## Idioms used

- **One pipeline:** a single `|cpu` with `@0` IF, `@1` ID, `@2` EX, `@3` MEM and `@4` WB. Pipesignals stage themselves, so there are no pipeline-register structs. Everything EX computes, such as the store data `$b`, simply reappears in MEM.
- **`>>N` references:** used for all inter-instruction communication.
  - In EX, `>>1` is the instruction in MEM and `>>2` the one in WB (forwarding).
  - In ID, `>>1` is the instruction in EX (load-use check).
  - The PC uses `>>3$redirect`/`>>3$target` (EX's redirect, one cycle later), `>>2$stall` (hold) and `>>1$reset`.
- **Stall:** the ID hold is a recirculation, `$instr = >>1$stall ? >>1$instr : $instr_if` (same for `$pc`). IF holds by keeping the PC and re-fetching. EX gets a bubble through `$valid = $id_valid && ! $stall && ! >>1$redirect`.
- **Operands:** a replicated `/src[1:0]` hierarchy for rs1/rs2 handles the register read and the forwarding mux, written once for both.
- **Register file:** `/xreg[31:0]` at `@4` with `$value = $wr ? |cpu$rd_value : $RETAIN`. ID reads it as `|cpu/xreg[$reg]>>3$value`, which is the current-cycle value after the write, so write-through comes for free.
- **When-conditions:** `?$valid` scopes for EX and MEM logic. The base is compiled with `--clkAlways` (ungated), leaving the gating for an `@low-power` variant.
- **Decode:** an SV `typedef enum` for opcodes in the `\SV` region, class booleans (`$is_load` and so on), and ternary chains for the immediate, ALU, branch compare and load extension (TLV expressions have no `case`).
- **Core markers:** a second `@0`/`@3` block after END-CORE holds the port wiring (TLV is order-independent), so the core region stays contiguous.

## Easy and hard

- **Easy:**
  - No pipeline-register plumbing at all.
  - Forwarding and hazard checks read as "the instruction N ahead", and squash/valid propagation is a few one-line expressions.
  - Write-through needed no special logic.
  - It compiled with no SandPiper warnings on the first build.
- **Hard or subtle:**
  - Choosing the `>>N` for references across stages. You have to reason "consumer stage + N − producer stage = number of flops" (e.g. `>>3` for a redirect computed in `@2` used by the PC in `@0` a cycle later). Off-by-one mistakes there would silently change cycle counts.
  - A stall (hold) isn't native to the transaction model, which assumes one new transaction per stage per cycle. I expressed it as recirculation in ID plus a held PC. The obvious TL-V alternative, replaying the instruction, would cost 2 cycles instead of the pinned 1.
- **The one functional bug:** SRA/SRAI broke because `$signed(a) >>> s` sat inside an unsigned `?:` and became a logical shift. That is an SV semantic issue, not a TL-V one, and a `32'(...)` cast fixed it.

## Deviation from the pinned microarchitecture

None. The language expressed the pinned microarchitecture directly, cycle-exact.

## Documentation consulted

Only the repo: `README.md`, the skill file, `SPEC.md`, `METRICS.md`, the testbench, the SV reference, the TL-Verilog toolchain README and `build.sh`, and the ring and ring@low-power TLV. I also read SandPiper's `--sphelp` output for the `--clk*` options. The rest was prior knowledge of TL-V; no web pages, and no Makerchip skill, tools or local repos.

## Observations for comparing HDLs

- The core is mostly datapath expressions; control and hazards are about 10 lines.
- The generated SV is a readable flat netlist of `assign`s, with names like `CPU_rd_a3` and `` `line `` directives back to the `.tlv`.
- The one thing that breaks an elaboration with otherwise-correct code is the default clock-gating strategy.
- Each build depends on the network (the cloud compile service).

## Recorded results

`bin/compare riscv tl-verilog` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | tl-verilog | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 1,705 / None / None / 1,731 / 1,910 | 1,812 / None / None / 1,897 / 1,897 |
| sky130 area (µm²) / flops | 71,142 / 1,360 | 70,264 / 1,361 |
| Logic depth | 31 | 30 |
| Power / tool-gated power (mW) | 9.1782 / 4.4594 | 9.1508 / 4.463 |

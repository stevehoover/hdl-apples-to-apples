<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-29, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

## Report: riscv in Spade, Pyrope and Silice

All three pass Sim and Gate sim (and gate sim with tool-inserted clock gates) at the pinned cycle counts: bench is 6170 cycles and all 41 programs match `list.txt`. Each result comes from a `--no-record` run on the final source. Nothing was recorded and nothing is committed.

| HDL | Core tokens (lines) | Total tokens | sky130 µm² | Flops | Crit. path (ns) | Power (mW) | iCE40 LUTs | Build (s) | Generated lines |
|---|---|---|---|---|---|---|---|---|---|
| SystemVerilog (reference) | 1754 (146) | 1819 | 70,640 | 1361 | 19.1 | 9.16 | 3145 | 0.01 | 156 |
| Spade | 2513 (204) | 2615 | 75,559 | 1393 | 47.2 | 10.29 | 3540 | 1.7–3.7 | 2946 |
| Silice | 1224 (92) | 1257 | 69,957 | 1390 | 21.8 | 9.98 | 3151 | 0.16 | 462 |
| Pyrope | 1921 (120) | 1970 | 70,550 | 1400 | 18.7 | 9.55 | 1618 | 0.08 | 749 |

All three use a 32-entry register file where the reference has 31 entries; that accounts for about 30 of the extra flops.

### Spade (`designs/riscv/spade/`: `src/main.spade`, `swim.toml`, `adapter.sv`)
- **Idioms:** I followed Spade's author's own core, spade-v (gitlab.com/TheZoq2/spade-v), which I cloned to /tmp for reference.
  - The whole CPU is one `pipeline(4)` with `reg;` stage markers and stage labels (`'id`, `'ex`, `'mem`, `'wb`).
  - Decode produces enums with payloads (`Kind::Reg{op: AluOp}`, `Load{width, signed}`, `Branch{cond}`, …) plus an `Insn` struct whose `rd`/`rs1`/`rs2` are `Option<uint<5>>`. `None` means "not read" or "x0", so the x0 rule and the reads-rs rules live in decode.
  - Forwarding is a `fold` over `[Option<(rd, value)>; N]` writes, youngest last.
  - The register file is `std::mem::clocked_memory` with `read_memory`.
  - The memories are `wire` bus structs with `inv` fields; MEM drives them with `set dmem.addr = …`.
- **Easy:**
  - `stage(ex).redirect` read in IF gives the value computed in EX this cycle, i.e. for the older instruction. That is exactly what forwarding, the load-use check and redirects need, with no backward-signal plumbing.
  - `match` on enums makes decode, the ALU and the branch compare readable.
  - The design passed simulation on its first successful compile.
- **Hard:**
  - Spade's stall support (`reg[!stall]`) holds IF/ID and gives EX a bubble (`stage.valid` false). But it has no flush, and `stage.valid` has no reset, so squashes and reset still need a hand-carried `valid` flag.
  - Cost: the stall enable drives every register at and before the stalled boundary, including the ~200-bit ID→EX register that only holds a bubble. That high-fanout net is the 47 ns critical path.
  - Experiment: I put the stall on the IF/ID boundary instead and made the bubble with my own `valid` flag. That gave 26.7 ns and 72,239 µm², but it contradicts Spade's model, so I kept the idiomatic version.
  - The x payloads of the `Option`s add AND gating, as already noted for the ring.
- **Compiler issues:**
  - Passing a `Memory` to a user entity produces Verilog that Verilator rejects.
  - A stage reference written directly inside `reg[...]` panics the compiler.
  - A name used in a stage reference can't be re-`let` in a later stage.
- **Toolchain:** no change to `build.sh`. README gotchas added.

### Silice (`designs/riscv/silice/`: `rv32i.si`, `adapter.sv`)
- **Idioms:** as in Silice's own pipelined CPUs (ice-v swirl and conveyor, which I downloaded from GitHub), one `always` block whose body is the pipeline `IF -> ID -> EX -> MEM -> WB`.
  - Variables assigned in a stage trickle down to later stages.
  - `^=` assignments carry hazard, redirect, target and bypass signals back to earlier stages in the same cycle.
  - IF holds on a stall by re-assigning its own variables (`instr = hazard ? instr : imem_data` reads the value ID holds).
  - Bubbles and squashes are a `valid` variable that each stage ANDs.
  - Decode uses a bitfield, one-bit opcode flags and register numbers set to 0 for "none"; the ALU is a `switch`; the register file is a table of flip-flops.
- **Why not `stall`:** the `stall` keyword only exists in algorithm pipelines, whose FSM start-up and step rules make the pinned cycle counts awkward.
- **Easy:** it is the most compact of all (1224 core tokens against 1754 for SystemVerilog), and its area and power are essentially the SystemVerilog baseline.
- **Hard:**
  - `riscv` and `stall` are keywords, hence the names `rv32i` and `hazard`.
  - Braced stages `{…} -> {…}` scope their declarations away from later stages.
  - In brace-less stages (the newer form), a declaration after a `switch` silently stops trickling down (looks like a bug).
  - `alt ? __signed(a) >>> n : a >> n` is a logical shift, because Verilog's signedness rules leak through.
- **Toolchain:** no change to `build.sh`. README gotchas added.

### Pyrope (`designs/riscv/pyrope/`: `riscv.prp`, `adapter.sv`)
- **Idioms:** a `mod` with one tuple-typed `reg` per stage boundary (`type Id`, `Ex`, `Mem`, `Wb`).
  - A one-hot `enum Kind` with `match` expressions and `in (...)` membership.
  - Small `comb`s for the ALU, branch compare and forwarding.
  - `wire` for the signals that earlier stages need from later ones (stall, redirect, target).
  - `reg regs:[32]U32:[ordering="fwd"]` is the write-through register file.
  - Immediates are built with `(…)#sext[0..<N]` bit packing.
- **Correction to the README's semantics gotcha:** at this commit, scalar and tuple `reg`s always read their current value, wherever the read is in the code. Only register arrays (memories) see same-cycle writes, because their default ordering is "program". I verified this from the generated Verilog and rewrote that README bullet.
- **Easy:**
  - `ordering="fwd"` gives write-through in a single attribute.
  - The memory primitive also lets Yosys map the register file to 4 iCE40 `SB_RAM40_4K` blocks, giving 1618 LUTs against 3145–3540 for the hand-written bypass mux in the others.
  - Best critical path of the four (18.7 ns).
- **Hard:**
  - Tuple literals don't pun field names (`pc=pc` is required).
  - `#sext[..]` with an open range fails in a `comb` and on a packed tuple; explicit ranges work.
  - Every register-tuple reset value has to spell out every field (`nil`s).
  - `lhd sim` segfaulted on a tiny test block.
  - The `stage[N]`/`pipe` constructs are latency-typed and feed-forward, so they don't fit a pipeline with feedback; it is written as a `mod` with registers.
- **Toolchain change:** lhd `` `include``s `cgen_memory_*.v` instead of defining it, so `toolchains/pyrope/build.sh` now copies the included files from `tools/src/livehd/ware/rtl/` into `gen/include/`. This is generic, and the ring still passes `--sim-only` for pyrope, pyrope@generic and pyrope@low-power. README gotchas and a Makerchip dependency note added.

### Across the three languages
- **Stall support:** only Spade has a built-in stall usable here. None of them has a flush, so all three carry a hand-written `valid` flag for squashes.
- **Same-cycle backward signals** are written three different ways: Spade's positional stage references (the most direct), Silice's `^=`, and Pyrope's `wire`.

### Files changed
- `designs/riscv/spade/` (`src/main.spade`, `swim.toml`, `adapter.sv`)
- `designs/riscv/silice/` (`rv32i.si`, `adapter.sv`)
- `designs/riscv/pyrope/` (`riscv.prp`, `adapter.sv`)
- `toolchains/pyrope/build.sh`
- `toolchains/{spade,silice,pyrope}/README.md`

Detailed results are in `build/riscv/{spade,silice,pyrope}/result.json`.

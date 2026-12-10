<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-29, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

## RISC-V (5-stage RV32I) in amaranth, myhdl, pymtl3 and rohd: all four pass

Every implementation passes Sim, Gate sim and tool-gated Gate sim: 41 of 41 programs, bench_cycles=6170, and every per-program cycle count matches list.txt. All results are from `bin/compare riscv <hdl> --no-record`; nothing was recorded. I made no toolchain `build.sh` changes and touched no git. My first sim runs showed the off-by-one cycle counts from the old list.txt; after your fix they pass.

| HDL | Core tokens / lines | Total tokens / lines | Generated lines | sky130 cells / area µm² | Flops | Critical path (ns) | Power (mW) | iCE40 LUTs |
|---|---|---|---|---|---|---|---|---|
| SV reference | 1754 / 146 | 1819 / 156 | 156 | 6335 / 70640 | 1361 | 19.07 | 9.16 | 3145 |
| amaranth | 2530 / 183 | 2766 / 200 | 793 | 5593 / 68055 | 1389 | 18.38 | 9.24 | 3225 |
| myhdl | 2575 / 250 | 2748 / 264 | 509 | 5500 / 69691 | 1390 | 14.24 | 9.71 | 3182 |
| pymtl3 | 2637 / 226 | 2852 / 250 | 367 | 5807 / 69051 | 1389 | 23.59 | 9.85 | 3229 |
| rohd | 2693 / 172 | 2949 / 193 | 1945 | 5267 / 62744 | 1362 | 15.04 | 8.34 | 2968 |

The SV row is from the current `build/riscv/systemverilog/result.json`, which another agent's run wrote.

**Shared convention:** all four set `rd = 0` in ID for instructions that write no register. Forwarding and write-back then only need `valid & rd == r & r != 0`, with no reg_write flag.

### amaranth (`designs/riscv/amaranth/riscv.py`, `adapter.sv`)
- **Idioms:**
  - `enum.Enum` with explicit shapes and values for opcodes and the funct3 groups (`AluOp`, `Cond`, `Width`).
  - An `Instr` `data.Struct` gives field views of the instruction word.
  - Each pipeline register is a `data.Struct`, created `reset_less`, with a separate reset valid `Signal` per stage.
  - The register file is `lib.memory.Memory` with two comb read ports, each behind an explicit write-through `Mux`.
  - Decode, ALU and load/store width use `m.Switch`/`m.Case` on enum members.
  - Python helpers `read()` and `forward()` build the bypass muxes.
- **Easy:** decode and immediates (`Cat(...).as_signed()` sign-extends on assignment), and whole-struct pipeline assignment (`ex.eq(dec)`).
- **Hard:** nothing really. The `rst`/`__` port names need the adapter.
- **Observations:**
  - The output is Yosys-style (793 lines).
  - It has 28 more flops than SV, likely because the 32-entry `Memory` keeps x0's word.

### myhdl (`designs/riscv/myhdl/riscv.py`, top is `riscv_dut`, no adapter)
- **Idioms:**
  - `enum('NOP', 'OP', ...)` holds the instruction class decoded in ID and carried down the pipeline.
  - Opcodes and funct3 values are module-level int constants.
  - Pipeline records are MyHDL "interfaces" (Bundle objects of Signals).
  - The instruction's fields and immediates are shadow signals: `i(12, 7)`, and `ConcatSignal(*[sign]*20, i(32, 20))` for sign extension.
  - Pipeline registers are a generic `register` block made of one `dff` block per field, with an optional hold.
  - Valid bits and the PC live in one `@always_seq` with sync reset; the payload is reset-less `@always`.
  - The register file is a list of Signals (converted to a Verilog memory).
  - `read_port` and `forward` are reusable `@block`s.
- **Easy:**
  - `if/elif` on constants converts to `case`.
  - `.signed()` gives `$signed` and `>>>`.
  - `modbv` wraps arithmetic.
- **Hard:** there are no records, so per-field copying needs the elaboration-time `dff` trick. A plain helper that returns generators is rejected; it must be a `@block`.
- **Observations:** it has the best critical path of the four (14.2 ns). Signals used only in sub-blocks get port-derived names (`register1_dff9_d`).

### pymtl3 (`designs/riscv/pymtl3/riscv.py`, top is `riscv_dut`, no adapter)
- **Idioms:**
  - `@bitstruct` pipeline records.
  - Constants are typed as `Bits7`/`Bits3` values.
  - One `@update` block per stage concern, and a single `@update_ff` that tests `s.reset` only for the valid bits and PC.
  - The register file is the stdlib `RegisterFile(Bits32, rd_ports=2, const_zero=True)`, connected with `//=`.
  - Whole-struct register transfers (`s.ex <<= s.dec`, `Fetched(s.pc, s.imem_data)`).
- **Easy:** bitstruct assignment, `sext`/`zext`/`concat`, readable generated SV with the Python source embedded.
- **Hard:**
  - The translatable subset has no signed operations, so signed compare flips the sign bits and SRA is `trunc(sext(a,64) >> n, 32)`. That 64-bit shifter likely explains the worst critical path (23.6 ns).
  - There are no `and`/`or`/`not`; `&` binds tighter than `==`, so comparisons need parentheses.
  - Update blocks can't call helpers, so the two read ports and two forwards are written out.
  - An update block named `alu` that wrote `s.alu` broke Verilator, because the block name becomes an SV label.

### rohd (`designs/riscv/rohd/`: `riscv.dart`, `pubspec.yaml`, `pubspec.lock`, `analysis_options.yaml`; top is `riscv_dut`)
- **Idioms:**
  - ROHD's `Pipeline` with stall support: `stalls: [stall, null, null, null]` holds IF/ID.
  - Each signal (pc, `Instr`, valid, rd, imm, rs1/rs2 values, result, rd_data) flows with its instruction. Each stage function reads and rewrites its own copy with `p.get(x)` and peeks at later stages for hazards and forwarding with `p.get(x, n)`.
  - Bubbles and squashes are rewrites of `valid`.
  - The `Instr` `LogicStructure` has field getters, immediates (`immI` … `immJ`) and `isA(Opcode)`.
  - A Dart enhanced `enum Opcode` holds the codes.
  - Decode, ALU and branch logic are `Case` conditionals.
  - The register file is a hand-rolled list of `Logic` with `Const(0)` as x0 (31 flops, unlike the other three), `selectIndex` reads, and a `Sequential` write.
  - The PC is a `flop` with reset.
- **Pinned behavior fit:** it does fit. Pipeline flops have no reset (Pipeline's `reset:` would reset every flop). Instead IF's valid is `~(reset | redirect)`, so the 5-cycle reset flushes the pipeline, which the relaxed spec allows. This is probably why it has the least area (62.7k µm²) and power (8.34 mW).
- **Hard:**
  - Each `p.get()` SSA proxy can be used in only one `Conditional`; reuse throws "...needs to be connected again". The workaround is fresh `p.get` per use (`Instr i() => p.get(instr)`) plus stage-local Logics (a, b, opB, sum, …).
  - There is no accessor for a stage's input, so MEM's rewritten value needs a second signal (`rd_data`, separate from `result`). This keeps MEM forwarding to the ALU result, not load data.
  - Pipeline carries every referenced signal through every stage, which makes the generated SV the largest here (1945 lines). Synthesis removes the dead flops.
  - There are no signed comparisons (sign-flip trick); `>>` is arithmetic.
- **Other:** build is ~3 s (Dart kernel compile). The new lockfile has only rohd's dependencies, no rohd_hcl, generated offline.

### README gotchas added (in each README's existing Use/Gotchas list)
- `toolchains/amaranth/README.md`: comb `Memory` read ports have no transparency, so write-through needs an explicit bypass.
- `toolchains/myhdl/README.md`: generators must come from `@block`s; port-derived names for signals used only in sub-blocks.
- `toolchains/pymtl3/README.md`: no signed operations or `and`/`or`/`not` (with the workarounds); block-name/wire label clash; stdlib `RegisterFile` has no write-through and `const_zero` still needs x0 masked on read.
- `toolchains/rohd/README.md`: Pipeline SSA single use; Pipeline carries all signals and resets all flops; no stage-input accessor; no signed comparisons, `>>` arithmetic.

### Cross-language observations
- Core tokens are close across the four (2530–2693, versus 1754 for SV). Lines vary more: ROHD 172 (dense Dart expressions), MyHDL 250 (one statement per line, decorator boilerplate).
- None needed a workaround for the pinned microarchitecture's hazards. Forwarding, stall and squash map directly onto muxes and valid bits in all four, and only ROHD has a pipeline abstraction.
- ROHD's Pipeline expresses the stall directly, but the cross-stage forwarding and stall paths go against its SSA model.
- Generated code ranges from 367 lines (PyMTL3, readable) to 1945 (ROHD).

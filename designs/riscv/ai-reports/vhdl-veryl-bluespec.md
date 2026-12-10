<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-29, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

All three implementations pass the full `--no-record` flow. RTL sim, gate sim and gate sim with tool-inserted clock gates all PASS: 41 programs, every cycle count matches the corrected list.txt (bench = 6170). I didn't commit or touch git, and didn't write a SQUASH_MSG because you said not to touch git, so a draft commit message is yours to write. The spec and testbench look right to me; the only problem I saw was the off-by-one in list.txt, which you've already fixed.

## Results (build/riscv/<hdl>/result.json; SV reference for comparison)

| | SV ref | VHDL | Veryl | Bluespec |
|---|---|---|---|---|
| Core lines / tokens | 146 / 1754 | 227 / 2241 | 186 / 1682 | 164 / 1802 |
| Total lines / tokens | 156 / 1819 | 244 / 2364 | 199 / 1758 | 186 / 1943 |
| sky130 area (µm²) | 70640 | 67453 | 73717 | 68059 |
| Flops | 1361 | 1352 | 1394 | 1366 |
| iCE40 LUTs | 3145 | 3133 | 3246 | 3171 |
| Critical path (ns) | 19.07 | 19.10 | 19.41 | 16.17 |
| Power (mW) | 9.16 | 9.45 | 9.68 | 9.94 |
| Generated lines | | 1155 | 244 | 510 |
| Names preserved | 100% | 19% | 95% | 27% |

## VHDL (`designs/riscv/vhdl/riscv.vhd`, `adapter.sv`)
- **Idioms:** Gaisler two-process style. All pipeline state is one nested record (`state_t` holding `id_t`, `ex_t`, `mem_t`, `wb_t`), computed in a combinational process as `v := r; ...; rin <= v`, with the synchronous reset also there, and registered by a one-line clocked process. Other idioms:
  - an opcode enum decoded from the 7 opcode bits by `case`;
  - pure functions for `decode`, `alu`, `taken` and `sext`;
  - impure process-local functions for write-through `read_reg` and `forward`;
  - the register file is a separate `array (1 to 31)` signal.
- **Design choice:** there are no valid bits. Bubbles and squashed instructions are no-ops: `instr := NOP` in ID, and `constant BUBBLE : ex_t := decode(NOP)` in EX. `rd` is set to 0 for instructions that write no register, so forwarding, stall and writeback only test `rd /= 0`.
- **Easy:** the stall/flush/advance is one `if redirect / elsif stall / else` block over record variables, and pipeline order reads naturally top to bottom.
- **Hard:** verbosity. Core tokens are the highest of the four (about 28% more than SV), from type conversions (`std_logic_vector`↔`unsigned`, `resize(signed(...))`) and `end function`/`end case` closers.
  - VHDL-2008 has no conditional expressions (`return a when c else b` is VHDL-2019), so I needed a helper to turn a boolean into a word.
  - Overload ambiguity forced typed variables for the store lanes (`std_logic_vector(x & x)` and `shift_left("0001", n)` don't resolve).
- **Output:** GHDL's netlist-style Verilog keeps only 19% of names. GHDL reported the register file as a RAM.
- Smallest area of the four. I added these gotchas to the README.

## Veryl (`designs/riscv/veryl/src/riscv.veryl`, `Veryl.toml`, `adapter.sv`)
- **Idioms:**
  - a typed `enum Opcode: logic<7>` with the real encodings;
  - `struct`s for the pipeline registers, with valid bits and `rd` set to 0 for non-writers;
  - `let` declarations for EX/MEM logic;
  - `case`, `switch` and `if ? :` expressions, `inside` sets, `repeat` replication;
  - functions that read module signals (`read_reg`, `forward`);
  - one `always_ff` with `if_reset` for the pipeline and one for the register file.
  - The file is formatted with `veryl fmt`.
- **Easy:** fewest core tokens of all four, including SV. Expression-oriented `case`/`switch` and `inside` make decode and forwarding compact, and the output is readable SV with source maps.
- **Hard (two gotchas, added to the README):**
  - Expressions compile to SV `?:` chains, so SV typing applies: `if alt ? $signed(a) >>> n : a >> n` would be a logical shift. It needs `($signed(a) >>> n) as 32`, and the parentheses matter because `as` binds tighter than `>>>` (checked in the generated SV).
  - Arrays are 0-based `[N]` only (`[1:31]` is a parse error), so x0's entry exists. Synthesis keeps its 32 never-written flops, which is part of why Veryl's area is the largest.
  - The reset `always_ff` also gives the data fields an enable while in reset, as in the SV reference.

## Bluespec BSV (`designs/riscv/bluespec/Riscv.bsv`, `adapter.sv`)
- **Idioms:**
  - one rule per stage: `doWriteBack`, `doMemory`, `doExecute`, `doDecode`, `doFetch`;
  - pipeline registers are `Reg#(Maybe#(...))`, with `tagged Invalid` as the bubble and `matches`/`&&&` pattern guards;
  - decoded operands are `Maybe#(RIdx) src1/src2/dst` (Invalid = not read, or no destination);
  - an enum with explicit encodings, so the instruction struct is a plain `unpack`;
  - pure functions for decode, ALU and load extraction;
  - `RegFile` from the library (`mkRegFileWCF(1, 31)`);
  - the stall is the rule guard `rule doFetch (!stall)`;
  - memory ports are `always_ready` value methods plus `always_enabled` Action methods writing `BypassWire`s.
- **How the scheduler shaped it:**
  - Registers must be read before they're written in the schedule, so the stage rules can only order in reverse (WB < MEM < EX < ID < IF). bsc derived this order with no conflict warnings, and every rule's predicate is True except WB's valid check and IF's `!stall`.
  - Backward signals have to be wires going from an earlier-scheduled to a later-scheduled rule: `RWire` redirect (EX→ID, IF), `PulseWire` stall (ID→IF), `RWire` wbWrite (WB→EX, ID).
  - EX can forward from MEM by reading the `mem` register directly, but forwarding from WB can't read `wb`, because MEM writes it and must come before EX. In hardware the two paths are the same; in BSV only the WB one needs a wire.
  - With `mkRegFileFull`, bsc reported a conflict (G0010) and made WB more urgent than ID: `sub` must come before `upd`, but write-through needs WB before ID. `mkRegFileWCF` (sub/upd conflict-free) fixes it.
  - I didn't use FIFOs or other latency-insensitive idioms: the pinned microarchitecture needs exact same-cycle stall/squash. No compromise to the microarchitecture was needed.
- **Observations:**
  - It has the shortest critical path (16.2 ns against about 19 ns for the others); I don't know why yet.
  - BSV has no `{n{x}}` replication (confirmed by a parse error).
  - x0 handling was easy because the RegFile range starts at 1.
- **Toolchain change:** `toolchains/bluespec/build.sh` now copies into `gen/` any bsc library Verilog primitives the output instantiates (e.g. `RegFile.v`), looked up generically in `tools/bsc/lib/Verilog`. It's needed for any design using `RegFile`, FIFOs and similar. The ring still builds and passes `--sim-only` for `bluespec`, `@low-power` (its own `ClockGate.v` is still copied) and `@classic`. I added the README notes on the library copying, the RegFileWCF conflict, explicit enum encodings and the missing replication operator.

## Cross-language observations
- **Ranking:** Veryl < SV < BSV < VHDL in tokens; VHDL ≈ BSV < SV < Veryl in area.
- **Register file:** each language's array model showed up directly in flops — VHDL `(1 to 31)`, Veryl forced to 0-based `[32]`, BSV `RegFile(1, 31)`.
- **Write-through:** trivial in the RTL languages (a combinational read of the WB register). In BSV it's the one place the scheduler forced a non-obvious choice: a conflict-free register-file variant plus a wire.
- **Bubbles:** VHDL used NOP insertion with no valid bits; Veryl used struct valid bits; BSV used Maybe tags, the most type-safe. All are cycle-identical.

Files changed:
- `designs/riscv/{vhdl,veryl,bluespec}/` (all new)
- `toolchains/bluespec/build.sh`
- `toolchains/{vhdl,veryl,bluespec}/README.md`

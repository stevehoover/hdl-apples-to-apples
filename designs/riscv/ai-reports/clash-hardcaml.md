<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-29, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

Both HDLs pass the full flow (`--no-record`): RTL sim, gate sim and tool-gated gate sim all PASS. All 41 programs match their cycle counts, with the corrected list.txt (bench_cycles=6170). Neither needs an `adapter.sv`, neither toolchain's build.sh changed, and I touched nothing in git. The full flow was rerun on the final sources.

**Results** (from build/riscv/<hdl>/result.json; SystemVerilog's current result shown for scale)

| | Core tokens (lines) | Total tokens (lines) | sky130 µm² | Cells | Flops | Crit. path (ns) | Power (mW) | iCE40 LUTs | Build (s) | Generated lines | Names kept | Lint warnings |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| clash | 1835 (138) | 2058 (155) | 70274 | 6628 | 1386 | 20.5 | 9.60 | 3242 | 15.6–18.1 | 590 | 39% | 24 |
| hardcaml | 1992 (194) | 2153 (219) | 69611 | 6822 | 1390 | 16.7 | 9.85 | 3234 | 2.0–2.7 | 1186 | 27% | 7 |
| systemverilog | 1754 | 1819 | 70640 | 6335 | 1361 | 19.1 | 9.16 | 3145 | — | — | — | — |

Tool-gated: Clash 59223 µm² / 4.88 mW, Hardcaml 58575 µm² / 5.03 mW.

## Clash (`designs/riscv/clash/Riscv.hs`)

**Idioms used:**
- **Structure:** one pure function per stage (`decode`, `execute`, `memory`, `dmemPort`, plus `readReg`, `forwarded`, `loadUse`, `writeReg`), wired at signal level with one register per stage.
- **Bubbles:** each pipeline register is a `register Nothing` over a `Maybe` record or tuple; `Nothing` is a bubble.
- **Stall and squash:** ID and the PC hold on a stall with `regEn ... (not <$> stall)`. Squashing is `mux ... (pure Nothing)`.
- **Redirect:** a `Maybe Value` target, so the next PC is `fromMaybe <$> pc + 4 <*> redirect`.
- **ADTs:**
  - `Op` (`Alu AluOp Bool | Load Size Bool | Store Size | Branch Cond | Jal | Jalr | Lui | Auipc | Nop`), with enums `AluOp`, `Cond` and `Size`.
  - A MEM `Access` type (`NoAccess | Ld Size Bool | St Size Value`), so store data exists only for stores.
  - `imm` is a shared record field, so EX's adders (`a + imm`, `pc + imm`, `pc + 4`) are shared.
- **Decode:** a `case` on opcode literals; immediates built from `slice`/`++#`/`signExtend`.
- **Forwarding:** `fromMaybe v (from mem <|> from wb)`, where `<|>` gives the MEM-before-WB priority.
- **Load-use stall:** a pattern match, `loadUse (Just Decoded{op = Load{}, rd}) (Just d)`.
- **Register file:** a `delay` (a register without reset) of `Vec 32 Value`, written with `replace` and read with `!!`.
- **Why not one `mealy` over a state record:** it would put the register file under reset (992 reset-gated flops). Separate registers keep it reset-free.

**Easy:**
- Backward connections (redirect, stall, forwarding) are just recursive `where` bindings, with no wire declarations; laziness handles them.
- Pattern matching makes decode, load-use and memory access concise and well typed.

**Awkward:**
- Applicative lifting noise (`<$>`/`<*>`, `unbundle`, `fmap . decode`).
- Bit slicing with type-level indices (`slice d31 d25 i`) is wordy for immediates.
- Record field names share one namespace per module, so MEM and WB use tuples.
- `Clash.Prelude` exports names that collide with natural CPU names.

**Area:**
- The ring's lesson that a `Maybe`'s `x` payload costs area to reset didn't show up at this scale: `register Nothing` came out slightly smaller than SystemVerilog.
- One possible explanation: the SV's `if (reset) valid <= 0; else ...` style makes every payload flop an enable flop (1325 `edfxtp` in SV vs 1088 plus 298 plain flops in Clash). I didn't measure a split valid/payload variant.

**README additions** (toolchains/clash/README.md, Use section):
- `RecordWildCards`/`NamedFieldPuns` aren't among the default extensions, so the design needs a pragma.
- Prelude name clashes (`And`, `Xor`, `forward`, `extend`): use `hiding (And, Xor)` or rename.
- `fromIntegral` from `BitVector` to `Int` triggers the "Dubious primitive integerToInt#" warning; `fromEnum` avoids it.
- Nested `PortProduct ""` flattens `(Signal a, Signal (b, c, d))` into named ports, which is why no adapter is needed.

## Hardcaml (`designs/riscv/hardcaml/riscv.ml`, `dune`, `dune-project`)

**Idioms used:**
- **Stage records:** ppx_hardcaml interfaces for each pipeline register's contents (`Fetched`, `Decoded`, `Executed`, `Written`), wrapped with `With_valid.Wrap.Make`, Hardcaml's option type (`{valid; value}`).
- **Instruction class:** a one-hot `Kind` interface built as data, `Kind.map Kind.opcodes ~f:(fun opcode -> instr.:[6, 0] ==:. opcode)`, and carried into EX.
- **Feedback:** register outputs are declared up front as `wire`/`Of_signal.wires ()` and assigned at the end with `Of_signal.assign`.
- **Reset:** a small `pipe` helper resets only the valid bit, using two `Reg_spec`s as the ring did.
- **ALU and branch:** `mux funct3 [...]` tables indexed by funct3, `log_shift sll/srl/sra` for shifts, `<+`/`>=+` for signed compares.
- **Immediates:** a `mux2 ... @@` chain.
- **Register file:** `multiport_memory 32` with two async read ports and one write port, plus a write-through mux and an x0 mask.
- **Shared trick:** registers an instruction doesn't read or write are zeroed in ID, which simplifies the stall, forwarding and write-enable logic. The Clash version does the same.

**Easy:** whole-record `reg`/`wires`/`assign`; function-table `mux`; width mistakes are elaboration exceptions that point at the source line.

**Harder:**
- Every backward reference needs an explicitly declared wire.
- OCaml variants exist only at elaboration time, so there are no hardware ADTs. `Enum.Make_enums` encodes by declaration order, not by ISA encoding, so I didn't use it; decode is flag-based.
- Passing `X.Of_signal.reg` (which has optional args) into a generic helper needed a locally abstract type and an explicit `?enable` signature.
- A local open of an interface's `Of_signal` shadows `mux2`.

**README additions** (toolchains/hardcaml/README.md, Use section):
- The local-open shadowing gotcha.
- `With_valid.Wrap.Make` needs a named-module argument, and resetting only `valid` needs a helper.
- There is no variable shift operator (use `log_shift`); `mux` with fewer cases repeats the last one.
- `multiport_memory` as the register-file primitive, where an entry that is never written (x0) is undefined unless masked.

## Cross-HDL observations
- Both reached a passing, cycle-exact design on the first simulation once they compiled. Neither language had trouble expressing the fixed pipeline.
- Area and LUTs are within about 1.5% of SystemVerilog for both. Critical path differs more (Hardcaml 16.7 ns, SV 19.1, Clash 20.5), which reflects synthesis structure rather than the language.
- Build times differ by roughly 8x: Clash 15–18 s (dominated by GHC typechecking) vs Hardcaml about 2 s.
- Clash's generated Verilog is about half the size of Hardcaml's (590 vs 1186 lines) and keeps more names (39% vs 27%), but has more lint warnings (24 vs 7).

No spec or testbench problems found.

<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-29, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

All three HDLs are done and pass both RTL sim and gate sim, with 41/41 programs at the expected cycle counts and bench_cycles = 6170. Each one ran a final `bin/compare riscv <hdl> --no-record`, and I made no toolchain `build.sh` changes. No git was touched. I made no edits outside `designs/riscv/{chisel,spinalhdl,dfhdl}/` and the three toolchain READMEs, and the ring is unaffected. I hit the off-by-one cycle counts in list.txt before your fix; after the fix all three pass as is. I found no spec or testbench problems.

## Results (from `build/riscv/<hdl>/result.json`)

| | SV reference | Chisel | SpinalHDL | DFHDL |
|---|---|---|---|---|
| Core tokens / lines | 1754 / 146 | 1902 / 134 | 1583 / 105 | 1882 / 119 |
| Total tokens | 1819 | 2078 | 1782 | 1961 |
| Build (s) | – | 6.8 | 6.9 | 23 |
| Generated lines | – | 248 | 613 | 207 |
| sky130 area (µm²) | 70640 | 69064 | 66998 | 68060 |
| Flops | 1361 | 1392 | 1397 | 1392 |
| iCE40 LUTs | 3145 | 3141 | 3089 | 3123 |
| Critical path (ns) | 19.1 | 16.6 | 13.6 | 15.8 |
| Power (mW) | 9.16 | 9.72 | 9.38 | 9.57 |
| Names preserved | 100% | 57% | 53% | 63% |

- **Extra flops:** Chisel and DFHDL have about 31 more than SV. Their 32-entry register files keep an `x0` word that SV's `regs[1:31]` avoids. SpinalHDL has 5 more again, because it carries the 7-bit opcode Payload into MEM instead of load/store flags.
- **Run-to-run noise:** the SpinalHDL area and critical path moved noticeably (67715→66998 µm², 17.6→13.6 ns) after a change that only removed a memory attribute. Treat small area and timing differences as noise.

## Chisel
- **Idioms:**
  - A `ChiselEnum` opcode (`Opcode.safe` to cast, `isOneOf`, `MuxLookup` keyed by enum values).
  - Pipeline registers as `RegInit(bubble(new X))` over `Valid` bundles. `bubble` is a wire that is `DontCare` except `valid := false.B`, and firtool then resets only the valid bits.
  - Bundle inheritance (`Executed extends Retiring`) lets one `writes(stage, r)` helper check forwarding against both MEM and WB.
  - `Mem(32, UInt(32.W))` for the register file, with an explicit write-through mux. `when` blocks with last-connect express "advance unless stall; redirect overrides".
  - `rd` is set to 0 in decode for instructions that write no register, which makes all the hazard checks simple.
- **Easy:** decode and immediates (`Cat`/`sext`), forwarding (`MuxCase`), stalls and flushes through last-connect. It passed on the first build.
- **Notable:**
  - firtool emits the Mem as a separate `regs_32x32` module.
  - It also puts register-only combinational logic inside `always @(posedge clock)` as `automatic` variables, which hurts readability of the output.

## SpinalHDL
It uses the Pipeline API (`spinal.lib.misc.pipeline`), and that gives the pinned behavior cycle-exactly without fighting it.
- **Structure:** a `StageCtrlPipeline` with five `CtrlLink`s, and `Payload`s (PC, INSTR, OPCODE, RD, IMM, SRC1/2, RESULT…). The builder registers each Payload into every later stage that reads it, so there are no per-stage bundles. That is the main reason it has the smallest core.
- **How the pinned behavior maps onto the API:**
  - Load-use stall is `decode.haltWhen(...)`: ID holds, IF is held back through the StageLink, and a bubble goes to EX.
  - The flush is `decode.throwWhen(redirect)` plus `fetch.terminateWhen(redirect)`.
  - Forwarding is `execute.bypass(SRC1/SRC2)`, so MEM's store data is automatically the forwarded value.
  - MEM's load data is `memory.bypass(RESULT)`, so forwarding from MEM naturally uses `memory.up(RESULT)`, the ALU result rather than the load data.
- **Other idioms:** a `SpinalEnum` with a fixed opcode encoding (`SpinalEnumEncoding`), `op.mux(...)` with tuple keys, `IMasterSlave` bus bundles, and `Mem.readAsync` with explicit write-through.
- **Gotchas (added to the README):**
  - Driving any request on the first stage requires `up.valid := True` there, or elaboration fails with "NO DRIVER ON pipeline_ctrl_0_up_valid".
  - By default SpinalHDL tags async-read Mems `ram_style="distributed"`, which made Yosys `synth_ice40` fail. I set `SpinalConfig(device = Device.NONE)` in `Main`.
  - Each enum signal gets a `*_string` debug register in the output (simulation only), which inflates generated lines to 613.
- **Hard:** only reading the library source to confirm the exact cycle semantics (StageLink's bubble collapsing, how `haltWhen`/`throwWhen` work).

## DFHDL (register-transfer domain)
- **Idioms:**
  - An `Encoded.Manual(7)` opcode enum, and `Struct` case classes for the pipeline payloads.
  - `match` and `if` expressions for decode, ALU, branch and load logic, plus `.sel` and `.repeat`.
  - `UInt(32) X 32 <> VAR.REG` for the register file, written with `regs(wb.rd).din := ...`.
  - A design-body `for` over Scala tuples for the two forwarding operands.
- **Structure:** only the PC and the four valid bits are reset. The struct payloads and the register file are in a `@timing.related(this, includeReset = false)` domain, written from one `RTRegion`, which is the ring's pattern for keeping unreset payloads from becoming enables.
- **Hard — I hit several 0.23.3 bugs, all now in the README:**
  - **Compiler crash** ("Received two different patches for the same member") whenever an `if`/`match` branch is directly a value defined by another `if`/`match` expression, e.g. `case _ => imm` or `if (jump) link else alu`. Using `.sel` avoids it.
  - **Silent miscompile:** a Scala function value called in two branches of one `match` produces SV that assigns from an undeclared name. I don't use that pattern in the design.
  - A `def` over DFHDL values must return `<> DFRET`, and then every call becomes a module instance. So helpers are Scala lambdas, which are safe outside conditionals.
  - A struct register initialized with bubbles, to reset only `valid`, loses its reset entirely. So the valid bits are separate registers rather than struct fields.
  - An `if` expression used as a named argument fails to compile; `.sel` works.
  - `d"7'h03"` is rejected for enum values; plain Int literals work.
- **Notable:** the generated SV is the most readable of the three: one `always_comb`, one `always_ff` per domain, packed struct typedefs, enum typedefs, and Scala names kept. The build is the slowest, at about 23 s.

## For the cross-HDL analysis
- None of the three needed to deviate from the pinned microarchitecture.
- SpinalHDL's Pipeline API is the only one of these with built-in pipeline constructs (halt, throw, bypass, auto-registered payloads), and it gave the smallest core.
- Chisel and DFHDL write explicit per-stage registers, like the SV reference.
- Resetting only the valid bits was easy in Chisel (DontCare in the reset value) and SpinalHDL (StageLink does it automatically), but needed a separate no-reset domain in DFHDL.

Files are in /home/steve/repos/hdl-apples-to-apples:
- designs/riscv/chisel/Riscv.scala
- designs/riscv/chisel/adapter.sv
- designs/riscv/spinalhdl/Riscv.scala
- designs/riscv/spinalhdl/adapter.sv
- designs/riscv/dfhdl/Riscv.scala
- designs/riscv/dfhdl/adapter.sv
- toolchains/chisel/README.md
- toolchains/spinalhdl/README.md
- toolchains/dfhdl/README.md

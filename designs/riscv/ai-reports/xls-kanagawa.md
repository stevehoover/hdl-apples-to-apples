<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-29, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

Both HDLs are done. Sim and gate sim (plain and tool-gated) pass for both, every program hits the expected cycle count (bench 6170), and both ran on the corrected list.txt. I made no git changes. Neither language can produce the pinned pipeline with its own compiler scheduling, so both use the "explicit pipeline registers, one cycle per call" route. The comparisons below are against SystemVerilog's current result.json.

**Files**
- `/home/steve/repos/hdl-apples-to-apples/designs/riscv/xls/` (`riscv.x`, `adapter.sv`, `codegen.flags`)
- `/home/steve/repos/hdl-apples-to-apples/designs/riscv/kanagawa/` (`riscv.k`, `adapter.sv`)
- Notes added to `toolchains/xls/README.md` (Use section) and `toolchains/kanagawa/README.md` (new "The riscv pipeline" subsection).
- No build.sh changes, so I didn't rebuild the ring. Your build/riscv/xls/result.json is the full-flow one (I restored it after a later sim-only run overwrote it).

## XLS (DSLX)
- **Status:** Sim PASS, gate sim PASS (also tool-gated), bench 6170 cycles.
- **Tokens:** core 2149, total 2253 (SystemVerilog: 1754 / 1819).
- **Results vs. SystemVerilog:**
  - sky130 area 76616 µm², +8%.
  - 1390 flops (SystemVerilog 1361).
  - Critical path 23.3 ns vs 19.1.
  - Power 9.72 mW vs 9.16; tool-gated 9.62 vs 4.48.
  - iCE40 4814 LUTs vs 3145.
  - 600 generated lines; build 0.26 s.
- **Idioms:**
  - One impl-style proc whose state is the PC, structs `Fetched`/`Decoded`/`Executed`/`Retired`, and `regs: u32[32]`.
  - Each stage is a pure function (`decode`, `execute` returning `(Executed, redirect, target)`, `store`, `load`).
  - Enums for the opcode, ALU op and branch op; `match` with `|` patterns; slices and `++` for immediates; `signex`.
  - Bubbles and squashes are NOPs (`addi x0,x0,0`), with `BUBBLE` a const that is a decoded NOP, so the structs need no valid bits. Registers an instruction doesn't use are set to 0.
  - Write-through falls out of ordering: `update(regs, wb.rd, ...)` comes before decode reads `regs`.
  - Memories are request/response channels (imem address out and word in; a `DmemReq{addr, wstrb, wdata}` struct out and rdata in), with vld/rdy tied in the adapter.
- **Can XLS's own pipelining produce the pinned microarchitecture? No.** I wrote an ISA-level proc (one instruction per activation, PC and registers as state) and scheduled it:
  - It needs at least 3 stages, and full throughput is infeasible ("cannot achieve full throughput").
  - With `--pipeline_stages=5 --worst_case_throughput=5` the results are correct, but bench takes 18107 cycles (2.9× the pinned count); 13581 with throughput 3.
  - XLS limits throughput on state feedback. It has no forwarding, hazard stall or speculation to opt into.
- **Hard parts (each is in the README):**
  - A receive token-ordered after a send must go in a later stage. So a request/response to a combinational memory can't share one stage, and a cycle later the memory answers a different request (loads broke at 3 stages). The fix was to receive on `join()`, leaving request and response unordered.
  - All state is reset, including the register file, and you can't opt out: without `--reset`, codegen fails with an INTERNAL error. Because reset takes priority over load enables, Yosys mapped none of the 1390 flops to enable flops (SystemVerilog: 1325). It inserted only 6 clock gates (SystemVerilog: 36), which is why tool-gated power is about 2×.
  - `zero!<S>()` fails on a struct containing an enum that has no zero member.
  - `update(read(self.regs), …)` can't infer its parametrics; bind the read to a `let` first.
  - `let _ = send(…)` is rejected because warnings are errors.
- **Easy parts:** decode with enums and `match`, forwarding as a pure function, and a functional state update for the register file.

## Kanagawa
- **Status:** Sim PASS, gate sim PASS (also tool-gated), bench 6170 cycles.
- **Tokens:** core 2200, total 2277.
- **Results vs. SystemVerilog:**
  - sky130 area 79296 µm², +12%; tool-gated 69413.
  - 1401 flops (1022 of them enable flops).
  - Critical path 20.9 ns vs 19.1.
  - Power 9.96 mW; tool-gated 5.44 (35 clock gates).
  - iCE40 4232 LUTs.
  - 6228 generated lines, runtime included; build 3.1 s.
- **Idioms:**
  - The ring's approach: `[[latency(0)]] void tick(bool reset)` computes one cycle and the adapter calls it every cycle. Kanagawa's own `rst` is tied low, as on the ring, and that held up in gate sim.
  - Pipeline registers are `optional<struct>` members; the register file is a `uint32[32]` member with no initializer, so it isn't reset.
  - Decoding uses RISC-V format structs (`RType`…`JType`) in a `union Instr`, `cast<Instr>`, `concat` for immediates, `mux(format, …)`, and enums with `switch`.
  - A taken branch or jump's target is returned as `optional<uint32>`.
  - Write-through comes from sequential last-write semantics: WB writes `_regs` before ID reads it. The other pipeline registers are snapshotted into locals first.
- **Memories:** `[[latency(0)]]` callbacks work inside a `[[latency(0)]]` method. They map almost 1:1 onto the spec's ports, so the adapter is pure wiring and much cleaner than the ring's packed-struct adapter.
- **Can the compiler's own scheduling do it? No.**
  - It doesn't synthesize forwarding, stalls or speculative fetch between threads. Loop back-edges cost cycles and `atomic do` can't call callbacks; both are from the ring findings and I didn't re-test them here.
  - The stdlib's `processor.risc_v` core is a different microarchitecture (branch target buffer; on one hart, 4-cycle mispredicts and 2-cycle loads; more harts interleaved to hide hazards), and it keeps its memories inside.
- **Hard parts (each is in the README):**
  - A miscompile in 1.4.0: in a template, `return cast<int<N>>(x);` into a wider return type zero-extends instead of sign-extending. Going through a typed local, an explicit `cast<int32>`, or non-template code works. It showed up as the TOHOST store going to `0x00000ff0`.
  - Width growth reaches template arguments: `make_optional(c, a + b)` gives `optional<uint33>`, which won't convert to `optional<uint32>`. Write `make_optional<uint32>(…)`.
- **Decision for you:** the stdlib's `processor.risc_v.isa` (format structs, the `Instr` union, `decode_format`) would replace much of the decoder. I wrote my own so the decoders stay comparable across languages; importing it would be "fluent stdlib use" but would shrink the core token count well below the others. Say if you'd rather it be used.

## Cross-HDL observations
- Both HLS languages end up as RTL in their own syntax for a cycle-exact pipeline with feedback. Their schedulers pipeline one activation or thread, and treat state feedback as a throughput limit, not something to forward.
- Both get write-through for free from ordering: functional `update` before the read in XLS, sequential last-write semantics in Kanagawa.
- Cost of the HLS wrapper compared with SystemVerilog:
  - **XLS:** forced reset of all state, about 2× tool-gated power and a 22% longer critical path.
  - **Kanagawa:** a 40× larger output (6228 generated lines) and +12% area, but working enable flops and clock gating.
- Core tokens: SystemVerilog 1754, XLS 2149, Kanagawa 2200. DSLX's typed literals (`u5:0`) and Kanagawa's explicit casts add bulk.

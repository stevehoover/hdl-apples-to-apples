# The rest — all classification E (registers placed by hand); notes on library helpers

From docs/library sources (as installed under tools/) and the repo's implementations; no experiments (nothing
suggested language support). Under the criterion, moving a computation to another cycle in any of these means
moving it across hand-written registers: the designer re-registers its inputs/outputs and re-aligns every
consumer (other paths' delays, valid bits) by hand, and nothing checks the alignment; feedback (a register read
in one stage, written in another) must be re-derived by hand. Synthesis-tool retiming (e.g. Vivado `-retiming`,
yosys `abc -dff`) moves registers while preserving cycle behavior, but it is not designer-directed per statement
and not part of any of these languages.

| language (version) | language-level | library-level helpers (all fixed, hand-chosen latency or LI plumbing) | class |
|---|---|---|---|
| Chisel 7.17.0 | `Reg`/`RegNext`/`RegEnable`; no stage concept, no retiming | `chisel3.util`: `ShiftRegister(in, n)`, `ShiftRegisters`, `Pipe(valid, bits, latency)` (valid+payload delay line), `Queue`/`Decoupled` (ready/valid, LI) | E |
| Amaranth 0.5.10 | `m.d.sync` / `m.d.comb` domains | `amaranth.lib.stream` (valid/ready signatures), `lib.fifo`; no delay/pipeline helper | E |
| Bluespec (bsc 2026.07.1) | guarded atomic rules; bsc schedules rules within a cycle (ordering, conflicts), not across cycles | FIFOs (`mkFIFO`, `mkPipelineFIFO`, `mkLFIFO`, `mkBypassFIFO`, `mkSizedFIFOF`), `Connectable`, `StmtFSM` | E (LI-capable) |
| Hardcaml v0.17.1 | `reg`, `Always` | `Signal.pipeline spec ~n` / `Always.pipeline ~depth` (shift registers) | E |
| MyHDL 0.11.52 | `@always_seq` / `@always_comb` | none | E |
| PyMTL3 3.1.17 | `@update_ff` / `@update` | `stdlib.basic_rtl` registers (`RegEn`...), `stdlib.queues`, `stdlib.stream` valid/ready ifcs (LI); `stdlib.delays.DelayPipeCL` (cycle-level models only) | E |
| Veryl 0.22.1 | `always_ff` / `always_comb` | std `delay #(DELAY, TYPE)` (a shift register), `fifo` | E |
| VHDL (GHDL 7.0.0-dev) | clocked processes | none standard | E |
| SystemVerilog (IEEE 1800-2017) | `always_ff`; no stage concept | none standard | E |

**Bluespec's rule-based pipelines.** A rule per stage communicating through FIFOs with guarded `enq`/`deq` is
latency-insensitive: adding a stage (a new rule + FIFO) or deepening a FIFO preserves the transactional behavior
seen by guarded consumers. But moving a computation from one rule to another means changing what flows between
them (the FIFO/register payload type, i.e. an interface edit) and where its operands come from; a register read
in a rule sees the start-of-cycle value, so moving a read or write of state between rules changes behavior unless
the designer re-derives the forwarding/bypass (the repo's RISC-V schedules its stage rules in reverse order and
passes WB/EX/ID signals back through wires, designs/riscv/bluespec/Riscv.bsv:1-4). The compiler checks scoping and
types (an operand not available in the new rule is an error) and rule conflicts, not cycle alignment. So: E, with
LI available by idiom (as are Chisel `Decoupled`/`Queue`, Amaranth `lib.stream`, PyMTL3 `stream`), which keeps a
system's transactional behavior under added latency, not its cycle-for-cycle behavior.

**Repo evidence of hand alignment.** Hardcaml IDCT (designs/jpeg-idct2d/hardcaml/idct_1d.ml:61-64): the products
are `pipeline spec ~n:2`, and the designer delays their companions by matching counts, `idx2 = pipeline ~n:3`,
`valid3 = pipeline ~n:4`; Chisel DQT (designs/jpeg-decoder/chisel/JpegDqt.scala:41-51): `valid1 = RegNext(...)`,
`coeff1 = RegEnable(...)`, `eob = ShiftRegisters(in.eob, 2, ...)  // Per stage.`. Moving any of those computations
a cycle means editing each matching delay; a miscount simulates without error. Amaranth, MyHDL, PyMTL3, Veryl,
VHDL and SystemVerilog RISC-V pipelines name pipeline registers per stage and assign them in clocked blocks
(e.g. designs/riscv/amaranth/riscv.py:66, 235-240; designs/riscv/veryl/src/riscv.veryl:176-219).

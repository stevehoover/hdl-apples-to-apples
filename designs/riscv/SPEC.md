# RISC-V: specification

A classic five-stage pipelined RV32I processor (fetch, decode, execute, memory, writeback), with full forwarding, a
load-use stall and branches resolved in execute: the textbook pipeline (Patterson and Hennessy), and the design most
often used to demonstrate an HDL on something real. Its microarchitecture is pinned so that every implementation
runs each program in the same number of cycles; the testbench checks results with the official `riscv-tests`
suite and checks cycle counts against the spec.

## Instruction set

RV32I's 37 computational, control-transfer, load and store instructions (LUI, AUIPC, JAL, JALR, BEQ, BNE, BLT, BGE,
BLTU, BGEU, LB, LH, LW, LBU, LHU, SB, SH, SW, ADDI, SLTI, SLTIU, XORI, ORI, ANDI, SLLI, SRLI, SRAI, ADD, SUB, SLL, SLT,
SLTU, XOR, SRL, SRA, OR, AND), with their RISC-V semantics. FENCE executes as a no-op. Behavior is unspecified for
other encodings (ECALL, EBREAK, CSR instructions, illegal instructions), misaligned loads and stores, and jumps or
branches to targets that aren't 4-byte aligned. There are no exceptions, interrupts or CSRs.

## Microarchitecture

Five stages, one instruction per stage per cycle at most:

1. **IF**: fetch from `imem` at the PC.
2. **ID**: decode; read the register file. The register file is written in WB and read in ID in the same cycle,
   and ID sees the value being written (write-through).
3. **EX**: ALU operation; branch comparison; jump and branch targets; load/store address.
4. **MEM**: access `dmem`.
5. **WB**: write the destination register (writes to `x0` are discarded; `x0` reads as 0).

Hazards:

- **Forwarding.** EX's source operands come from, in priority order: the instruction in MEM (its ALU result or
  link address; not a load's data, see the stall), the instruction in WB (any result, including load data), else
  the value read in ID. A source is forwarded only from an instruction that writes a nonzero `rd` equal to it.
  Store data (`rs2`) and branch operands are forwarded like any operand.
- **Load-use stall.** If the instruction in EX is a load whose `rd` is nonzero and the instruction in ID reads that
  register, ID and IF hold for one cycle and a bubble enters EX. An instruction reads `rs1` if it is a register-
  register, immediate (including loads and JALR), store or branch instruction, and `rs2` if it is a register-
  register, store or branch instruction (LUI, AUIPC, JAL and FENCE read no registers).
- **Control.** Instructions are fetched sequentially (predict not taken). A taken branch, JAL or JALR redirects
  fetch when it is in EX: the next fetch is from its target, and the two younger instructions (in IF and ID) are
  squashed (they write no register or memory). Each taken control transfer costs two cycles.

`reset` is synchronous, active high, and held for at least 5 cycles (the pipeline's depth). After reset the
pipeline is empty and the PC is 0: the first cycle after reset fetches from address 0. Outputs during reset cycles
are unspecified (the testbench ignores them, including stores), and so is whether instructions in flight when
reset is asserted complete. The register file isn't reset: its contents are unspecified until written.

So a program's cycle count is determined by its instruction trace: one cycle per instruction, one per load-use
stall and two per taken control transfer, plus the pipeline's fill.

## Interface

The instruction and data memories are in the testbench (16 KiB each, at address 0, both loaded with the program
image), so they read combinationally: `imem_data` is the word at `imem_addr` in the same cycle, and `dmem_rdata` is
the aligned word containing `dmem_addr` in the same cycle. Stores write at the end of the cycle the store is in MEM:
`dmem_wstrb` selects the byte lanes written and `dmem_wdata` carries the data in those lanes (others don't care).
`dmem_wstrb` is 0 when MEM holds no store (including bubbles and squashed instructions); `dmem_addr` and
`dmem_wdata` are otherwise don't-care. Addresses are byte addresses.

```systemverilog
module riscv_dut (
   input  logic        clk, reset,
   output logic [31:0] imem_addr,   // The PC of the instruction in IF.
   input  logic [31:0] imem_data,
   output logic [31:0] dmem_addr,   // From the instruction in MEM.
   output logic [3:0]  dmem_wstrb,
   output logic [31:0] dmem_wdata,
   input  logic [31:0] dmem_rdata
);
```

Implementations deliver this module; their native component may use the language's natural interface
(memory-port bundles or records, other clock/reset names and polarities), as for the ring.

## Test programs

`tb/programs/` holds the program images, built by `programs/build.sh` (committed, so the flow doesn't need a
RISC-V compiler) and listed in `tb/programs/list.txt` with each program's expected cycle count:

- The `riscv-tests` rv32ui suite (except `fence_i` and `ma_data`), with a minimal environment
  (`programs/riscv_test.h`) that reports through a store to `TOHOST` (address `0xFFFF_FFF0`, outside memory): 1 for
  pass, `(test << 1) | 1` for failure. The suite checks every instruction, including results forwarded from each
  distance and through stalls.
- `bench`, a small C program (`programs/bench.c`: sorting, a CRC, halfword arithmetic) that checks its own result.
  It runs last, and is the workload for cycle counts and power.

The testbench runs each program from reset until it stores to `TOHOST`, and passes if every program reports
success in its expected number of cycles. The expected counts came from the SystemVerilog implementation and agree
with the independently written TL-Verilog one.

## Implementation guidance

- Write the design as a fluent user of the language would, using its idioms (its pipeline, register-file, decode
  and record/enum constructs), not as a transliteration of another implementation.
- Mark the core (`BEGIN-CORE`/`END-CORE`: here, everything but the interface declaration and its wiring) and the
  component (`BEGIN-COMPONENT`/`END-COMPONENT`), following `../../METRICS.md` ("Code tiers", "Core regions").

## Variants

As for the ring (`../ring/SPEC.md` "Variants"). `tl-verilog@low-power` is the base code compiled with SandPiper's
clock gating, which gates each stage's flip-flops for bubbles and squashed instructions, and each register-file
register except when written.

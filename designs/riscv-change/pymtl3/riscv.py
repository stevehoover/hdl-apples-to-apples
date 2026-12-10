# The five-stage RISC-V pipeline (../SPEC.md) in PyMTL3: RV32I with its register count a parameter (RV32E: 16), Zba
# and Zbb, forwarding from WB only, branches resolved in MEM and data-memory wait states.
import os
import sys

from pymtl3.passes.backends.verilog import VerilogTranslationPass

# BEGIN-COMPONENT
from pymtl3 import (Bits1, Bits3, Bits4, Bits5, Bits6, Bits7, Bits8, Bits12, Bits32, Component, InPort, OutPort, Wire,
                    bitstruct, clog2, concat, mk_bits, reduce_or, sext, trunc, update, update_ff, zext)
from pymtl3.stdlib.basic_rtl import RegisterFile

# BEGIN-CORE
LOAD, OP_IMM, AUIPC, STORE, OP, LUI, BRANCH, JALR, JAL = (Bits7(x) for x in (
    0b0000011, 0b0010011, 0b0010111, 0b0100011, 0b0110011, 0b0110111, 0b1100011, 0b1100111, 0b1101111))
ADD, SLL, SLT, SLTU, XOR, SR, OR, AND = (Bits3(x) for x in range(8))  # funct3 of OP/OP-IMM
BEQ, BNE, BLT, BGE, BLTU = (Bits3(x) for x in (0, 1, 4, 5, 6))  # funct3 of BRANCH (else BGEU)
B, H, BU, HU = (Bits3(x) for x in (0, 1, 4, 5))  # funct3 of LOAD/STORE (else W)
# funct7 of OP and of OP-IMM's shifts (else 0): BASE's ops, ALT's (SUB, SRA, ANDN, ORN, XNOR), and Zba/Zbb groups.
# ROT is ROL/ROR/RORI, and under OP-IMM's SLL the unary ops (by rs2: CLZ, CTZ, CPOP, SEXT_B, SEXT_H).
BASE, ALT, SH_ADD, MIN_MAX, ZEXT_H, ROT, ORC_B, REV8 = (Bits7(x) for x in (
    0b0000000, 0b0100000, 0b0010000, 0b0000101, 0b0000100, 0b0110000, 0b0010100, 0b0110100))
CLZ, CTZ, CPOP, SEXT_B, SEXT_H = (Bits5(x) for x in (0, 1, 2, 4, 5))
SIGN = Bits32(0x80000000)  # (Bits are unsigned: a signed comparison flips the sign bits.)


# Pipeline registers, named for the stage they feed (their valid bits are separate). rd is 0 for instructions that
# write no register.
@bitstruct
class Fetched:
    pc: Bits32
    instr: Bits32


def pipeline_records(Reg):  # Those holding register indices, of type Reg.
    @bitstruct
    class Decoded:
        pc: Bits32
        opcode: Bits7
        funct3: Bits3
        funct7: Bits7
        rd: Reg
        rs1: Reg
        rs2: Reg
        rs1_val: Bits32
        rs2_val: Bits32
        imm: Bits32

    @bitstruct
    class Executed:
        load: Bits1
        store: Bits1
        funct3: Bits3
        rd: Reg
        result: Bits32  # The ALU result, link address or load/store address.
        store_data: Bits32
        redirect: Bits1  # A taken branch or jump, to target.
        target: Bits32

    @bitstruct
    class Retiring:
        rd: Reg
        result: Bits32

    return Decoded, Executed, Retiring
# END-CORE


class RiscV(Component):
    def construct(s, nregs=32):
        s.imem_addr = OutPort(Bits32)
        s.imem_data = InPort(Bits32)
        s.dmem_addr = OutPort(Bits32)
        s.dmem_wstrb = OutPort(Bits4)
        s.dmem_wdata = OutPort(Bits32)
        s.dmem_rdata = InPort(Bits32)
        s.dmem_ready = InPort()

        # BEGIN-CORE
        r = clog2(nregs)  # Register index width (instruction fields are narrowed to it).
        Decoded, Executed, Retiring = pipeline_records(mk_bits(r))
        s.pc = Wire(Bits32)
        s.id_valid, s.ex_valid, s.mem_valid, s.wb_valid = (Wire() for _ in range(4))
        s.id, s.dec, s.ex = Wire(Fetched), Wire(Decoded), Wire(Decoded)
        s.exe, s.mem = Wire(Executed), Wire(Executed)
        s.ret, s.wb = Wire(Retiring), Wire(Retiring)
        s.regs = RegisterFile(Bits32, nregs=nregs, rd_ports=2, const_zero=True)
        s.stall, s.redirect, s.hold = Wire(), Wire(), Wire()

        # IF
        # END-CORE
        s.imem_addr //= s.pc

        # BEGIN-CORE
        # ID
        s.reads_rs1, s.reads_rs2 = Wire(), Wire()
        s.regs.raddr[0] //= s.dec.rs1
        s.regs.raddr[1] //= s.dec.rs2

        @update
        def decode():
            inst = s.id.instr
            s.dec.pc @= s.id.pc
            s.dec.opcode @= inst[0:7]
            s.dec.funct3 @= inst[12:15]
            s.dec.rs1 @= inst[15:15 + r]
            s.dec.rs2 @= inst[20:20 + r]
            s.dec.rd @= inst[7:7 + r]
            s.dec.imm @= sext(inst[20:32], 32)
            s.dec.funct7 @= BASE
            s.reads_rs1 @= 1
            s.reads_rs2 @= 0
            if s.dec.opcode == OP:
                s.dec.funct7 @= inst[25:32]
                s.reads_rs2 @= 1
            elif s.dec.opcode == OP_IMM:
                if (s.dec.funct3 == SLL) | (s.dec.funct3 == SR):
                    s.dec.funct7 @= inst[25:32]
            elif s.dec.opcode == STORE:
                s.dec.rd @= 0
                s.dec.imm @= sext(concat(inst[25:32], inst[7:12]), 32)
                s.reads_rs2 @= 1
            elif s.dec.opcode == BRANCH:
                s.dec.rd @= 0
                s.dec.imm @= sext(concat(inst[31], inst[7], inst[25:31], inst[8:12], Bits1(0)), 32)
                s.reads_rs2 @= 1
            elif (s.dec.opcode == LUI) | (s.dec.opcode == AUIPC):
                s.dec.imm @= concat(inst[12:32], Bits12(0))
                s.reads_rs1 @= 0
            elif s.dec.opcode == JAL:
                s.dec.imm @= sext(concat(inst[31], inst[12:20], inst[20], inst[21:31], Bits1(0)), 32)
                s.reads_rs1 @= 0
            elif (s.dec.opcode != LOAD) & (s.dec.opcode != JALR):  # FENCE
                s.dec.rd @= 0
                s.reads_rs1 @= 0

        @update
        def read_regs():  # Written through by WB.
            if s.dec.rs1 == 0:
                s.dec.rs1_val @= 0
            elif s.wb_valid & (s.wb.rd == s.dec.rs1):
                s.dec.rs1_val @= s.wb.result
            else:
                s.dec.rs1_val @= s.regs.rdata[0]
            if s.dec.rs2 == 0:
                s.dec.rs2_val @= 0
            elif s.wb_valid & (s.wb.rd == s.dec.rs2):
                s.dec.rs2_val @= s.wb.result
            else:
                s.dec.rs2_val @= s.regs.rdata[1]

        @update
        def hazard():  # A dependency on the instruction in EX (whose result isn't forwarded from MEM).
            s.stall @= (s.id_valid & s.ex_valid & (s.ex.rd != 0) &
                        (s.reads_rs1 & (s.dec.rs1 == s.ex.rd) | s.reads_rs2 & (s.dec.rs2 == s.ex.rd)))

        # EX
        s.a, s.b, s.op_b, s.alu, s.taken = Wire(Bits32), Wire(Bits32), Wire(Bits32), Wire(Bits32), Wire()
        s.clz, s.ctz, s.cpop = Wire(Bits6), Wire(Bits6), Wire(Bits6)

        @update
        def forward():  # From the instruction in WB, else the value read in ID.
            if (s.ex.rs1 != 0) & s.wb_valid & (s.wb.rd == s.ex.rs1):
                s.a @= s.wb.result
            else:
                s.a @= s.ex.rs1_val
            if (s.ex.rs2 != 0) & s.wb_valid & (s.wb.rd == s.ex.rs2):
                s.b @= s.wb.result
            else:
                s.b @= s.ex.rs2_val

        @update
        def count():  # Of rs1's bits.
            s.clz @= 32
            s.ctz @= 32
            s.cpop @= 0
            for i in range(32):
                if s.a[i]:
                    s.clz @= Bits6(31 - i)
                if s.a[31 - i]:
                    s.ctz @= Bits6(31 - i)
                s.cpop @= s.cpop + zext(s.a[i], 6)

        @update
        def arithmetic():
            s.op_b @= s.b if s.ex.opcode == OP else s.ex.imm
            shamt = zext(s.op_b[0:5], 32)
            alt = s.ex.funct7 == ALT
            if s.ex.funct7 == SH_ADD:
                s.alu @= (s.a << zext(s.ex.funct3[1:3], 32)) + s.op_b
            elif s.ex.funct7 == MIN_MAX:  # funct3: MIN, MINU, MAX, MAXU.
                less = s.a < s.op_b if s.ex.funct3[0] else (s.a ^ SIGN) < (s.op_b ^ SIGN)
                s.alu @= s.op_b if less == s.ex.funct3[1] else s.a
            elif s.ex.funct7 == ZEXT_H:
                s.alu @= zext(s.a[0:16], 32)
            elif s.ex.funct7 == ORC_B:
                for i in range(0, 32, 8):
                    s.alu[i:i + 8] @= Bits8(0xff) if reduce_or(s.a[i:i + 8]) else Bits8(0)
            elif s.ex.funct7 == REV8:
                s.alu @= concat(s.a[0:8], s.a[8:16], s.a[16:24], s.a[24:32])
            elif (s.ex.funct7 == ROT) & (s.ex.funct3 == SR):
                s.alu @= (s.a >> shamt) | (s.a << (32 - shamt))
            elif (s.ex.funct7 == ROT) & (s.ex.opcode == OP):
                s.alu @= (s.a << shamt) | (s.a >> (32 - shamt))
            elif s.ex.funct7 == ROT:
                if s.op_b[0:5] == CLZ:
                    s.alu @= zext(s.clz, 32)
                elif s.op_b[0:5] == CTZ:
                    s.alu @= zext(s.ctz, 32)
                elif s.op_b[0:5] == CPOP:
                    s.alu @= zext(s.cpop, 32)
                elif s.op_b[0:5] == SEXT_B:
                    s.alu @= sext(s.a[0:8], 32)
                else:
                    s.alu @= sext(s.a[0:16], 32)
            elif s.ex.funct3 == ADD:
                s.alu @= s.a - s.op_b if alt else s.a + s.op_b
            elif s.ex.funct3 == SLL:
                s.alu @= s.a << shamt
            elif s.ex.funct3 == SLT:
                s.alu @= zext((s.a ^ SIGN) < (s.op_b ^ SIGN), 32)
            elif s.ex.funct3 == SLTU:
                s.alu @= zext(s.a < s.op_b, 32)
            elif s.ex.funct3 == XOR:
                s.alu @= s.a ^ ~s.op_b if alt else s.a ^ s.op_b
            elif s.ex.funct3 == SR:
                s.alu @= trunc(sext(s.a, 64) >> zext(shamt, 64), 32) if alt else s.a >> shamt
            elif s.ex.funct3 == OR:
                s.alu @= s.a | ~s.op_b if alt else s.a | s.op_b
            else:
                s.alu @= s.a & ~s.op_b if alt else s.a & s.op_b

        @update
        def branch():
            if s.ex.funct3 == BEQ:
                s.taken @= s.a == s.b
            elif s.ex.funct3 == BNE:
                s.taken @= s.a != s.b
            elif s.ex.funct3 == BLT:
                s.taken @= (s.a ^ SIGN) < (s.b ^ SIGN)
            elif s.ex.funct3 == BGE:
                s.taken @= (s.a ^ SIGN) >= (s.b ^ SIGN)
            elif s.ex.funct3 == BLTU:
                s.taken @= s.a < s.b
            else:
                s.taken @= s.a >= s.b
            s.exe.redirect @= (s.ex.opcode == JAL) | (s.ex.opcode == JALR) | (s.ex.opcode == BRANCH) & s.taken
            if s.ex.opcode == JALR:
                s.exe.target @= (s.a + s.ex.imm) & ~Bits32(1)
            else:
                s.exe.target @= s.ex.pc + s.ex.imm

        @update
        def result():
            s.exe.load @= s.ex.opcode == LOAD
            s.exe.store @= s.ex.opcode == STORE
            s.exe.funct3 @= s.ex.funct3
            s.exe.rd @= s.ex.rd
            s.exe.store_data @= s.b
            if (s.ex.opcode == LOAD) | (s.ex.opcode == STORE):
                s.exe.result @= s.a + s.ex.imm
            elif (s.ex.opcode == JAL) | (s.ex.opcode == JALR):
                s.exe.result @= s.ex.pc + 4
            elif s.ex.opcode == LUI:
                s.exe.result @= s.ex.imm
            elif s.ex.opcode == AUIPC:
                s.exe.result @= s.ex.pc + s.ex.imm
            else:
                s.exe.result @= s.alu

        # MEM
        s.redirect //= lambda: s.mem_valid & s.mem.redirect
        s.hold //= lambda: s.mem_valid & (s.mem.load | s.mem.store) & ~s.dmem_ready  # Holds the whole pipeline.

        @update
        def access():
            offset = s.mem.result[0:2]
            word = s.dmem_rdata >> zext(concat(offset, Bits3(0)), 32)
            data = s.mem.store_data
            s.ret.rd @= s.mem.rd
            if ~s.mem.load:
                s.ret.result @= s.mem.result
            elif s.mem.funct3 == B:
                s.ret.result @= sext(word[0:8], 32)
            elif s.mem.funct3 == H:
                s.ret.result @= sext(word[0:16], 32)
            elif s.mem.funct3 == BU:
                s.ret.result @= zext(word[0:8], 32)
            elif s.mem.funct3 == HU:
                s.ret.result @= zext(word[0:16], 32)
            else:
                s.ret.result @= word
            s.dmem_wstrb @= 0
            if s.mem.funct3 == B:
                s.dmem_wdata @= concat(data[0:8], data[0:8], data[0:8], data[0:8])
                if s.mem_valid & s.mem.store:
                    s.dmem_wstrb @= Bits4(0b0001) << zext(offset, 4)
            elif s.mem.funct3 == H:
                s.dmem_wdata @= concat(data[0:16], data[0:16])
                if s.mem_valid & s.mem.store:
                    s.dmem_wstrb @= Bits4(0b0011) << zext(offset, 4)
            else:
                s.dmem_wdata @= data
                if s.mem_valid & s.mem.store:
                    s.dmem_wstrb @= 0b1111
        # END-CORE
        s.dmem_addr //= s.mem.result

        # BEGIN-CORE
        # WB
        s.regs.waddr[0] //= s.wb.rd
        s.regs.wdata[0] //= s.wb.result
        s.regs.wen[0] //= s.wb_valid

        # Pipeline registers.
        @update_ff
        def pipeline():
            if s.reset:
                s.pc <<= 0
                s.id_valid <<= 0
                s.ex_valid <<= 0
                s.mem_valid <<= 0
                s.wb_valid <<= 0
            elif ~s.hold:
                if s.redirect:
                    s.pc <<= s.mem.target
                    s.id_valid <<= 0
                elif ~s.stall:
                    s.pc <<= s.pc + 4
                    s.id_valid <<= 1
                s.ex_valid <<= s.id_valid & ~s.stall & ~s.redirect
                s.mem_valid <<= s.ex_valid & ~s.redirect
                s.wb_valid <<= s.mem_valid
            if ~s.hold:
                if ~s.stall & ~s.redirect:
                    s.id <<= Fetched(s.pc, s.imem_data)
                s.ex <<= s.dec
                s.mem <<= s.exe
                s.wb <<= s.ret
        # END-CORE
# END-COMPONENT


if __name__ == "__main__":
    os.chdir(sys.argv[1])  # The translation pass writes to the working directory.
    cpu = RiscV(nregs=16)
    cpu.set_metadata(VerilogTranslationPass.enable, True)
    cpu.set_metadata(VerilogTranslationPass.explicit_module_name, "riscv_dut")
    cpu.set_metadata(VerilogTranslationPass.explicit_file_name, "riscv.v")
    cpu.elaborate()
    cpu.apply(VerilogTranslationPass())

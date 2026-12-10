# The five-stage RV32I/RV32E pipeline with Zba and Zbb (../SPEC.md) in MyHDL.
import sys

from myhdl import ResetSignal

# BEGIN-COMPONENT
from myhdl import ConcatSignal, Signal, always, always_comb, always_seq, block, concat, downrange, enum, intbv, modbv

# BEGIN-CORE
LOAD, OP_IMM, AUIPC, STORE, OP, LUI, BRANCH, JALR, JAL = (
    0b0000011, 0b0010011, 0b0010111, 0b0100011, 0b0110011, 0b0110111, 0b1100011, 0b1100111, 0b1101111)
ADD, SLL, SLT, SLTU, XOR, SR, OR, AND = range(8)  # funct3 of OP/OP-IMM
BEQ, BNE, BLT, BGE, BLTU = 0, 1, 4, 5, 6  # funct3 of BRANCH (else BGEU)
B, H, BU, HU = 0, 1, 4, 5  # funct3 of LOAD/STORE (else W)
SHADD7, MINMAX7, ROT7, ZEXT_H7 = 0b0010000, 0b0000101, 0b0110000, 0b0000100  # funct7 of Zba/Zbb OP (ROT7: OP-IMM too)
ORC_B12, REV8_12 = 0x287, 0x698  # imm of OP-IMM SR
Kind = enum('NOP', 'OP', 'OP_IMM', 'LOAD', 'STORE', 'BRANCH', 'JAL', 'JALR', 'LUI', 'AUIPC')  # Decoded in ID.
# Zba/Zbb operations (of OP/OP-IMM) other than andn, orn and xnor (the base ALU's alt of AND, OR and XOR), decoded in
# ID. SHADD, MINMAX and ROT are refined by funct3, as for the base ALU.
Zb = enum('NONE', 'SHADD', 'MINMAX', 'ROT', 'CLZ', 'CTZ', 'CPOP', 'SEXT_B', 'SEXT_H', 'ZEXT_H', 'ORC_B', 'REV8')


def bits(n):
    return Signal(modbv(0)[n:])


def flag():
    return Signal(bool(0))


class Bundle:
    """A MyHDL interface: an object whose attributes are signals (a pipeline register's fields)."""
    def __init__(self, **signals):
        self.__dict__.update(signals)


# Pipeline registers' fields, named for the stage they feed, with r-bit register indices; rd is 0 for instructions
# that write no register.
def decoded(r, **more):
    return Bundle(kind=Signal(Kind.NOP), zb=Signal(Zb.NONE), pc=bits(32), funct3=bits(3), alt=flag(), rd=bits(r),
                  rs1=bits(r), rs2=bits(r), rs1_val=bits(32), rs2_val=bits(32), imm=bits(32), **more)


def executed(r, **more):
    return Bundle(load=flag(), store=flag(), jump=flag(), target=bits(32), funct3=bits(3), rd=bits(r), result=bits(32),
                  store_data=bits(32), **more)


def retiring(r, **more):
    return Bundle(rd=bits(r), result=bits(32), **more)


@block
def dff(clk, d, q, hold):
    """A reset-less flip-flop (or vector of them), holding its value while hold."""
    if hold is None:
        @always(clk.posedge)
        def latch():
            q.next = d
    else:
        @always(clk.posedge)
        def latch():
            if not hold:
                q.next = d
    return latch


@block
def register(clk, d, q, hold=None):
    """A pipeline register: each field of q takes d's."""
    return [dff(clk, sig, getattr(q, name), hold) for name, sig in vars(d).items()]


@block
def read_port(regs, r, wb, val):
    """A register file read, written through by WB."""
    @always_comb
    def read():
        if r == 0:
            val.next = 0
        elif wb.valid and wb.rd == r:
            val.next = wb.result
        else:
            val.next = regs[r]
    return read


@block
def forward(r, val, wb, out):
    """An EX source operand: from the instruction in WB, else the value read in ID."""
    @always_comb
    def mux():
        if r != 0 and wb.valid and wb.rd == r:
            out.next = wb.result
        else:
            out.next = val
    return mux
# END-CORE


@block
def riscv_dut(clk, reset, imem_addr, imem_data, dmem_addr, dmem_wstrb, dmem_wdata, dmem_rdata, dmem_ready, nregs=32):
    # BEGIN-CORE
    # nregs registers (32: RV32I; 16: RV32E), with r-bit indices (instructions naming others are unspecified).
    r = (nregs - 1).bit_length()
    pc = bits(32)
    id_ = Bundle(valid=flag(), pc=bits(32), instr=bits(32))
    dec, ex = decoded(r), decoded(r, valid=flag())
    exe, mem = executed(r), executed(r, valid=flag())
    ret, wb = retiring(r), retiring(r, valid=flag())
    regs = [bits(32) for _ in range(nregs)]
    stall, redirect, dmem_wait, hold = flag(), flag(), flag(), flag()

    # IF
    # END-CORE
    @always_comb
    def fetch():
        imem_addr.next = pc
    # BEGIN-CORE

    # ID: the instruction's fields and immediates are shadow signals (slices and concatenations) of it.
    i = id_.instr
    opcode, rd, funct3, rs1, rs2, sign = i(7, 0), i(7 + r, 7), i(15, 12), i(15 + r, 15), i(20 + r, 20), i(31)
    shamt, funct7, funct12 = i(25, 20), i(32, 25), i(32, 20)
    imm_i = ConcatSignal(*[sign] * 20, i(32, 20))
    imm_s = ConcatSignal(*[sign] * 20, i(32, 25), i(12, 7))
    imm_b = ConcatSignal(*[sign] * 20, i(7), i(31, 25), i(12, 8), intbv(0)[1:])
    imm_u = ConcatSignal(i(32, 12), intbv(0)[12:])
    imm_j = ConcatSignal(*[sign] * 12, i(20, 12), i(20), i(31, 21), intbv(0)[1:])
    reads_rs1, reads_rs2 = flag(), flag()

    @always_comb
    def decode():
        dec.pc.next = id_.pc
        dec.funct3.next = funct3
        dec.rs1.next = rs1
        dec.rs2.next = rs2
        dec.rd.next = rd
        dec.imm.next = imm_i
        dec.alt.next = 0
        dec.zb.next = Zb.NONE
        reads_rs1.next = 1
        reads_rs2.next = 0
        if opcode == OP:
            dec.kind.next = Kind.OP
            dec.alt.next = i[30]
            reads_rs2.next = 1
            if funct7 == SHADD7:
                dec.zb.next = Zb.SHADD
            elif funct7 == MINMAX7:
                dec.zb.next = Zb.MINMAX
            elif funct7 == ROT7:
                dec.zb.next = Zb.ROT
            elif funct7 == ZEXT_H7:
                dec.zb.next = Zb.ZEXT_H
        elif opcode == OP_IMM:
            dec.kind.next = Kind.OP_IMM
            dec.alt.next = i[30] and funct3 == SR
            if funct3 == SLL and funct7 == ROT7:  # Unary, by the rs2 field.
                if shamt == 0:
                    dec.zb.next = Zb.CLZ
                elif shamt == 1:
                    dec.zb.next = Zb.CTZ
                elif shamt == 2:
                    dec.zb.next = Zb.CPOP
                elif shamt == 4:
                    dec.zb.next = Zb.SEXT_B
                else:
                    dec.zb.next = Zb.SEXT_H
            elif funct3 == SR and funct7 == ROT7:
                dec.zb.next = Zb.ROT
            elif funct3 == SR and funct12 == ORC_B12:
                dec.zb.next = Zb.ORC_B
            elif funct3 == SR and funct12 == REV8_12:
                dec.zb.next = Zb.REV8
        elif opcode == LOAD:
            dec.kind.next = Kind.LOAD
        elif opcode == JALR:
            dec.kind.next = Kind.JALR
        elif opcode == STORE:
            dec.kind.next = Kind.STORE
            dec.rd.next = 0
            dec.imm.next = imm_s
            reads_rs2.next = 1
        elif opcode == BRANCH:
            dec.kind.next = Kind.BRANCH
            dec.rd.next = 0
            dec.imm.next = imm_b
            reads_rs2.next = 1
        elif opcode == LUI:
            dec.kind.next = Kind.LUI
            dec.imm.next = imm_u
            reads_rs1.next = 0
        elif opcode == AUIPC:
            dec.kind.next = Kind.AUIPC
            dec.imm.next = imm_u
            reads_rs1.next = 0
        elif opcode == JAL:
            dec.kind.next = Kind.JAL
            dec.imm.next = imm_j
            reads_rs1.next = 0
        else:  # FENCE
            dec.kind.next = Kind.NOP
            dec.rd.next = 0
            reads_rs1.next = 0

    @always_comb
    def hazard():  # ID reads EX's result, which isn't forwarded from MEM.
        stall.next = (id_.valid and ex.valid and ex.rd != 0 and
                      (reads_rs1 and rs1 == ex.rd or reads_rs2 and rs2 == ex.rd))

    # EX
    a, b, op_b, alu, zb, taken = bits(32), bits(32), bits(32), bits(32), bits(32), flag()
    a_rev8 = ConcatSignal(a(8, 0), a(16, 8), a(24, 16), a(32, 24))

    @always_comb
    def operand():
        if ex.kind == Kind.OP:
            op_b.next = b
        else:
            op_b.next = ex.imm

    @always_comb
    def execute():
        if ex.funct3 == ADD:
            if ex.alt:
                alu.next = a - op_b
            else:
                alu.next = a + op_b
        elif ex.funct3 == SLL:
            alu.next = a << op_b[5:]
        elif ex.funct3 == SLT:
            alu.next = a.signed() < op_b.signed()
        elif ex.funct3 == SLTU:
            alu.next = a < op_b
        elif ex.funct3 == XOR:
            if ex.alt:
                alu.next = a ^ ~op_b
            else:
                alu.next = a ^ op_b
        elif ex.funct3 == SR:
            if ex.alt:
                alu.next = a.signed() >> op_b[5:]
            else:
                alu.next = a >> op_b[5:]
        elif ex.funct3 == OR:
            if ex.alt:
                alu.next = a | ~op_b
            else:
                alu.next = a | op_b
        elif ex.alt:
            alu.next = a & ~op_b
        else:
            alu.next = a & op_b

    @always_comb
    def bitmanip():
        n = intbv(0, min=0, max=33)  # A count.
        less = bool(0)
        nonzero = intbv(0)[4:]  # Of each byte.
        s = op_b[5:]
        if ex.zb == Zb.SHADD:
            zb.next = (a << ex.funct3[3:1]) + op_b
        elif ex.zb == Zb.MINMAX:  # funct3[1]: max; funct3[0]: unsigned.
            if ex.funct3[0]:
                less = a < op_b
            else:
                less = a.signed() < op_b.signed()
            if less != ex.funct3[1]:
                zb.next = a
            else:
                zb.next = op_b
        elif ex.zb == Zb.ROT:
            if ex.funct3 == SLL:
                zb.next = (a << s) | (a >> (32 - s))
            else:
                zb.next = (a >> s) | (a << (32 - s))
        elif ex.zb == Zb.CLZ:
            n[:] = 32
            for k in range(32):
                if a[k]:
                    n[:] = 31 - k
            zb.next = n
        elif ex.zb == Zb.CTZ:
            n[:] = 32
            for k in downrange(32):
                if a[k]:
                    n[:] = k
            zb.next = n
        elif ex.zb == Zb.CPOP:
            for k in range(32):
                if a[k]:
                    n[:] = n + 1
            zb.next = n
        elif ex.zb == Zb.SEXT_B:
            zb.next = a[8:].signed()
        elif ex.zb == Zb.SEXT_H:
            zb.next = a[16:].signed()
        elif ex.zb == Zb.ZEXT_H:
            zb.next = a[16:]
        elif ex.zb == Zb.ORC_B:
            for k in range(32):
                if a[k]:
                    nonzero[k // 8] = 1
            for k in range(32):
                zb.next[k] = nonzero[k // 8]
        else:
            zb.next = a_rev8

    @always_comb
    def compare():
        if ex.funct3 == BEQ:
            taken.next = a == b
        elif ex.funct3 == BNE:
            taken.next = a != b
        elif ex.funct3 == BLT:
            taken.next = a.signed() < b.signed()
        elif ex.funct3 == BGE:
            taken.next = a.signed() >= b.signed()
        elif ex.funct3 == BLTU:
            taken.next = a < b
        else:
            taken.next = a >= b

    @always_comb
    def control_transfer():
        exe.jump.next = ex.kind == Kind.JAL or ex.kind == Kind.JALR or ex.kind == Kind.BRANCH and taken
        if ex.kind == Kind.JALR:
            exe.target.next = (a + ex.imm) & ~1
        else:
            exe.target.next = ex.pc + ex.imm

    @always_comb
    def result():
        exe.load.next = ex.kind == Kind.LOAD
        exe.store.next = ex.kind == Kind.STORE
        exe.funct3.next = ex.funct3
        exe.rd.next = ex.rd
        exe.store_data.next = b
        if ex.kind == Kind.LOAD or ex.kind == Kind.STORE:
            exe.result.next = a + ex.imm
        elif ex.kind == Kind.JAL or ex.kind == Kind.JALR:
            exe.result.next = ex.pc + 4
        elif ex.kind == Kind.LUI:
            exe.result.next = ex.imm
        elif ex.kind == Kind.AUIPC:
            exe.result.next = ex.pc + ex.imm
        elif ex.zb != Zb.NONE:
            exe.result.next = zb
        else:
            exe.result.next = alu

    # MEM: a taken control transfer redirects fetch (from flip-flops), squashing IF, ID and EX.
    @always_comb
    def jump():
        redirect.next = mem.valid and mem.jump

    @always_comb
    def wait_state():  # A load or store in MEM waits for dmem_ready, holding the whole pipeline.
        dmem_wait.next = mem.valid and (mem.load or mem.store) and not dmem_ready

    word, sd, offset = bits(32), mem.store_data, mem.result(2, 0)

    @always_comb
    def align():
        word.next = dmem_rdata >> (8 * offset)

    @always_comb
    def access():
        ret.rd.next = mem.rd
        if not mem.load:
            ret.result.next = mem.result
        elif mem.funct3 == B:
            ret.result.next = word[8:].signed()
        elif mem.funct3 == H:
            ret.result.next = word[16:].signed()
        elif mem.funct3 == BU:
            ret.result.next = word[8:]
        elif mem.funct3 == HU:
            ret.result.next = word[16:]
        else:
            ret.result.next = word
        dmem_wstrb.next = 0
        if mem.funct3 == B:
            dmem_wdata.next = concat(sd[8:], sd[8:], sd[8:], sd[8:])
            if mem.valid and mem.store:
                dmem_wstrb.next = 0b0001 << offset
        elif mem.funct3 == H:
            dmem_wdata.next = concat(sd[16:], sd[16:])
            if mem.valid and mem.store:
                dmem_wstrb.next = 0b0011 << offset
        else:
            dmem_wdata.next = sd
            if mem.valid and mem.store:
                dmem_wstrb.next = 0b1111
    # END-CORE

    @always_comb
    def data_addr():
        dmem_addr.next = mem.result

    # BEGIN-CORE
    # WB
    @always(clk.posedge)
    def write_back():
        if wb.valid and wb.rd != 0:
            regs[wb.rd].next = wb.result

    # Pipeline registers: the valid bits and PC (reset), and the reset-less rest; all hold while MEM waits, and ID
    # also on a stall or redirect.
    @always_comb
    def id_hold():
        hold.next = stall or redirect or dmem_wait

    @always_seq(clk.posedge, reset=reset)
    def control():
        if not dmem_wait:
            if redirect:
                pc.next = mem.target
                id_.valid.next = 0
            elif not stall:
                pc.next = pc + 4
                id_.valid.next = 1
            ex.valid.next = id_.valid and not stall and not redirect
            mem.valid.next = ex.valid and not redirect
            wb.valid.next = mem.valid

    return (fetch, decode, hazard, operand, execute, bitmanip, compare, control_transfer, result, jump, wait_state,
            align, access, data_addr, write_back, id_hold, control,
            register(clk, Bundle(pc=pc, instr=imem_data), id_, hold=hold), register(clk, dec, ex, hold=dmem_wait),
            register(clk, exe, mem, hold=dmem_wait), register(clk, ret, wb, hold=dmem_wait),
            read_port(regs, rs1, wb, dec.rs1_val), read_port(regs, rs2, wb, dec.rs2_val),
            forward(ex.rs1, ex.rs1_val, wb, a), forward(ex.rs2, ex.rs2_val, wb, b))
    # END-CORE
# END-COMPONENT

if __name__ == "__main__":
    word = lambda width: Signal(intbv(0)[width:])
    riscv_dut(Signal(bool(0)), ResetSignal(0, active=1, isasync=False), word(32), word(32), word(32), word(4),
              word(32), word(32), Signal(bool(0)), nregs=16).convert(hdl="Verilog", path=sys.argv[1], testbench=False)

# The five-stage RV32I pipeline (../SPEC.md) in MyHDL.
import sys

from myhdl import ResetSignal

# BEGIN-COMPONENT
from myhdl import ConcatSignal, Signal, always, always_comb, always_seq, block, concat, enum, intbv, modbv

# BEGIN-CORE
LOAD, OP_IMM, AUIPC, STORE, OP, LUI, BRANCH, JALR, JAL = (
    0b0000011, 0b0010011, 0b0010111, 0b0100011, 0b0110011, 0b0110111, 0b1100011, 0b1100111, 0b1101111)
ADD, SLL, SLT, SLTU, XOR, SR, OR, AND = range(8)  # funct3 of OP/OP-IMM
BEQ, BNE, BLT, BGE, BLTU = 0, 1, 4, 5, 6  # funct3 of BRANCH (else BGEU)
B, H, BU, HU = 0, 1, 4, 5  # funct3 of LOAD/STORE (else W)
Kind = enum('NOP', 'OP', 'OP_IMM', 'LOAD', 'STORE', 'BRANCH', 'JAL', 'JALR', 'LUI', 'AUIPC')  # Decoded in ID.


def bits(n):
    return Signal(modbv(0)[n:])


def flag():
    return Signal(bool(0))


class Bundle:
    """A MyHDL interface: an object whose attributes are signals (a pipeline register's fields)."""
    def __init__(self, **signals):
        self.__dict__.update(signals)


# Pipeline registers' fields, named for the stage they feed; rd is 0 for instructions that write no register.
def decoded(**more):
    return Bundle(kind=Signal(Kind.NOP), pc=bits(32), funct3=bits(3), alt=flag(), rd=bits(5), rs1=bits(5),
                  rs2=bits(5), rs1_val=bits(32), rs2_val=bits(32), imm=bits(32), **more)


def executed(**more):
    return Bundle(load=flag(), store=flag(), funct3=bits(3), rd=bits(5), result=bits(32), store_data=bits(32), **more)


def retiring(**more):
    return Bundle(rd=bits(5), result=bits(32), **more)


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
def forward(r, val, mem, wb, out):
    """An EX source operand: from the instruction in MEM, else WB, else the value read in ID."""
    @always_comb
    def mux():
        if r != 0 and mem.valid and mem.rd == r:
            out.next = mem.result
        elif r != 0 and wb.valid and wb.rd == r:
            out.next = wb.result
        else:
            out.next = val
    return mux
# END-CORE


@block
def riscv_dut(clk, reset, imem_addr, imem_data, dmem_addr, dmem_wstrb, dmem_wdata, dmem_rdata):
    # BEGIN-CORE
    pc = bits(32)
    id_ = Bundle(valid=flag(), pc=bits(32), instr=bits(32))
    dec, ex = decoded(), decoded(valid=flag())
    exe, mem = executed(), executed(valid=flag())
    ret, wb = retiring(), retiring(valid=flag())
    regs = [bits(32) for _ in range(32)]
    stall, redirect, hold, target = flag(), flag(), flag(), bits(32)

    # IF
    # END-CORE
    @always_comb
    def fetch():
        imem_addr.next = pc
    # BEGIN-CORE

    # ID: the instruction's fields and immediates are shadow signals (slices and concatenations) of it.
    i = id_.instr
    opcode, rd, funct3, rs1, rs2, sign = i(7, 0), i(12, 7), i(15, 12), i(20, 15), i(25, 20), i(31)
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
        reads_rs1.next = 1
        reads_rs2.next = 0
        if opcode == OP:
            dec.kind.next = Kind.OP
            dec.alt.next = i[30]
            reads_rs2.next = 1
        elif opcode == OP_IMM:
            dec.kind.next = Kind.OP_IMM
            dec.alt.next = i[30] and funct3 == SR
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
    def hazard():  # Load-use.
        stall.next = (id_.valid and ex.valid and ex.kind == Kind.LOAD and ex.rd != 0 and
                      (reads_rs1 and rs1 == ex.rd or reads_rs2 and rs2 == ex.rd))

    # EX
    a, b, op_b, alu, taken = bits(32), bits(32), bits(32), bits(32), flag()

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
            alu.next = a ^ op_b
        elif ex.funct3 == SR:
            if ex.alt:
                alu.next = a.signed() >> op_b[5:]
            else:
                alu.next = a >> op_b[5:]
        elif ex.funct3 == OR:
            alu.next = a | op_b
        else:
            alu.next = a & op_b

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
        redirect.next = ex.valid and (ex.kind == Kind.JAL or ex.kind == Kind.JALR or ex.kind == Kind.BRANCH and taken)
        if ex.kind == Kind.JALR:
            target.next = (a + ex.imm) & ~1
        else:
            target.next = ex.pc + ex.imm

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
        else:
            exe.result.next = alu

    # MEM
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

    # Pipeline registers: the valid bits and PC (reset), and the reset-less rest; ID holds on a stall or redirect.
    @always_comb
    def id_hold():
        hold.next = stall or redirect

    @always_seq(clk.posedge, reset=reset)
    def control():
        if redirect:
            pc.next = target
            id_.valid.next = 0
        elif not stall:
            pc.next = pc + 4
            id_.valid.next = 1
        ex.valid.next = id_.valid and not stall and not redirect
        mem.valid.next = ex.valid
        wb.valid.next = mem.valid

    return (fetch, decode, hazard, operand, execute, compare, control_transfer, result, align, access, data_addr,
            write_back, id_hold, control, register(clk, Bundle(pc=pc, instr=imem_data), id_, hold=hold),
            register(clk, dec, ex), register(clk, exe, mem), register(clk, ret, wb),
            read_port(regs, rs1, wb, dec.rs1_val), read_port(regs, rs2, wb, dec.rs2_val),
            forward(ex.rs1, ex.rs1_val, mem, wb, a), forward(ex.rs2, ex.rs2_val, mem, wb, b))
    # END-CORE
# END-COMPONENT

if __name__ == "__main__":
    word = lambda width: Signal(intbv(0)[width:])
    riscv_dut(Signal(bool(0)), ResetSignal(0, active=1, isasync=False), word(32), word(32), word(32), word(4),
              word(32), word(32)).convert(hdl="Verilog", path=sys.argv[1], testbench=False)

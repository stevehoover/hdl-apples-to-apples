# The five-stage RV32I+Zba+Zbb pipeline (../SPEC.md) in Amaranth: a component with a signature per memory port and its number
# of registers as a constructor argument, wrapped as riscv_dut (RV32E: 16 registers), whose sync domain is clocked and
# reset from its clk and reset ports.
import sys

from amaranth import ClockDomain, ClockSignal, ResetSignal
from amaranth.back import verilog

# BEGIN-COMPONENT
from amaranth import C, Cat, EnableInserter, Module, Mux, Signal
from amaranth.lib import data, enum, wiring
from amaranth.lib.memory import Memory
from amaranth.lib.wiring import In, Out
from amaranth.utils import ceil_log2


# BEGIN-CORE
class Opcode(enum.Enum, shape=7):
    LOAD = 0b0000011
    OP_IMM = 0b0010011
    AUIPC = 0b0010111
    STORE = 0b0100011
    OP = 0b0110011
    LUI = 0b0110111
    BRANCH = 0b1100011
    JALR = 0b1100111
    JAL = 0b1101111


class AluOp(enum.Enum, shape=3):  # funct3 of OP/OP-IMM.
    ADD = 0b000
    SLL = 0b001
    SLT = 0b010
    SLTU = 0b011
    XOR = 0b100
    SR = 0b101
    OR = 0b110
    AND = 0b111


class Cond(enum.Enum, shape=3):  # funct3 of BRANCH.
    EQ = 0b000
    NE = 0b001
    LT = 0b100
    GE = 0b101
    LTU = 0b110
    GEU = 0b111


class Width(enum.Enum, shape=3):  # funct3 of LOAD/STORE.
    B = 0b000
    H = 0b001
    W = 0b010
    BU = 0b100
    HU = 0b101


class BitOp(enum.Enum, shape=5):  # Zba/Zbb operations, which override the base ALU's result.
    NONE = 0
    SH1ADD = enum.auto()
    SH2ADD = enum.auto()
    SH3ADD = enum.auto()
    ANDN = enum.auto()
    ORN = enum.auto()
    XNOR = enum.auto()
    CLZ = enum.auto()
    CTZ = enum.auto()
    CPOP = enum.auto()
    MAX = enum.auto()
    MAXU = enum.auto()
    MIN = enum.auto()
    MINU = enum.auto()
    SEXT_B = enum.auto()
    SEXT_H = enum.auto()
    ZEXT_H = enum.auto()
    ROL = enum.auto()
    ROR = enum.auto()  # And RORI.
    ORC_B = enum.auto()
    REV8 = enum.auto()


class Instr(data.Struct):
    """The register fields shared by RV32I's instruction formats."""
    opcode: Opcode
    rd: 5
    funct3: 3
    rs1: 5
    rs2: 5
    funct7: 7


# Pipeline registers, named for the stage they feed. Each stage's valid bit is a separate (reset) signal; the rest
# is reset-less. rd is 0 for instructions that write no register.
class Fetched(data.Struct):
    pc: 32
    instr: Instr


def stage_layouts(rw):
    """The pipeline registers after ID, whose register indices are rw bits."""
    class Decoded(data.Struct):
        pc: 32
        op: Opcode
        funct3: 3
        alt: 1  # SUB/SRA (instr[30]).
        bitop: BitOp
        rd: rw
        rs1: rw
        rs2: rw
        rs1_val: 32
        rs2_val: 32
        imm: 32

    class Executed(data.Struct):
        load: 1
        store: 1
        width: Width
        rd: rw
        result: 32  # The ALU result, link address or load/store address.
        store_data: 32
        transfer: 1  # A taken branch, JAL or JALR, which redirects fetch from MEM.
        target: 32  # Its target (held otherwise).

    class Retiring(data.Struct):
        rd: rw
        result: 32

    return Decoded, Executed, Retiring
# END-CORE


class RiscV(wiring.Component):
    imem: Out(wiring.Signature({"addr": Out(32), "data": In(32)}))
    dmem: Out(wiring.Signature({"addr": Out(32), "wstrb": Out(4), "wdata": Out(32), "rdata": In(32),
                                    "ready": In(1)}))

    def __init__(self, nregs=32):
        self.nregs = nregs
        super().__init__()

    def elaborate(self, platform):
        m = Module()
        # BEGIN-CORE
        Decoded, Executed, Retiring = stage_layouts(ceil_log2(self.nregs))
        pc = Signal(32)
        id_valid, ex_valid, mem_valid, wb_valid = (Signal(name=f"{s}_valid") for s in ("id", "ex", "mem", "wb"))
        id = Signal(Fetched, reset_less=True)
        ex = Signal(Decoded, reset_less=True)
        mem = Signal(Executed, reset_less=True)
        wb = Signal(Retiring, reset_less=True)
        m.submodules.regs = regs = Memory(shape=32, depth=self.nregs, init=[])
        write = regs.write_port()

        # IF
        # END-CORE
        m.d.comb += self.imem.addr.eq(pc)

        # BEGIN-CORE
        # ID
        dec = Signal(Decoded)
        reads_rs1, reads_rs2, stall = Signal(), Signal(), Signal()
        i, bits = id.instr, id.instr.as_value()
        # Assignments to the narrower index fields truncate the instruction's.
        m.d.comb += [dec.pc.eq(id.pc), dec.op.eq(i.opcode), dec.funct3.eq(i.funct3), dec.rs1.eq(i.rs1),
                     dec.rs2.eq(i.rs2)]
        imm_i = bits[20:].as_signed()
        with m.Switch(i.opcode):
            with m.Case(Opcode.OP):
                m.d.comb += [dec.rd.eq(i.rd), dec.alt.eq(bits[30]), reads_rs1.eq(1), reads_rs2.eq(1)]
            with m.Case(Opcode.OP_IMM):
                m.d.comb += [dec.rd.eq(i.rd), dec.alt.eq(bits[30] & (i.funct3 == AluOp.SR)), dec.imm.eq(imm_i),
                             reads_rs1.eq(1)]
            with m.Case(Opcode.LOAD, Opcode.JALR):
                m.d.comb += [dec.rd.eq(i.rd), dec.imm.eq(imm_i), reads_rs1.eq(1)]
            with m.Case(Opcode.STORE):
                m.d.comb += [dec.imm.eq(Cat(bits[7:12], bits[25:]).as_signed()), reads_rs1.eq(1), reads_rs2.eq(1)]
            with m.Case(Opcode.BRANCH):
                m.d.comb += [dec.imm.eq(Cat(C(0, 1), bits[8:12], bits[25:31], bits[7], bits[31]).as_signed()),
                             reads_rs1.eq(1), reads_rs2.eq(1)]
            with m.Case(Opcode.LUI, Opcode.AUIPC):
                m.d.comb += [dec.rd.eq(i.rd), dec.imm.eq(Cat(C(0, 12), bits[12:]))]
            with m.Case(Opcode.JAL):
                m.d.comb += [dec.rd.eq(i.rd),
                             dec.imm.eq(Cat(C(0, 1), bits[21:31], bits[20], bits[12:20], bits[31]).as_signed())]

        # Zba/Zbb, by encoding (funct7 or imm[11:5], rs2 or shamt, rs1, funct3, rd, opcode). They read registers as
        # their base opcode's instructions do (zext.h's rs2 is x0).
        with m.Switch(bits):
            for op, *patterns in [
                (BitOp.SH1ADD, "0010000 ----- ----- 010 ----- 0110011"),
                (BitOp.SH2ADD, "0010000 ----- ----- 100 ----- 0110011"),
                (BitOp.SH3ADD, "0010000 ----- ----- 110 ----- 0110011"),
                (BitOp.ANDN,   "0100000 ----- ----- 111 ----- 0110011"),
                (BitOp.ORN,    "0100000 ----- ----- 110 ----- 0110011"),
                (BitOp.XNOR,   "0100000 ----- ----- 100 ----- 0110011"),
                (BitOp.CLZ,    "0110000 00000 ----- 001 ----- 0010011"),
                (BitOp.CTZ,    "0110000 00001 ----- 001 ----- 0010011"),
                (BitOp.CPOP,   "0110000 00010 ----- 001 ----- 0010011"),
                (BitOp.MAX,    "0000101 ----- ----- 110 ----- 0110011"),
                (BitOp.MAXU,   "0000101 ----- ----- 111 ----- 0110011"),
                (BitOp.MIN,    "0000101 ----- ----- 100 ----- 0110011"),
                (BitOp.MINU,   "0000101 ----- ----- 101 ----- 0110011"),
                (BitOp.SEXT_B, "0110000 00100 ----- 001 ----- 0010011"),
                (BitOp.SEXT_H, "0110000 00101 ----- 001 ----- 0010011"),
                (BitOp.ZEXT_H, "0000100 00000 ----- 100 ----- 0110011"),
                (BitOp.ROL,    "0110000 ----- ----- 001 ----- 0110011"),
                (BitOp.ROR,    "0110000 ----- ----- 101 ----- 0110011", "0110000 ----- ----- 101 ----- 0010011"),
                (BitOp.ORC_B,  "0010100 00111 ----- 101 ----- 0010011"),
                (BitOp.REV8,   "0110100 11000 ----- 101 ----- 0010011"),
            ]:
                with m.Case(*patterns):
                    m.d.comb += dec.bitop.eq(op)

        def read(r, field):  # A register file read port, written through by WB.
            port = regs.read_port(domain="comb")
            m.d.comb += [port.addr.eq(r),
                         field.eq(Mux(r == 0, 0, Mux(wb_valid & (wb.rd == r), wb.result, port.data)))]
        read(dec.rs1, dec.rs1_val)
        read(dec.rs2, dec.rs2_val)
        # Nothing forwards from MEM, so ID waits out any dependency on the instruction in EX.
        m.d.comb += stall.eq(id_valid & ex_valid & (ex.rd != 0) &
                             (reads_rs1 & (dec.rs1 == ex.rd) | reads_rs2 & (dec.rs2 == ex.rd)))

        # EX
        def forward(r, val):  # From WB.
            return Mux((r != 0) & wb_valid & (wb.rd == r), wb.result, val)
        a, b, alu, taken, transfer = Signal(32), Signal(32), Signal(32), Signal(), Signal()
        m.d.comb += [a.eq(forward(ex.rs1, ex.rs1_val)), b.eq(forward(ex.rs2, ex.rs2_val))]
        op_b = Mux(ex.op == Opcode.OP, b, ex.imm)
        with m.Switch(ex.funct3):
            with m.Case(AluOp.ADD):
                m.d.comb += alu.eq(Mux(ex.alt, a - op_b, a + op_b))
            with m.Case(AluOp.SLL):
                m.d.comb += alu.eq(a << op_b[:5])
            with m.Case(AluOp.SLT):
                m.d.comb += alu.eq(a.as_signed() < op_b.as_signed())
            with m.Case(AluOp.SLTU):
                m.d.comb += alu.eq(a < op_b)
            with m.Case(AluOp.XOR):
                m.d.comb += alu.eq(a ^ op_b)
            with m.Case(AluOp.SR):
                m.d.comb += alu.eq(Mux(ex.alt, a.as_signed() >> op_b[:5], a >> op_b[:5]))
            with m.Case(AluOp.OR):
                m.d.comb += alu.eq(a | op_b)
            with m.Case(AluOp.AND):
                m.d.comb += alu.eq(a & op_b)

        def leading_zeros(v):
            n = C(32, 6)
            for k in range(32):  # The highest one bit takes priority.
                n = Mux(v[k], 31 - k, n)
            return n
        with m.Switch(ex.bitop):
            with m.Case(BitOp.SH1ADD):
                m.d.comb += alu.eq((a << 1) + op_b)
            with m.Case(BitOp.SH2ADD):
                m.d.comb += alu.eq((a << 2) + op_b)
            with m.Case(BitOp.SH3ADD):
                m.d.comb += alu.eq((a << 3) + op_b)
            with m.Case(BitOp.ANDN):
                m.d.comb += alu.eq(a & ~op_b)
            with m.Case(BitOp.ORN):
                m.d.comb += alu.eq(a | ~op_b)
            with m.Case(BitOp.XNOR):
                m.d.comb += alu.eq(~(a ^ op_b))
            with m.Case(BitOp.CLZ):
                m.d.comb += alu.eq(leading_zeros(a))
            with m.Case(BitOp.CTZ):
                m.d.comb += alu.eq(leading_zeros(a[::-1]))
            with m.Case(BitOp.CPOP):
                m.d.comb += alu.eq(sum(a))
            with m.Case(BitOp.MAX):
                m.d.comb += alu.eq(Mux(a.as_signed() < op_b.as_signed(), op_b, a))
            with m.Case(BitOp.MAXU):
                m.d.comb += alu.eq(Mux(a < op_b, op_b, a))
            with m.Case(BitOp.MIN):
                m.d.comb += alu.eq(Mux(a.as_signed() < op_b.as_signed(), a, op_b))
            with m.Case(BitOp.MINU):
                m.d.comb += alu.eq(Mux(a < op_b, a, op_b))
            with m.Case(BitOp.SEXT_B):
                m.d.comb += alu.eq(a[:8].as_signed())
            with m.Case(BitOp.SEXT_H):
                m.d.comb += alu.eq(a[:16].as_signed())
            with m.Case(BitOp.ZEXT_H):
                m.d.comb += alu.eq(a[:16])
            with m.Case(BitOp.ROL):
                m.d.comb += alu.eq((Cat(a, a) << op_b[:5])[32:])
            with m.Case(BitOp.ROR):
                m.d.comb += alu.eq((Cat(a, a) >> op_b[:5])[:32])
            with m.Case(BitOp.ORC_B):
                m.d.comb += alu.eq(Cat(a.word_select(k, 8).any().replicate(8) for k in range(4)))
            with m.Case(BitOp.REV8):
                m.d.comb += alu.eq(Cat(a.word_select(k, 8) for k in reversed(range(4))))
        with m.Switch(ex.funct3):
            with m.Case(Cond.EQ):
                m.d.comb += taken.eq(a == b)
            with m.Case(Cond.NE):
                m.d.comb += taken.eq(a != b)
            with m.Case(Cond.LT):
                m.d.comb += taken.eq(a.as_signed() < b.as_signed())
            with m.Case(Cond.GE):
                m.d.comb += taken.eq(a.as_signed() >= b.as_signed())
            with m.Case(Cond.LTU):
                m.d.comb += taken.eq(a < b)
            with m.Default():
                m.d.comb += taken.eq(a >= b)
        addr = (a + ex.imm)[:32]  # Load/store address, and JALR's target.
        m.d.comb += transfer.eq((ex.op == Opcode.JAL) | (ex.op == Opcode.JALR) | (ex.op == Opcode.BRANCH) & taken)
        target = Mux(ex.op == Opcode.JALR, Cat(C(0, 1), addr[1:]), ex.pc + ex.imm)
        result = Signal(32)
        with m.Switch(ex.op):
            with m.Case(Opcode.LOAD, Opcode.STORE):
                m.d.comb += result.eq(addr)
            with m.Case(Opcode.JAL, Opcode.JALR):
                m.d.comb += result.eq(ex.pc + 4)
            with m.Case(Opcode.LUI):
                m.d.comb += result.eq(ex.imm)
            with m.Case(Opcode.AUIPC):
                m.d.comb += result.eq(ex.pc + ex.imm)
            with m.Default():
                m.d.comb += result.eq(alu)

        # MEM
        redirect = Signal()  # Squashes the instructions in IF, ID and EX.
        m.d.comb += redirect.eq(mem_valid & mem.transfer)
        word = self.dmem.rdata >> Cat(C(0, 3), mem.result[:2])
        load_data, wdata, strobe = Signal(32), Signal(32), Signal(4)
        with m.Switch(mem.width):
            with m.Case(Width.B):
                m.d.comb += [load_data.eq(word[:8].as_signed()), wdata.eq(mem.store_data[:8].replicate(4)),
                             strobe.eq(0b0001)]
            with m.Case(Width.H):
                m.d.comb += [load_data.eq(word[:16].as_signed()), wdata.eq(mem.store_data[:16].replicate(2)),
                             strobe.eq(0b0011)]
            with m.Case(Width.BU):
                m.d.comb += load_data.eq(word[:8])
            with m.Case(Width.HU):
                m.d.comb += load_data.eq(word[:16])
            with m.Default():
                m.d.comb += [load_data.eq(word), wdata.eq(mem.store_data), strobe.eq(0b1111)]
        m.d.comb += [self.dmem.wdata.eq(wdata), self.dmem.wstrb.eq(Mux(mem_valid & mem.store, strobe << mem.result[:2], 0))]
        # END-CORE
        m.d.comb += self.dmem.addr.eq(mem.result)

        # BEGIN-CORE
        # WB
        m.d.comb += [write.addr.eq(wb.rd), write.data.eq(wb.result), write.en.eq(wb_valid & (wb.rd != 0))]

        # Pipeline registers.
        with m.If(redirect):
            m.d.sync += [pc.eq(mem.target), id_valid.eq(0)]
        with m.Elif(~stall):
            m.d.sync += [pc.eq(pc + 4), id_valid.eq(1), id.pc.eq(pc), id.instr.eq(self.imem.data)]
        m.d.sync += [
            ex_valid.eq(id_valid & ~stall & ~redirect), ex.eq(dec),
            mem_valid.eq(ex_valid & ~redirect), mem.transfer.eq(transfer), mem.load.eq(ex.op == Opcode.LOAD), mem.store.eq(ex.op == Opcode.STORE),
            mem.width.eq(ex.funct3), mem.rd.eq(ex.rd), mem.result.eq(result), mem.store_data.eq(b),
            wb_valid.eq(mem_valid), wb.rd.eq(mem.rd), wb.result.eq(Mux(mem.load, load_data, mem.result)),
        ]
        with m.If(transfer):
            m.d.sync += mem.target.eq(target)

        # A load or store in MEM waiting for dmem holds the whole pipeline: its sync domain (every register above, and
        # the register file's write) is enabled only when none is.
        advance = Signal()
        m.d.comb += advance.eq(~(mem_valid & (mem.load | mem.store) & ~self.dmem.ready))
        return EnableInserter(advance)(m)
        # END-CORE
# END-COMPONENT


class RiscvDut(wiring.Component):
    """The core with the testbench's flat ports."""
    clk: In(1)
    reset: In(1)
    imem_addr: Out(32)
    imem_data: In(32)
    dmem_addr: Out(32)
    dmem_wstrb: Out(4)
    dmem_wdata: Out(32)
    dmem_rdata: In(32)
    dmem_ready: In(1)

    def elaborate(self, platform):
        m = Module()
        m.domains.sync = ClockDomain()
        m.d.comb += [ClockSignal().eq(self.clk), ResetSignal().eq(self.reset)]
        m.submodules.cpu = cpu = RiscV(nregs=16)
        m.d.comb += [
            self.imem_addr.eq(cpu.imem.addr), cpu.imem.data.eq(self.imem_data),
            self.dmem_addr.eq(cpu.dmem.addr), self.dmem_wstrb.eq(cpu.dmem.wstrb), self.dmem_wdata.eq(cpu.dmem.wdata),
            cpu.dmem.rdata.eq(self.dmem_rdata), cpu.dmem.ready.eq(self.dmem_ready),
        ]
        return m


if __name__ == "__main__":
    with open(f"{sys.argv[1]}/riscv.v", "w") as f:
        f.write(verilog.convert(RiscvDut(), name="riscv_dut"))

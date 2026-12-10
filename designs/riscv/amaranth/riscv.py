# The five-stage RV32I pipeline (../SPEC.md) in Amaranth: a component with a signature per memory port, wrapped as
# riscv_dut, whose sync domain is clocked and reset from its clk and reset ports.
import sys

from amaranth import ClockDomain, ClockSignal, ResetSignal
from amaranth.back import verilog

# BEGIN-COMPONENT
from amaranth import C, Cat, Module, Mux, Signal
from amaranth.lib import data, enum, wiring
from amaranth.lib.memory import Memory
from amaranth.lib.wiring import In, Out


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


class Decoded(data.Struct):
    pc: 32
    op: Opcode
    funct3: 3
    alt: 1  # SUB/SRA (instr[30]).
    rd: 5
    rs1: 5
    rs2: 5
    rs1_val: 32
    rs2_val: 32
    imm: 32


class Executed(data.Struct):
    load: 1
    store: 1
    width: Width
    rd: 5
    result: 32  # The ALU result, link address or load/store address.
    store_data: 32


class Retiring(data.Struct):
    rd: 5
    result: 32
# END-CORE


class RiscV(wiring.Component):
    imem: Out(wiring.Signature({"addr": Out(32), "data": In(32)}))
    dmem: Out(wiring.Signature({"addr": Out(32), "wstrb": Out(4), "wdata": Out(32), "rdata": In(32)}))

    def elaborate(self, platform):
        m = Module()
        # BEGIN-CORE
        pc = Signal(32)
        id_valid, ex_valid, mem_valid, wb_valid = (Signal(name=f"{s}_valid") for s in ("id", "ex", "mem", "wb"))
        id = Signal(Fetched, reset_less=True)
        ex = Signal(Decoded, reset_less=True)
        mem = Signal(Executed, reset_less=True)
        wb = Signal(Retiring, reset_less=True)
        m.submodules.regs = regs = Memory(shape=32, depth=32, init=[])
        write = regs.write_port()

        # IF
        # END-CORE
        m.d.comb += self.imem.addr.eq(pc)

        # BEGIN-CORE
        # ID
        dec = Signal(Decoded)
        reads_rs1, reads_rs2, stall = Signal(), Signal(), Signal()
        i, bits = id.instr, id.instr.as_value()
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

        def read(r, field):  # A register file read port, written through by WB.
            port = regs.read_port(domain="comb")
            m.d.comb += [port.addr.eq(r),
                         field.eq(Mux(r == 0, 0, Mux(wb_valid & (wb.rd == r), wb.result, port.data)))]
        read(i.rs1, dec.rs1_val)
        read(i.rs2, dec.rs2_val)
        m.d.comb += stall.eq(id_valid & ex_valid & (ex.op == Opcode.LOAD) & (ex.rd != 0) &
                             (reads_rs1 & (i.rs1 == ex.rd) | reads_rs2 & (i.rs2 == ex.rd)))

        # EX
        def forward(r, val):
            return Mux((r != 0) & mem_valid & (mem.rd == r), mem.result,
                       Mux((r != 0) & wb_valid & (wb.rd == r), wb.result, val))
        a, b, alu, taken, redirect = Signal(32), Signal(32), Signal(32), Signal(), Signal()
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
        m.d.comb += redirect.eq(ex_valid & ((ex.op == Opcode.JAL) | (ex.op == Opcode.JALR) |
                                            (ex.op == Opcode.BRANCH) & taken))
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
            m.d.sync += [pc.eq(target), id_valid.eq(0)]
        with m.Elif(~stall):
            m.d.sync += [pc.eq(pc + 4), id_valid.eq(1), id.pc.eq(pc), id.instr.eq(self.imem.data)]
        m.d.sync += [
            ex_valid.eq(id_valid & ~stall & ~redirect), ex.eq(dec),
            mem_valid.eq(ex_valid), mem.load.eq(ex.op == Opcode.LOAD), mem.store.eq(ex.op == Opcode.STORE),
            mem.width.eq(ex.funct3), mem.rd.eq(ex.rd), mem.result.eq(result), mem.store_data.eq(b),
            wb_valid.eq(mem_valid), wb.rd.eq(mem.rd), wb.result.eq(Mux(mem.load, load_data, mem.result)),
        ]
        # END-CORE
        return m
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

    def elaborate(self, platform):
        m = Module()
        m.domains.sync = ClockDomain()
        m.d.comb += [ClockSignal().eq(self.clk), ResetSignal().eq(self.reset)]
        m.submodules.cpu = cpu = RiscV()
        m.d.comb += [
            self.imem_addr.eq(cpu.imem.addr), cpu.imem.data.eq(self.imem_data),
            self.dmem_addr.eq(cpu.dmem.addr), self.dmem_wstrb.eq(cpu.dmem.wstrb), self.dmem_wdata.eq(cpu.dmem.wdata),
            cpu.dmem.rdata.eq(self.dmem_rdata),
        ]
        return m


if __name__ == "__main__":
    with open(f"{sys.argv[1]}/riscv.v", "w") as f:
        f.write(verilog.convert(RiscvDut(), name="riscv_dut"))

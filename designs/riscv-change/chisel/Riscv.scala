// The five-stage RISC-V pipeline of ../SPEC.md (RV32I or RV32E, with Zba and Zbb) in Chisel.
//> using scala 2.13.18
//> using dep org.chipsalliance::chisel:7.17.0
//> using plugin org.chipsalliance:::chisel-plugin:7.17.0
//> using options -language:reflectiveCalls -Ymacro-annotations

// BEGIN-COMPONENT
import chisel3._
import chisel3.util._

// BEGIN-CORE
object Opcode extends ChiselEnum {
  val Load   = Value("b0000011".U)
  val OpImm  = Value("b0010011".U)
  val Auipc  = Value("b0010111".U)
  val Store  = Value("b0100011".U)
  val Op     = Value("b0110011".U)
  val Lui    = Value("b0110111".U)
  val Branch = Value("b1100011".U)
  val Jalr   = Value("b1100111".U)
  val Jal    = Value("b1101111".U)
}
import Opcode._

// The Zba and Zbb operations, decoded from their RV32 encodings (`rori` is `ror` with an immediate); `Base` is any
// other instruction (the RV32I ALU's, by funct3).
object ZbOp extends ChiselEnum {
  val Base, Sh1add, Sh2add, Sh3add, Andn, Orn, Xnor, Clz, Ctz, Cpop, Max, Maxu, Min, Minu, SextB, SextH, ZextH,
    Rol, Ror, OrcB, Rev8 = Value
  private def op(funct7: String, funct3: String) = BitPat(s"b$funct7??????????$funct3?????0110011")
  private def opImm(imm: String, funct3: String) = BitPat(s"b$imm?????$funct3?????0010011")
  val encodings = Seq(
    op("0010000", "010") -> Sh1add, op("0010000", "100") -> Sh2add, op("0010000", "110") -> Sh3add,
    op("0100000", "111") -> Andn, op("0100000", "110") -> Orn, op("0100000", "100") -> Xnor,
    opImm("011000000000", "001") -> Clz, opImm("011000000001", "001") -> Ctz, opImm("011000000010", "001") -> Cpop,
    op("0000101", "110") -> Max, op("0000101", "111") -> Maxu, op("0000101", "100") -> Min,
    op("0000101", "101") -> Minu, opImm("011000000100", "001") -> SextB, opImm("011000000101", "001") -> SextH,
    BitPat("b0000100_00000_?????_100_?????_0110011") -> ZextH, op("0110000", "001") -> Rol, op("0110000", "101") -> Ror,
    opImm("0110000?????", "101") -> Ror, opImm("001010000111", "101") -> OrcB, opImm("011010011000", "101") -> Rev8)
}

// Pipeline registers, named for the stage they feed, with `regBits`-bit register indices. `rd` is 0 for
// instructions that write no register.
class Fetched extends Bundle {
  val pc = UInt(32.W)
  val instr = UInt(32.W)
}
class Decoded(regBits: Int) extends Bundle {
  val op = Opcode()
  val pc, imm, rs1Val, rs2Val = UInt(32.W)
  val rd, rs1, rs2 = UInt(regBits.W)
  val funct3 = UInt(3.W)
  val alt = Bool()  // SUB/SRA.
  val zb = ZbOp()
}
class Retiring(regBits: Int) extends Bundle {
  val rd = UInt(regBits.W)
  val result = UInt(32.W)
}
class Executed(regBits: Int) extends Retiring(regBits) {  // result: the ALU result, link address or load/store address.
  val load, store = Bool()
  val funct3 = UInt(3.W)
  val storeData = UInt(32.W)
  val redirect = Bool()  // A taken branch or jump, to `target`.
  val target = UInt(32.W)
}
// END-CORE

class ImemPort extends Bundle {
  val addr = Output(UInt(32.W))
  val data = Input(UInt(32.W))
}
class DmemPort extends Bundle {
  val addr = Output(UInt(32.W))
  val wstrb = Output(UInt(4.W))
  val wdata = Output(UInt(32.W))
  val rdata = Input(UInt(32.W))
  val ready = Input(Bool())  // The load or store in MEM completes.
}

/** The core, with `nregs` registers (32 for RV32I, 16 for RV32E). */
class Riscv(nregs: Int = 32) extends Module {
  val io = IO(new Bundle {
    val imem = new ImemPort
    val dmem = new DmemPort
  })
  // BEGIN-CORE
  // A bubble: invalid, with a don't-care payload (so only the valid bit is reset).
  def bubble[T <: Data](gen: T): Valid[T] = {
    val w = Wire(Valid(gen))
    w := DontCare
    w.valid := false.B
    w
  }
  def sext(x: UInt): UInt = x.asSInt.pad(32).asUInt

  val regBits = log2Ceil(nregs)
  val pc = RegInit(0.U(32.W))
  val id = RegInit(bubble(new Fetched))
  val ex = RegInit(bubble(new Decoded(regBits)))
  val mem = RegInit(bubble(new Executed(regBits)))
  val wb = RegInit(bubble(new Retiring(regBits)))
  val regs = Mem(nregs, UInt(32.W))

  // Whether the instruction in stage s writes register r.
  def writes(s: Valid[Retiring], r: UInt) = s.valid && s.bits.rd === r && r =/= 0.U

  // IF
  io.imem.addr := pc

  // ID
  val inst = id.bits.instr
  val (op, _) = Opcode.safe(inst(6, 0))
  val funct3 = inst(14, 12)
  def reg(lsb: Int) = inst(lsb + regBits - 1, lsb)  // A register index field.
  val dec = Wire(new Decoded(regBits))
  dec.op := op
  dec.pc := id.bits.pc
  dec.rs1 := reg(15)
  dec.rs2 := reg(20)
  dec.rd := Mux(op.isOneOf(Op, OpImm, Load, Jal, Jalr, Lui, Auipc), reg(7), 0.U)
  dec.funct3 := funct3
  dec.alt := inst(30) && (op === Op || funct3 === 5.U)
  dec.zb := MuxCase(ZbOp.Base, ZbOp.encodings.map { case (pat, zb) => (inst === pat) -> zb })
  dec.imm := MuxLookup(op, sext(inst(31, 20)))(Seq(
    Store -> sext(Cat(inst(31, 25), inst(11, 7))),
    Branch -> sext(Cat(inst(31), inst(7), inst(30, 25), inst(11, 8), 0.U(1.W))),
    Lui -> Cat(inst(31, 12), 0.U(12.W)),
    Auipc -> Cat(inst(31, 12), 0.U(12.W)),
    Jal -> sext(Cat(inst(31), inst(19, 12), inst(20), inst(30, 21), 0.U(1.W)))))
  // The register file, with write-through of WB's write.
  def read(r: UInt) = Mux(r === 0.U, 0.U, Mux(writes(wb, r), wb.bits.result, regs(r)))
  dec.rs1Val := read(dec.rs1)
  dec.rs2Val := read(dec.rs2)
  val readsRs1 = op.isOneOf(Op, OpImm, Load, Store, Branch, Jalr)
  val readsRs2 = op.isOneOf(Op, Store, Branch)
  // Stall on any dependency on the instruction in EX (there's no forwarding from MEM).
  val stall = id.valid && ex.valid && ex.bits.rd =/= 0.U &&
    (readsRs1 && dec.rs1 === ex.bits.rd || readsRs2 && dec.rs2 === ex.bits.rd)

  // EX
  def forward(r: UInt, v: UInt) = Mux(writes(wb, r), wb.bits.result, v)
  val e = ex.bits
  val a = forward(e.rs1, e.rs1Val)
  val b = forward(e.rs2, e.rs2Val)
  val opB = Mux(e.op === Op, b, e.imm)
  val shamt = opB(4, 0)
  val alu = MuxLookup(e.funct3, 0.U)(Seq(
    0.U -> Mux(e.alt, a - opB, a + opB),
    1.U -> (a << shamt)(31, 0),
    2.U -> (a.asSInt < opB.asSInt),
    3.U -> (a < opB),
    4.U -> (a ^ opB),
    5.U -> Mux(e.alt, (a.asSInt >> shamt).asUInt, a >> shamt),
    6.U -> (a | opB),
    7.U -> (a & opB)))
  def bytes(x: UInt) = (0 until 4).map(i => x(8 * i + 7, 8 * i))  // Least significant first.
  val zbAlu = MuxLookup(e.zb, alu)(Seq(
    ZbOp.Sh1add -> ((a << 1)(31, 0) + opB),
    ZbOp.Sh2add -> ((a << 2)(31, 0) + opB),
    ZbOp.Sh3add -> ((a << 3)(31, 0) + opB),
    ZbOp.Andn -> (a & ~opB),
    ZbOp.Orn -> (a | ~opB),
    ZbOp.Xnor -> ~(a ^ opB),
    ZbOp.Clz -> PriorityEncoder(1.U(1.W) ## Reverse(a)),
    ZbOp.Ctz -> PriorityEncoder(1.U(1.W) ## a),
    ZbOp.Cpop -> PopCount(a),
    ZbOp.Max -> Mux(a.asSInt > opB.asSInt, a, opB),
    ZbOp.Maxu -> Mux(a > opB, a, opB),
    ZbOp.Min -> Mux(a.asSInt < opB.asSInt, a, opB),
    ZbOp.Minu -> Mux(a < opB, a, opB),
    ZbOp.SextB -> sext(a(7, 0)),
    ZbOp.SextH -> sext(a(15, 0)),
    ZbOp.ZextH -> a(15, 0),
    ZbOp.Rol -> a.rotateLeft(shamt),
    ZbOp.Ror -> a.rotateRight(shamt),
    ZbOp.OrcB -> Cat(bytes(a).reverse.map(byte => Fill(8, byte.orR))),
    ZbOp.Rev8 -> Cat(bytes(a))))
  val taken = MuxLookup(e.funct3, false.B)(Seq(
    0.U -> (a === b),
    1.U -> (a =/= b),
    4.U -> (a.asSInt < b.asSInt),
    5.U -> (a.asSInt >= b.asSInt),
    6.U -> (a < b),
    7.U -> (a >= b)))
  val jump = e.op.isOneOf(Jal, Jalr)
  val transfer = jump || e.op === Branch && taken  // Redirects fetch from MEM.
  val addr = a + e.imm  // Load/store address and JALR target.
  val target = Mux(e.op === Jalr, addr & ~1.U(32.W), e.pc + e.imm)

  // MEM
  val m = mem.bits
  val redirect = mem.valid && m.redirect  // Squashes the instructions in IF, ID and EX.
  val size = m.funct3(1, 0)
  io.dmem.addr := m.result
  io.dmem.wdata := MuxLookup(size, m.storeData)(Seq(0.U -> Fill(4, m.storeData(7, 0)), 1.U -> Fill(2, m.storeData(15, 0))))
  val lanes = MuxLookup(size, "b1111".U)(Seq(0.U -> "b0001".U, 1.U -> "b0011".U))
  io.dmem.wstrb := Mux(mem.valid && m.store, (lanes << m.result(1, 0))(3, 0), 0.U)
  val word = io.dmem.rdata >> (m.result(1, 0) ## 0.U(3.W))
  val loadData = MuxLookup(m.funct3, word)(Seq(
    0.U -> sext(word(7, 0)), 1.U -> sext(word(15, 0)), 4.U -> word(7, 0), 5.U -> word(15, 0)))

  // WB
  when(wb.valid && wb.bits.rd =/= 0.U) { regs(wb.bits.rd) := wb.bits.result }

  // Advance the pipeline, unless a load or store in MEM is waiting for the memory (which holds every stage).
  val hold = mem.valid && (m.load || m.store) && !io.dmem.ready
  when(!hold) {
    pc := Mux(redirect, m.target, Mux(stall, pc, pc + 4.U))
    when(redirect) { id.valid := false.B }
      .elsewhen(!stall) {
        id.valid := true.B
        id.bits.pc := pc
        id.bits.instr := io.imem.data
      }
    ex.valid := id.valid && !stall && !redirect
    ex.bits := dec
    mem.valid := ex.valid && !redirect
    mem.bits.rd := e.rd
    mem.bits.load := e.op === Load
    mem.bits.store := e.op === Store
    mem.bits.funct3 := e.funct3
    mem.bits.result := MuxCase(zbAlu, Seq(
      e.op.isOneOf(Load, Store) -> addr,
      jump -> (e.pc + 4.U),
      (e.op === Lui) -> e.imm,
      (e.op === Auipc) -> (e.pc + e.imm)))
    mem.bits.storeData := b
    mem.bits.redirect := transfer
    when(transfer) { mem.bits.target := target }
    wb.valid := mem.valid
    wb.bits.rd := m.rd
    wb.bits.result := Mux(m.load, loadData, m.result)
  }
  // END-CORE
}
// END-COMPONENT

/** riscv_dut (../SPEC.md "Interface"), RV32E: the memory ports' fields are ports named <port>_<field>. */
class RiscvDut extends RawModule {
  override def desiredName = "riscv_dut"
  val clk = IO(Input(Clock()))
  val reset = IO(Input(Bool()))
  val imem = IO(new ImemPort)
  val dmem = IO(new DmemPort)
  val core = withClockAndReset(clk, reset)(Module(new Riscv(nregs = 16)))
  imem <> core.io.imem
  dmem <> core.io.dmem
}

object Main extends App {
  _root_.circt.stage.ChiselStage.emitSystemVerilogFile(new RiscvDut, Array("--target-dir", args(0)),
    Array("-disable-all-randomization", "-default-layer-specialization=enable"))
}

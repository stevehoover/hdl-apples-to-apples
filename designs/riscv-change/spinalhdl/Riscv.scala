// The five-stage RV32I pipeline (../../riscv/SPEC.md) with Zba and Zbb, no forwarding from MEM, branches
// resolved in MEM and data-memory wait states, as changed by ../SPEC.md (RV32E at nregs = 16), in SpinalHDL, with its Pipeline API
// (spinal.lib.misc.pipeline): a CtrlLink per stage, StageLinks (the pipeline registers) between them, and Payloads
// that the builder carries (registered) from the stage that sets them to every later stage that reads them.
//> using scala 2.13.16
//> using dep com.github.spinalhdl::spinalhdl-core:1.15.1
//> using dep com.github.spinalhdl::spinalhdl-lib:1.15.1
//> using plugin com.github.spinalhdl::spinalhdl-idsl-plugin:1.15.1

// BEGIN-COMPONENT
import spinal.core._
import spinal.lib._
import spinal.lib.misc.pipeline._

case class ImemBus() extends Bundle with IMasterSlave {
  val addr = UInt(32 bits)
  val data = Bits(32 bits)
  override def asMaster(): Unit = { out(addr); in(data) }
}
case class DmemBus() extends Bundle with IMasterSlave {
  val addr = UInt(32 bits)
  val wstrb = Bits(4 bits)
  val wdata, rdata = Bits(32 bits)
  val ready = Bool()  // The access in progress completes.
  override def asMaster(): Unit = { out(addr, wstrb, wdata); in(rdata, ready) }
}

// BEGIN-CORE
object Opcode extends SpinalEnum {
  val LOAD, OP_IMM, AUIPC, STORE, OP, LUI, BRANCH, JALR, JAL = newElement()
  defaultEncoding = SpinalEnumEncoding("opcode")(LOAD -> 0x03, OP_IMM -> 0x13, AUIPC -> 0x17, STORE -> 0x23,
    OP -> 0x33, LUI -> 0x37, BRANCH -> 0x63, JALR -> 0x67, JAL -> 0x6f)
}
import Opcode._
// Zba/Zbb operations (NONE: a base instruction). SHADD shifts by funct3(2 downto 1); MIN/MAX are unsigned when
// funct3(0); ROR includes RORI.
object BitOp extends SpinalEnum {
  val NONE, SHADD, ANDN, ORN, XNOR, CLZ, CTZ, CPOP, MIN, MAX, SEXTB, SEXTH, ZEXTH, ROL, ROR, ORCB, REV8 = newElement()
  // Their encodings: funct7_rs2_rs1_funct3_rd_opcode.
  def encodings = Seq(
    SHADD -> M"0010000_-----_-----_010_-----_0110011", SHADD -> M"0010000_-----_-----_100_-----_0110011",
    SHADD -> M"0010000_-----_-----_110_-----_0110011",
    ANDN -> M"0100000_-----_-----_111_-----_0110011", ORN -> M"0100000_-----_-----_110_-----_0110011",
    XNOR -> M"0100000_-----_-----_100_-----_0110011",
    CLZ -> M"0110000_00000_-----_001_-----_0010011", CTZ -> M"0110000_00001_-----_001_-----_0010011",
    CPOP -> M"0110000_00010_-----_001_-----_0010011",
    SEXTB -> M"0110000_00100_-----_001_-----_0010011", SEXTH -> M"0110000_00101_-----_001_-----_0010011",
    MIN -> M"0000101_-----_-----_10-_-----_0110011", MAX -> M"0000101_-----_-----_11-_-----_0110011",
    ZEXTH -> M"0000100_00000_-----_100_-----_0110011",
    ROL -> M"0110000_-----_-----_001_-----_0110011", ROR -> M"0110000_-----_-----_101_-----_0-10011",
    ORCB -> M"0010100_00111_-----_101_-----_0010011", REV8 -> M"0110100_11000_-----_101_-----_0010011")
}
import BitOp._
// END-CORE

case class Riscv(nregs: Int = 32) extends Component {  // nregs: the register file's size.
  val io = new Bundle {
    val imem = master(ImemBus())
    val dmem = master(DmemBus())
  }
  // BEGIN-CORE
  val PC, IMM, SRC1, SRC2, RESULT, TARGET = Payload(UInt(32 bits))  // RESULT: ALU result, link or load/store address.
  val INSTR = Payload(Bits(32 bits))
  val OPCODE = Payload(Opcode())
  val regBits = log2Up(nregs)  // Register indices are narrowed to this.
  val RD = Payload(UInt(regBits bits)) // 0 for instructions that write no register.
  val ALT = Payload(Bool())      // SUB/SRA.
  val REDIRECT = Payload(Bool()) // A taken control transfer (to TARGET), decided in EX and redirecting from MEM.
  val BITOP = Payload(BitOp())

  val pipeline = new StageCtrlPipeline
  val stages = (0 to 4).map(pipeline.ctrl)
  val Seq(fetch, decode, execute, memory, writeback) = stages
  val regs = Mem(UInt(32 bits), nregs)
  val redirect = Bool()
  val target = UInt(32 bits)

  def sext(b: Bits) = b.asSInt.resize(32 bits).asUInt
  // Whether the instruction in a stage writes register r.
  def writes(stage: CtrlLink, r: UInt) = stage.isValid && stage(RD) === r && r =/= 0
  def fields(i: Bits) = (i(15, regBits bits).asUInt, i(20, regBits bits).asUInt, i(14 downto 12))  // rs1, rs2, funct3

  val fetcher = new fetch.Area {
    val pc = Reg(UInt(32 bits)) init 0
    io.imem.addr := pc
    up.valid := True
    PC := pc
    INSTR := io.imem.data
    when(down.isFiring) { pc := pc + 4 }
    when(redirect) { pc := target }
    terminateWhen(redirect)
  }

  val decoder = new decode.Area {
    val i = decode(INSTR)
    val (rs1, rs2, funct3) = fields(i)
    val op = Opcode()
    op.assignFromBits(i(6 downto 0))
    def oneOf(ops: Opcode.E*) = ops.map(op === _).orR
    OPCODE := op
    RD := oneOf(OP, OP_IMM, LOAD, JAL, JALR, LUI, AUIPC) ? i(7, regBits bits).asUInt | U(0, regBits bits)
    ALT := i(30) && (op === OP || funct3 === B"101")
    BITOP := NONE
    for ((e, encoding) <- BitOp.encodings) when(i === encoding) { BITOP := e }
    IMM := op.mux(
      STORE -> sext(i(31 downto 25) ## i(11 downto 7)),
      BRANCH -> sext(i(31) ## i(7) ## i(30 downto 25) ## i(11 downto 8) ## False),
      (LUI, AUIPC) -> (i(31 downto 12) ## B(0, 12 bits)).asUInt,
      JAL -> sext(i(31) ## i(19 downto 12) ## i(20) ## i(30 downto 21) ## False),
      default -> sext(i(31 downto 20)))
    // The register file, with write-through of WB's write.
    def read(r: UInt) = (r === 0) ? U(0, 32 bits) | (writes(writeback, r) ? writeback(RESULT) | regs.readAsync(r))
    SRC1 := read(rs1)
    SRC2 := read(rs2)
    // Stall on a dependency on the instruction in EX (there is no forwarding from MEM).
    val dependent = oneOf(OP, OP_IMM, LOAD, STORE, BRANCH, JALR) && writes(execute, rs1) ||
      oneOf(OP, STORE, BRANCH) && writes(execute, rs2)
    haltWhen(isValid && dependent)
    throwWhen(redirect)
  }

  val executer = new execute.Area {
    val (rs1, rs2, funct3) = fields(execute(INSTR))
    // Forwarding from WB, else the register file's value.
    for ((src, r) <- Seq(SRC1 -> rs1, SRC2 -> rs2))
      bypass(src) := writes(writeback, r) ? writeback(RESULT) | up(src)
    val (a, b, op, pc) = (execute(SRC1), execute(SRC2), execute(OPCODE), execute(PC))
    val opB = (op === OP) ? b | IMM
    val shamt = opB(4 downto 0)
    val alu = funct3.mux(
      0 -> (ALT ? (a - opB) | (a + opB)),
      1 -> (a |<< shamt),
      2 -> U(a.asSInt < opB.asSInt).resize(32),
      3 -> U(a < opB).resize(32),
      4 -> (a ^ opB),
      5 -> (ALT ? (a.asSInt >> shamt).asUInt | (a >> shamt)),
      6 -> (a | opB),
      default -> (a & opB))
    val less = funct3(0) ? (a < b) | (a.asSInt < b.asSInt)  // MIN/MAX.
    val bytes = a.asBits.subdivideIn(8 bits)
    val bitOp = BITOP.mux(
      NONE -> alu,
      SHADD -> ((a |<< funct3(2 downto 1).asUInt) + b),
      ANDN -> (a & ~b), ORN -> (a | ~b), XNOR -> (a ^ ~b),
      CLZ -> CountLeadingZeroes(a.asBits).resize(32), CTZ -> CountTrailingZeroes(a.asBits).resize(32),
      CPOP -> CountOne(a).resize(32),
      MIN -> (less ? a | b), MAX -> (less ? b | a),
      SEXTB -> sext(a(7 downto 0).asBits), SEXTH -> sext(a(15 downto 0).asBits), ZEXTH -> a(15 downto 0).resize(32),
      ROL -> a.rotateLeft(shamt), ROR -> a.rotateRight(shamt),
      ORCB -> Vec(bytes.map(_.orR #* 8)).asBits.asUInt, REV8 -> Vec(bytes.reverse).asBits.asUInt)
    val addr = a + IMM // Load/store address, JALR target.
    val taken = funct3.mux(
      0 -> (a === b),
      1 -> (a =/= b),
      4 -> (a.asSInt < b.asSInt),
      5 -> (a.asSInt >= b.asSInt),
      6 -> (a < b),
      default -> (a >= b))
    val jump = op === JAL || op === JALR
    REDIRECT := jump || op === BRANCH && taken
    TARGET := (op === JALR) ? (addr & ~U(1, 32 bits)) | (pc + IMM)
    throwWhen(redirect)
    RESULT := op.mux((LOAD, STORE) -> addr, (JAL, JALR) -> (pc + 4), LUI -> execute(IMM), AUIPC -> (pc + IMM),
      default -> bitOp)
  }

  val memAccess = new memory.Area {
    val (_, _, funct3) = fields(memory(INSTR))
    val (addr, data) = (up(RESULT), memory(SRC2).asBits)
    val size = funct3(1 downto 0)
    io.dmem.addr := addr
    redirect := isValid && memory(REDIRECT)
    target := memory(TARGET)
    // A load or store waiting for dmem holds every stage (each, so that no bubble collapses), over any stall.
    val waiting = isValid && (memory(OPCODE) === LOAD || memory(OPCODE) === STORE) && !io.dmem.ready
    stages.foreach(_.haltWhen(waiting))
    io.dmem.wdata := size.mux(0 -> data(7 downto 0) #* 4, 1 -> data(15 downto 0) #* 2, default -> data)
    io.dmem.wstrb := (isValid && memory(OPCODE) === STORE) ?
      (size.mux(0 -> B"0001", 1 -> B"0011", default -> B"1111") |<< addr(1 downto 0)) | B"0000"
    val word = io.dmem.rdata |>> (addr(1 downto 0) @@ U"000")
    bypass(RESULT) := (memory(OPCODE) === LOAD) ? funct3.mux(
      0 -> sext(word(7 downto 0)),
      1 -> sext(word(15 downto 0)),
      4 -> word(7 downto 0).asUInt.resize(32),
      5 -> word(15 downto 0).asUInt.resize(32),
      default -> word.asUInt) | up(RESULT)
  }

  val retire = new writeback.Area {
    regs.write(RD, RESULT, enable = isValid && RD =/= 0)
  }

  pipeline.build()
  // END-CORE
}
// END-COMPONENT

object Main extends App {
  // Device.NONE: the default device marks async-read memories `ram_style = "distributed"` (for Vivado), which
  // makes Yosys's iCE40 mapping (no distributed RAM) fail.
  SpinalConfig(targetDirectory = args(0), genLineComments = true, device = Device.NONE,
    defaultConfigForClockDomains = ClockDomainConfig(resetKind = SYNC))
    .withoutEnumString()  // (Enum-name registers are for simulation only.)
    .generateVerilog(Riscv(nregs = 16).setDefinitionName("riscv_dut").noIoPrefix())  // ../SPEC.md "Interface".
}

// The five-stage RV32I pipeline (../SPEC.md) in DFHDL, in its register-transfer (RT) domain.
//> using scala 3.8.4
//> using dep io.github.dfianthdl::dfhdl::0.23.3
//> using plugin io.github.dfianthdl:::dfhdl-plugin:0.23.3
//> using mainClass RiscvDut

// BEGIN-COMPONENT
import dfhdl.*
import dfhdl.hw.constraints.timing

// BEGIN-CORE
enum Opcode(val value: UInt[7] <> CONST) extends Encoded.Manual(7):
  case Load   extends Opcode(0x03)
  case OpImm  extends Opcode(0x13)
  case Auipc  extends Opcode(0x17)
  case Store  extends Opcode(0x23)
  case Op     extends Opcode(0x33)
  case Lui    extends Opcode(0x37)
  case Branch extends Opcode(0x63)
  case Jalr   extends Opcode(0x67)
  case Jal    extends Opcode(0x6f)
import Opcode.*

// Pipeline register payloads, named for the stage they feed. `rd` is 0 for instructions that write no register.
case class Fetched(pc: UInt[32] <> VAL, instr: Bits[32] <> VAL) extends Struct
case class Decoded(
    op: Opcode <> VAL, pc: UInt[32] <> VAL, imm: UInt[32] <> VAL, rs1_val: UInt[32] <> VAL, rs2_val: UInt[32] <> VAL,
    rd: UInt[5] <> VAL, rs1: UInt[5] <> VAL, rs2: UInt[5] <> VAL, funct3: UInt[3] <> VAL,
    alt: Bit <> VAL // SUB/SRA.
) extends Struct
case class Executed(  // result: the ALU result, link address or load/store address.
    rd: UInt[5] <> VAL, load: Bit <> VAL, store: Bit <> VAL, funct3: UInt[3] <> VAL, result: UInt[32] <> VAL,
    store_data: UInt[32] <> VAL
) extends Struct
case class Retiring(rd: UInt[5] <> VAL, result: UInt[32] <> VAL) extends Struct
// END-CORE

class Riscv extends RTDesign:
  val imem_addr  = UInt(32) <> OUT
  val imem_data  = Bits(32) <> IN
  val dmem_addr  = UInt(32) <> OUT
  val dmem_wstrb = Bits(4)  <> OUT
  val dmem_wdata = Bits(32) <> OUT
  val dmem_rdata = Bits(32) <> IN
  // BEGIN-CORE
  // Only the PC and the stages' valid bits are reset. (Registers without `init` would be held during reset, an
  // enable on every flop, and a struct register's `init` can't leave fields unreset, so the payloads and the
  // register file are in a domain outside the reset, written from a region of it.)
  val pc = UInt(32) <> VAR.REG init 0
  val id_valid, ex_valid, mem_valid, wb_valid = Bit <> VAR.REG init 0
  @timing.related(this, includeReset = false) @hw.annotation.flattenMode.transparent
  val noReset = new RTDomain:
    val id   = Fetched <> VAR.REG
    val ex   = Decoded <> VAR.REG
    val mem  = Executed <> VAR.REG
    val wb   = Retiring <> VAR.REG
    val regs = UInt(32) X 32 <> VAR.REG
  import noReset.*

  // IF
  imem_addr := pc

  // ID
  val i      = id.instr
  val op     = i(6, 0).as(Opcode)
  val funct3 = i(14, 12).uint
  val rs1    = i(19, 15).uint
  val rs2    = i(24, 20).uint
  val readsRs1, readsRs2, writesRd = Boolean <> VAR
  readsRs1 := op == Op || op == OpImm || op == Load || op == Store || op == Branch || op == Jalr
  readsRs2 := op == Op || op == Store || op == Branch
  writesRd := op == Op || op == OpImm || op == Load || op == Jal || op == Jalr || op == Lui || op == Auipc
  val sign   = i(31, 31)
  val imm: UInt[32] <> VAL = op match
    case Store       => (sign.repeat(20), i(31, 25), i(11, 7)).toBits.uint
    case Branch      => (sign.repeat(20), i(7, 7), i(30, 25), i(11, 8), b"0").toBits.uint
    case Lui | Auipc => (i(31, 12), h"000").toBits.uint
    case Jal         => (sign.repeat(12), i(19, 12), i(20, 20), i(30, 21), b"0").toBits.uint
    case _           => (sign.repeat(20), i(31, 20)).toBits.uint
  // The register file, with write-through of WB's write. (A Scala function, inlined at each call: a `def` over
  // DFHDL values must be a DFHDL method, which compiles to a design instance.)
  val read = (r: UInt[5] <> VAL) => if (r == 0) d"32'0" else if (wb_valid && wb.rd == r) wb.result else regs(r)
  val dec = Decoded(
    op = op, pc = id.pc, imm = imm, rs1_val = read(rs1), rs2_val = read(rs2),
    rd = writesRd.sel(i(11, 7).uint, d"5'0"), rs1 = rs1, rs2 = rs2,
    funct3 = funct3, alt = i(30) && (op == Op || funct3 == 5)
  )
  val stall = id_valid && ex_valid && ex.op == Load && ex.rd != 0 &&
    (readsRs1 && rs1 == ex.rd || readsRs2 && rs2 == ex.rd)

  // EX
  // Forwarding.
  val a, b = UInt(32) <> VAR
  for ((x, r, v) <- Seq((a, ex.rs1, ex.rs1_val), (b, ex.rs2, ex.rs2_val)))
    if (mem_valid && mem.rd == r && r != 0) x := mem.result
    else if (wb_valid && wb.rd == r && r != 0) x := wb.result
    else x := v
  val opB   = if (ex.op == Op) b else ex.imm
  val shamt = opB(4, 0)
  val alu: UInt[32] <> VAL = ex.funct3 match
    case 0 => ex.alt.sel(a - opB, a + opB)
    case 1 => a << shamt
    case 2 => (a.bits.sint < opB.bits.sint).toUInt(32)
    case 3 => (a < opB).toUInt(32)
    case 4 => a ^ opB
    case 5 => ex.alt.sel((a.bits.sint >> shamt).bits.uint, a >> shamt)
    case 6 => a | opB
    case _ => a & opB
  val taken: Boolean <> VAL = ex.funct3 match
    case 0 => a == b
    case 1 => a != b
    case 4 => a.bits.sint < b.bits.sint
    case 5 => a.bits.sint >= b.bits.sint
    case 6 => a < b
    case _ => a >= b
  val jump     = ex.op == Jal || ex.op == Jalr
  val redirect = ex_valid && (jump || ex.op == Branch && taken)
  val addr     = a + ex.imm // Load/store address and JALR target.
  val target   = if (ex.op == Jalr) (addr(31, 1), b"0").toBits.uint else ex.pc + ex.imm
  val result = UInt(32) <> VAR // (Assigned, as an `else alu` branch crashes the compiler: see the README.)
  if (ex.op == Load || ex.op == Store) result := addr
  else if (jump) result := ex.pc + 4
  else if (ex.op == Lui) result := ex.imm
  else if (ex.op == Auipc) result := ex.pc + ex.imm
  else result := alu

  // MEM
  val size  = mem.funct3(1, 0)
  val lanes = mem.result(1, 0)
  dmem_addr := mem.result
  dmem_wdata := size match
    case 0 => mem.store_data(7, 0).bits.repeat(4)
    case 1 => mem.store_data(15, 0).bits.repeat(2)
    case _ => mem.store_data.bits
  dmem_wstrb := (if (!(mem_valid && mem.store)) b"0000"
                 else if (size == 0) b"0001" << lanes
                 else if (size == 1) b"0011" << lanes
                 else b"1111")
  val word = dmem_rdata >> (lanes, b"000").toBits.uint
  val load_data: UInt[32] <> VAL = mem.funct3 match
    case 0 => (word(7, 7).repeat(24), word(7, 0)).toBits.uint
    case 1 => (word(15, 15).repeat(16), word(15, 0)).toBits.uint
    case 4 => word(7, 0).uint.resize(32)
    case 5 => word(15, 0).uint.resize(32)
    case _ => word.uint

  // Advance the pipeline.
  pc.din := (if (redirect) target else if (stall) pc else pc + 4)
  if (redirect) id_valid.din := 0
  else if (!stall) id_valid.din := 1
  ex_valid.din  := id_valid && !stall && !redirect
  mem_valid.din := ex_valid
  wb_valid.din  := mem_valid
  val advance = new noReset.RTRegion:
    if (!stall && !redirect) id.din := Fetched(pc, imem_data)
    ex.din  := dec
    mem.din := Executed(ex.rd, ex.op == Load, ex.op == Store, ex.funct3, result, b)
    wb.din  := Retiring(mem.rd, mem.load.sel(load_data, mem.result))
    if (wb_valid && wb.rd != 0) regs(wb.rd).din := wb.result
  // END-CORE
end Riscv
// END-COMPONENT

/** riscv_dut (../SPEC.md "Interface"): the core, its reset port named `reset`. */
@hw.annotation.top @hw.annotation.setName("riscv_dut") @timing.reset(portName = "reset")
class RiscvDut extends Riscv

// The five-stage RV32I (or RV32E) pipeline with Zba and Zbb (../riscv/SPEC.md, as changed by ../SPEC.md) in DFHDL, in
// its register-transfer (RT) domain.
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
// The Zba/Zbb operations (`Base`: an RV32I instruction). `rori` is `Ror` (its amount the immediate's low bits).
enum ZbOp extends Encoded:
  case Base, Sh1add, Sh2add, Sh3add, Andn, Orn, Xnor, Clz, Ctz, Cpop, Max, Maxu, Min, Minu, SextB, SextH, ZextH,
    Rol, Ror, OrcB, Rev8
import ZbOp.*

case class Fetched(pc: UInt[32] <> VAL, instr: Bits[32] <> VAL) extends Struct
// END-CORE

// `nregs`, the register file's size (32: RV32I; 16: RV32E), is a Scala (elaboration-time) parameter, as 0.23.3 can't
// size a struct field from an `Int <> CONST` one (see the toolchain README).
class Riscv(val nregs: Int = 32) extends RTDesign:
  val imem_addr  = UInt(32) <> OUT
  val imem_data  = Bits(32) <> IN
  val dmem_addr  = UInt(32) <> OUT
  val dmem_wstrb = Bits(4)  <> OUT
  val dmem_wdata = Bits(32) <> OUT
  val dmem_rdata = Bits(32) <> IN
  val dmem_ready = Bit      <> IN
  // BEGIN-CORE
  val idxW: Int = clog2(nregs) // Register indices' width.
  // Pipeline register payloads, named for the stage they feed. `rd` is 0 for instructions that write no register.
  case class Decoded(
      op: Opcode <> VAL, pc: UInt[32] <> VAL, imm: UInt[32] <> VAL, rs1_val: UInt[32] <> VAL, rs2_val: UInt[32] <> VAL,
      rd: UInt[idxW.type] <> VAL, rs1: UInt[idxW.type] <> VAL, rs2: UInt[idxW.type] <> VAL, funct3: UInt[3] <> VAL,
      alt: Bit <> VAL, // SUB/SRA.
      zb: ZbOp <> VAL
  ) extends Struct
  case class Executed(  // result: the ALU result, link address or load/store address.
      rd: UInt[idxW.type] <> VAL, load: Bit <> VAL, store: Bit <> VAL, funct3: UInt[3] <> VAL,
      result: UInt[32] <> VAL, store_data: UInt[32] <> VAL, target: UInt[32] <> VAL // (A control transfer's.)
  ) extends Struct
  case class Retiring(rd: UInt[idxW.type] <> VAL, result: UInt[32] <> VAL) extends Struct

  // Only the control state (the PC, the stages' valid bits and the redirect) is reset. (Registers without `init`
  // would be held during reset, an enable on every flop, and a struct register's `init` can't leave fields unreset,
  // so the payloads and the register file are in a domain outside the reset, written from a region of it.)
  val pc = UInt(32) <> VAR.REG init 0
  val id_valid, ex_valid, mem_valid, wb_valid = Bit <> VAR.REG init 0
  val redirect = Bit <> VAR.REG init 0 // MEM holds a taken control transfer (to `mem.target`).
  @timing.related(this, includeReset = false) @hw.annotation.flattenMode.transparent
  val noReset = new RTDomain:
    val id   = Fetched <> VAR.REG
    val ex   = Decoded <> VAR.REG
    val mem  = Executed <> VAR.REG
    val wb   = Retiring <> VAR.REG
    val regs = UInt(32) X nregs <> VAR.REG
  import noReset.*

  // IF
  imem_addr := pc

  // ID
  val i      = id.instr
  val op     = i(6, 0).as(Opcode)
  val funct3 = i(14, 12).uint
  val reg    = (lsb: Int) => i(lsb + idxW - 1, lsb).uint // A register index field (its low bits for RV32E).
  val rs1    = reg(15)
  val rs2    = reg(20)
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
  //       funct7  rs2   rs1   f3  rd    opcode
  val zb: ZbOp <> VAL = i match
    case b"0010000_?????_?????_010_?????_0110011" => Sh1add
    case b"0010000_?????_?????_100_?????_0110011" => Sh2add
    case b"0010000_?????_?????_110_?????_0110011" => Sh3add
    case b"0100000_?????_?????_111_?????_0110011" => Andn
    case b"0100000_?????_?????_110_?????_0110011" => Orn
    case b"0100000_?????_?????_100_?????_0110011" => Xnor
    case b"0110000_00000_?????_001_?????_0010011" => Clz
    case b"0110000_00001_?????_001_?????_0010011" => Ctz
    case b"0110000_00010_?????_001_?????_0010011" => Cpop
    case b"0000101_?????_?????_110_?????_0110011" => Max
    case b"0000101_?????_?????_111_?????_0110011" => Maxu
    case b"0000101_?????_?????_100_?????_0110011" => Min
    case b"0000101_?????_?????_101_?????_0110011" => Minu
    case b"0110000_00100_?????_001_?????_0010011" => SextB
    case b"0110000_00101_?????_001_?????_0010011" => SextH
    case b"0000100_00000_?????_100_?????_0110011" => ZextH
    case b"0110000_?????_?????_001_?????_0110011" => Rol
    case b"0110000_?????_?????_101_?????_0?10011" => Ror // ror, rori
    case b"0010100_00111_?????_101_?????_0010011" => OrcB
    case b"0110100_11000_?????_101_?????_0010011" => Rev8
    case _                                         => Base
  // The register file, with write-through of WB's write. (A Scala function, inlined at each call: a `def` over
  // DFHDL values must be a DFHDL method, which compiles to a design instance.)
  val read = (r: UInt[idxW.type] <> VAL) => if (r == 0) d"32'0" else if (wb_valid && wb.rd == r) wb.result else regs(r)
  val dec = Decoded(
    op = op, pc = id.pc, imm = imm, rs1_val = read(rs1), rs2_val = read(rs2),
    rd = writesRd.sel(reg(7), d"$idxW'0"), rs1 = rs1, rs2 = rs2,
    funct3 = funct3, alt = i(30) && (op == Op || funct3 == 5), zb = zb
  )
  val stall = id_valid && ex_valid && ex.rd != 0 &&
    (readsRs1 && rs1 == ex.rd || readsRs2 && rs2 == ex.rd)

  // EX
  // Forwarding (from WB only: the stall covers a dependency on MEM).
  val a, b = UInt(32) <> VAR
  for ((x, r, v) <- Seq((a, ex.rs1, ex.rs1_val), (b, ex.rs2, ex.rs2_val)))
    if (wb_valid && wb.rd == r && r != 0) x := wb.result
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
  val clz, ctz = UInt(6) <> VAR // (32 for 0.)
  clz := 32
  for (k <- 0 until 32) if (a(k)) clz := 31 - k
  ctz := 32
  for (k <- 31 to 0 by -1) if (a(k)) ctz := k
  val cpop = (0 until 32).map(k => a(k).toUInt(6)).reduce(_ + _)
  val taken: Boolean <> VAL = ex.funct3 match
    case 0 => a == b
    case 1 => a != b
    case 4 => a.bits.sint < b.bits.sint
    case 5 => a.bits.sint >= b.bits.sint
    case 6 => a < b
    case _ => a >= b
  val jump     = ex.op == Jal || ex.op == Jalr
  val addr     = a + ex.imm // Load/store address and JALR target.
  val target   = if (ex.op == Jalr) (addr(31, 1), b"0").toBits.uint else ex.pc + ex.imm
  val result = UInt(32) <> VAR // (Assigned, as a `case Base => alu` branch crashes the compiler: see the README.)
  if (ex.op == Load || ex.op == Store) result := addr
  else if (jump) result := ex.pc + 4
  else if (ex.op == Lui) result := ex.imm
  else if (ex.op == Auipc) result := ex.pc + ex.imm
  else ex.zb match
    case Base   => result := alu
    case Sh1add => result := (a << 1) + opB
    case Sh2add => result := (a << 2) + opB
    case Sh3add => result := (a << 3) + opB
    case Andn   => result := a & ~opB
    case Orn    => result := a | ~opB
    case Xnor   => result := ~(a ^ opB)
    case Clz    => result := clz.resize(32)
    case Ctz    => result := ctz.resize(32)
    case Cpop   => result := cpop.resize(32)
    case Max    => result := (a.bits.sint < opB.bits.sint).sel(opB, a)
    case Maxu   => result := (a < opB).sel(opB, a)
    case Min    => result := (a.bits.sint < opB.bits.sint).sel(a, opB)
    case Minu   => result := (a < opB).sel(a, opB)
    case SextB  => result := (a(7, 7).repeat(24), a(7, 0)).toBits.uint
    case SextH  => result := (a(15, 15).repeat(16), a(15, 0)).toBits.uint
    case ZextH  => result := a(15, 0).resize(32)
    case Rol    => result := (a << shamt) | (a >> (d"5'0" - shamt))
    case Ror    => result := (a >> shamt) | (a << (d"5'0" - shamt))
    case OrcB   => result := ((a(31, 24) != 0).sel(h"ff", h"00"), (a(23, 16) != 0).sel(h"ff", h"00"),
                               (a(15, 8) != 0).sel(h"ff", h"00"), (a(7, 0) != 0).sel(h"ff", h"00")).toBits.uint
    case Rev8   => result := (a(7, 0), a(15, 8), a(23, 16), a(31, 24)).toBits.uint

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
  // The whole pipeline holds while a load or store waits for the memory (over any stall or redirect).
  val hold = mem_valid && (mem.load || mem.store) && !dmem_ready

  // Advance the pipeline.
  if (!hold)
    pc.din := (if (redirect) mem.target else if (stall) pc else pc + 4)
    if (redirect) id_valid.din := 0
    else if (!stall) id_valid.din := 1
    ex_valid.din  := id_valid && !stall && !redirect
    mem_valid.din := ex_valid && !redirect
    redirect.din  := ex_valid && !redirect && (jump || ex.op == Branch && taken)
    wb_valid.din  := mem_valid
  val advance = new noReset.RTRegion:
    if (!hold)
      if (!stall && !redirect) id.din := Fetched(pc, imem_data)
      ex.din  := dec
      mem.din := Executed(ex.rd, ex.op == Load, ex.op == Store, ex.funct3, result, b, target)
      wb.din  := Retiring(mem.rd, mem.load.sel(load_data, mem.result))
    if (wb_valid && wb.rd != 0) regs(wb.rd).din := wb.result
  // END-CORE
end Riscv
// END-COMPONENT

/** riscv_dut (../SPEC.md "Interface"): the RV32E core, its reset port named `reset`. */
@hw.annotation.top @hw.annotation.setName("riscv_dut") @timing.reset(portName = "reset")
class RiscvDut extends Riscv(nregs = 16)

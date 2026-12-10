// core_jpeg's jpeg_dqt: the quantization tables (DQT segments' bodies, written into a 4 x 64-byte Mem) and a two-stage
// pipeline that dequantizes each coefficient (times its table's entry, read from the Mem in the first stage) and moves
// it from zig-zag order to its row-major position in the block.

// BEGIN-COMPONENT
import chisel3._
import chisel3.util._

// BEGIN-CORE
// BEGIN-STITCH
class TableByte extends Bundle {
  val data = UInt(8.W)
  val last = Bool()
}

class JpegDqt extends Module {
  val img = IO(Input(new Image))              // Its start drops the coefficients in flight.
  val cfg = IO(Flipped(Valid(new TableByte))) // A DQT segment's body: per table, its number then 64 entries.
  val in = IO(Flipped(new CoeffPort))         // Zig-zag order (space: out's, with no block end in flight).
  val out = IO(new CoeffPort)                 // Row-major.
  // END-STITCH

  // Zig-zag order (T.81 Figure 5): the k-th coefficient's row-major position is zigzag(k). The scan runs along the
  // anti-diagonals (row + column = d), down-left on odd ones and up-right on even ones.
  val zigzag = for (d <- 0 until 15; i <- 0 until 8 if d - i >= 0 && d - i < 8)
    yield if (d % 2 == 1) i * 8 + d - i else (d - i) * 8 + i

  // The tables: a segment's bytes are numbered from its first table's number (0xFF), as the original does, so that a
  // second table in the same segment overwrites the first's.
  val tables = Mem(256, UInt(8.W))
  val cfgIdx = RegInit(0xFF.U(8.W))
  val cfgTable = Reg(UInt(2.W))
  when(cfg.valid) { cfgIdx := Mux(cfg.bits.last, 0xFF.U, cfgIdx + 1.U) }
  when(cfg.valid && cfgIdx === 0xFF.U) { cfgTable := cfg.bits.data(1, 0) }
  when(cfg.valid && cfgIdx =/= 0xFF.U) { tables(cfgTable ## cfgIdx(5, 0)) := cfg.bits.data }

  // Stage 1: the coefficient, and its table's entry (by its block's kind: Y, Cb or Cr; end-of-image blocks use table
  // 0) read from the Mem.
  val kind = in.coeff.bits.id.kind
  val table = Mux(kind === BlockKind.Eoi, 0.U, img.tables(kind.asUInt))
  val valid1 = RegNext(in.coeff.valid && !img.start, false.B)
  val coeff1 = RegEnable(in.coeff.bits, in.coeff.valid)
  val entry1 = RegEnable(tables(table ## in.coeff.bits.idx), in.coeff.valid)
  val eob = ShiftRegisters(in.eob, 2, false.B, true.B) // Per stage.

  // Stage 2: the dequantized coefficient at its position.
  val coeff2 = Wire(new Coeff)
  coeff2.data := (coeff1.data * entry1)(15, 0)
  coeff2.idx := VecInit(zigzag.map(_.U(6.W)))(coeff1.idx)
  coeff2.id := coeff1.id
  out.coeff.valid := RegNext(valid1 && !img.start, false.B)
  out.coeff.bits := RegEnable(coeff2, valid1)
  out.eob := eob(1)
  in.space := out.space && !eob.reduce(_ || _)
  // END-CORE
}
// END-COMPONENT

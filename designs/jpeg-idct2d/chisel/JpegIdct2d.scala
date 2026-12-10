// core_jpeg's 2-D IDCT, jpeg_idct (../SPEC.md), in Chisel. Dequantized coefficients arrive one at a time, by
// position in their 8x8 block, and each block's 64 results leave in column-major order with the block's id:
//
//   coefficients -> BlockBuffer (4 blocks)  -> JpegIdct (rows)    -> BlockBuffer (2 blocks, read by column)
//                -> JpegIdct (columns)      -> results, with the block's id from a Queue of eight
//
// One BlockBuffer generator (a Module whose Scala parameters are the width, block count, read direction and
// whether unwritten values read as 0) serves as both the input buffer and the transpose buffer, its interface a
// Decoupled input and a Valid output of four-value rows. Its four banks are Mems with a registered read, held while
// idle (Chisel's SyncReadMem, as firtool lowers it, registers the address instead, so it can't hold its read, and a
// read of an address being written gets the new value, even with SyncReadMem.ReadFirst). An image start resets the
// buffers (withReset), since it clears exactly their control state. JpegIdct is the jpeg-idct design's
// (JpegIdct.scala), instantiated for rows and columns; the id FIFO is chisel3.util.Queue (its fullness a flag beside
// its pointers, not a wrap bit). Reset clears only control state: states, pointers, valids and the input buffer's
// written-coefficient bits.
//> using scala 2.13.18
//> using dep org.chipsalliance::chisel:7.17.0
//> using plugin org.chipsalliance:::chisel-plugin:7.17.0

// BEGIN-COMPONENT
import chisel3._
import chisel3.util._

class JpegIdct2d extends RawModule with ImplicitClock with ImplicitReset {
  override def desiredName = "jpeg_idct"
  val clk_i = IO(Input(Clock()))
  val rst_i, img_start_i, img_end_i, inport_valid_i, inport_eob_i, outport_accept_i = IO(Input(Bool()))
  val inport_data_i = IO(Input(SInt(16.W)))
  val inport_idx_i = IO(Input(UInt(6.W)))   // The coefficient's position in the block, row-major.
  val inport_id_i = IO(Input(UInt(32.W)))   // The block's id, taken at its end.
  val inport_accept_o, outport_valid_o = IO(Output(Bool()))
  val outport_data_o = IO(Output(SInt(32.W)))
  val outport_idx_o = IO(Output(UInt(6.W))) // Of the result, row-major (results leave column by column).
  val outport_id_o = IO(Output(UInt(32.W)))
  override protected def implicitClock = clk_i
  override protected def implicitReset = rst_i

  // BEGIN-CORE
  // The pipeline: coefficients to rows to columns.
  // BEGIN-STITCH
  def idct(inWidth: Int, outShift: Int, transposed: Boolean, in: Valid[Row]) = {
    val idct = Module(new JpegIdct(inWidth, outShift, transposed))
    idct.clk_i := clk_i
    idct.rst_i := rst_i
    idct.img_start_i := img_start_i
    idct.img_end_i := false.B
    idct.inport_valid_i := in.valid
    Seq(idct.inport_data0_i, idct.inport_data1_i, idct.inport_data2_i, idct.inport_data3_i).zip(in.bits.data)
      .foreach { case (port, data) => port := data }
    idct.inport_idx_i := in.bits.idx
    idct
  }
  val (blocks, transpose) = withReset(rst_i || img_start_i) {
    (Module(new BlockBuffer(16, 4, sparse = true)), Module(new BlockBuffer(32, 2, transpose = true)))
  }
  blocks.in.valid := inport_valid_i
  blocks.in.bits.data := inport_data_i
  blocks.in.bits.idx := inport_idx_i
  blocks.last := inport_eob_i
  blocks.outReady := outport_accept_i
  inport_accept_o := blocks.in.ready
  val rows = idct(16, 11, transposed = false, blocks.out)
  transpose.in.valid := rows.outport_valid_o // (Never full: it drains as fast as it fills.)
  transpose.in.bits.data := rows.outport_data_o
  transpose.in.bits.idx := rows.outport_idx_o
  transpose.last := rows.outport_valid_o && rows.outport_idx_o === 63.U
  transpose.outReady := true.B
  val cols = idct(32, 15, transposed = true, transpose.out)
  outport_valid_o := cols.outport_valid_o
  outport_data_o := cols.outport_data_o
  outport_idx_o := cols.outport_idx_o
  val ids = Wire(Decoupled(UInt(32.W)))
  ids.bits := inport_id_i
  val id = Queue(ids, 8, flush = Some(img_start_i))
  outport_id_o := id.bits
  // END-STITCH

  // Block ids, from each block's end of input to its last result. Ends of blocks the input buffer doesn't accept
  // are pushed too, as in the original (but none during an image start, which Queue would write); when it's empty,
  // its output is whatever its read pointer addresses.
  ids.valid := inport_eob_i && !img_start_i
  id.ready := outport_valid_o && outport_idx_o === 63.U
  // END-CORE
}

// Blocks of 64 values, written one at a time by row-major position and read four per cycle, a row (or transposed,
// a column) every eight cycles, in the order JpegIdct takes them (out.bits.idx 0-7): even-numbered values of the
// row at indexes 0, 2, 5 and 7, odd-numbered at 1, 3, 4 and 6. The blocks (a power of 2) are written and read in
// turn: a block is complete at `last`, and its read-out (two cycles after it's complete and outReady, then 64
// cycles) frees it. If sparse, values not written since the block was last read out read as 0.
// BEGIN-CORE
object BufferState extends ChiselEnum { val Idle, Setup, Active = Value }

// BEGIN-STITCH
class Row(w: Int) extends Bundle {
  val data = Vec(4, SInt(w.W))
  val idx = UInt(3.W)
}

class BlockBuffer(w: Int, blocks: Int, transpose: Boolean = false, sparse: Boolean = false) extends Module {
  val in = IO(Flipped(Decoupled(new Bundle { val data = SInt(w.W); val idx = UInt(6.W) }))) // Ready: not complete.
  val last = IO(Input(Bool()))     // Completes the block being written, if in.ready.
  val outReady = IO(Input(Bool())) // Checked before each block's read-out.
  val out = IO(Valid(new Row(w)))
  // END-STITCH
  import BufferState._

  // Bank k holds values 2k and 2k+1 of each row (transposed: of each column), so that a cycle reads one from each.
  // A value's address in its bank: its block, then its row (column) and which of the pair it is.
  def bank(idx: UInt) = if (transpose) idx(5, 4) else idx(2, 1)
  def offset(idx: UInt) = if (transpose) idx(3, 0) else idx(5, 3) ## idx(0)
  // The value bank k outputs at read-out position pos (row or column pos(5, 3), index pos(2, 0)).
  def value(pos: UInt, k: Int) = {
    val odd = pos(0) ^ pos(2)
    if (transpose) k.U(2.W) ## odd ## pos(5, 3) else pos(5, 3) ## k.U(2.W) ## odd
  }

  // Blocks complete and not yet read out, and the blocks being written and read.
  val state = RegInit(Idle)
  val complete = RegInit(VecInit.fill(blocks)(false.B))
  val wrBlk, rdBlk = RegInit(0.U(log2Ceil(blocks).W))
  val rdPos = RegInit(0.U(6.W))
  val rdDone = state === Active && rdPos === 63.U
  in.ready := !complete(wrBlk)
  when(last && in.ready) {
    complete(wrBlk) := true.B
    wrBlk := wrBlk + 1.U
  }
  when(rdDone) {
    complete(rdBlk) := false.B
    rdBlk := rdBlk + 1.U
  }
  switch(state) {
    is(Idle) { when(complete(rdBlk) && outReady) { state := Setup } }
    is(Setup) { state := Active }
    is(Active) {
      rdPos := rdPos + 1.U
      when(rdPos === 63.U) { state := Idle }
    }
  }
  out.valid := state === Active
  out.bits.idx := rdPos(2, 0)

  // The banks, read (while reading a block) a cycle ahead: in Setup the first position, then each next one.
  val banks = Seq.fill(4)(Mem(blocks * 16, SInt(w.W)))
  for ((mem, k) <- banks.zipWithIndex)
    when(in.fire && bank(in.bits.idx) === k.U) { mem(wrBlk ## offset(in.bits.idx)) := in.bits.data }
  val reading = state =/= Idle
  val rdNext = rdPos + (state === Active)
  val data = banks.map(mem => RegEnable(mem(rdBlk ## offset(value(rdNext, 0))), reading))

  if (sparse) {
    // Which values each block has had written since its last read-out, read alongside the banks.
    val written = RegInit(VecInit.fill(blocks, 64)(false.B))
    when(rdDone) { written(rdBlk) := VecInit.fill(64)(false.B) }
    when(in.fire) { written(wrBlk)(in.bits.idx) := true.B }
    val read = (0 until 4).map(k => RegEnable(written(rdBlk)(value(rdNext, k)), reading))
    out.bits.data := VecInit(data.zip(read).map { case (d, ok) => Mux(ok, d, 0.S) })
  } else out.bits.data := VecInit(data)
  // END-CORE
}
// END-COMPONENT

object Main extends App {
  _root_.circt.stage.ChiselStage.emitSystemVerilogFile(new JpegIdct2d, Array("--target-dir", args(0)),
    Array("-disable-all-randomization", "-strip-debug-info", "-default-layer-specialization=enable"))
}

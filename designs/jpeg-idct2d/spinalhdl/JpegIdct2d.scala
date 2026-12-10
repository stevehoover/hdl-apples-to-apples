// core_jpeg's 2-D IDCT, jpeg_idct (../SPEC.md), in SpinalHDL. Dequantized coefficients arrive one at a time, by
// position in their 8x8 block, and each block's 64 results leave in column-major order with the block's id:
//
//   coefficients -> BlockBuffer (4 blocks)  -> JpegIdct (rows)    -> BlockBuffer (2 blocks, read by column)
//                -> JpegIdct (columns)      -> results, with the block's id from a StreamFifo of eight
//
// One BlockBuffer component (a case class whose Scala parameters are the width, block count, read direction and
// whether unwritten values read as 0) serves as both the input buffer and the transpose buffer, its interface a
// Stream of values in and a Flow of four-value rows out. Its four banks are Mems read by readSync with an enable, so
// the read holds while idle. An image start resets the buffers (a ResetArea adding it to the reset), since it
// clears exactly their control state. JpegIdct is the jpeg-idct design's (JpegIdct.scala), instantiated for rows
// and columns; the id FIFO is spinal.lib's StreamFifo. Like jpeg-input, the ports are the component's own vals and
// the clock domain's wires are renamed clk_i and rst_i (synchronous, by SpinalConfig). Reset clears only control
// state: states, pointers, valids and the input buffer's written-coefficient bits.
//> using scala 2.13.16
//> using dep com.github.spinalhdl::spinalhdl-core:1.15.1
//> using dep com.github.spinalhdl::spinalhdl-lib:1.15.1
//> using plugin com.github.spinalhdl::spinalhdl-idsl-plugin:1.15.1

// BEGIN-COMPONENT
import spinal.core._
import spinal.lib._

case class JpegIdct2d() extends Component {
  setDefinitionName("jpeg_idct")
  ClockDomain.current.renamePulledWires(clock = "clk_i", reset = "rst_i")
  val img_start_i, img_end_i, inport_valid_i = in(Bool())
  val inport_data_i = in(SInt(16 bits))
  val inport_idx_i = in(UInt(6 bits))   // The coefficient's position in the block, row-major.
  val inport_eob_i = in(Bool())
  val inport_id_i = in(Bits(32 bits))   // The block's id, taken at its end.
  val outport_accept_i = in(Bool())
  val inport_accept_o, outport_valid_o = out(Bool())
  val outport_data_o = out(SInt(32 bits))
  val outport_idx_o = out(UInt(6 bits)) // Of the result, row-major (results leave column by column).
  val outport_id_o = out(Bits(32 bits))

  // BEGIN-CORE
  // The pipeline: coefficients to rows to columns.
  // BEGIN-STITCH
  def idct(inWidth: Int, outShift: Int, transposed: Boolean, rows: Flow[Row]) = {
    val idct = JpegIdct(inWidth, outShift, transposed)
    idct.img_start_i := img_start_i
    idct.img_end_i := False
    idct.inport_valid_i := rows.valid
    Seq(idct.inport_data0_i, idct.inport_data1_i, idct.inport_data2_i, idct.inport_data3_i).zip(rows.data)
      .foreach { case (port, data) => port := data }
    idct.inport_idx_i := rows.idx
    idct
  }
  val flushed = new ResetArea(img_start_i, cumulative = true) {
    val blocks = BlockBuffer(16, 4, sparse = true)
    val transpose = BlockBuffer(32, 2, transposed = true)
  }
  import flushed._
  blocks.io.push.valid := inport_valid_i
  blocks.io.push.data := inport_data_i
  blocks.io.push.idx := inport_idx_i
  blocks.io.last := inport_eob_i
  blocks.io.ready := outport_accept_i
  inport_accept_o := blocks.io.push.ready
  val rows = idct(16, 11, transposed = false, blocks.io.rows)
  transpose.io.push.valid := rows.outport_valid_o // (Never full: it drains as fast as it fills.)
  transpose.io.push.data := rows.outport_data_o
  transpose.io.push.idx := rows.outport_idx_o
  transpose.io.last := rows.outport_valid_o && rows.outport_idx_o === 63
  transpose.io.ready := True
  val cols = idct(32, 15, transposed = true, transpose.io.rows)
  outport_valid_o := cols.outport_valid_o
  outport_data_o := cols.outport_data_o
  outport_idx_o := cols.outport_idx_o
  val ids = StreamFifo(Bits(32 bits), 8, latency = 1)
  ids.io.push.payload := inport_id_i
  ids.io.flush := img_start_i
  outport_id_o := ids.io.pop.payload
  // END-STITCH

  // Block ids, from each block's end of input to its last result. Ends of blocks the input buffer doesn't accept
  // are pushed too, as in the original (but none during an image start, which StreamFifo would write); when it's
  // empty, its output is whatever its read pointer addresses.
  ids.io.push.valid := inport_eob_i && !img_start_i
  ids.io.pop.ready := outport_valid_o && outport_idx_o === 63
  // END-CORE
}

// Blocks of 64 values, written one at a time by row-major position and read four per cycle, a row (or transposed,
// a column) every eight cycles, in the order JpegIdct takes them (rows.idx 0-7): even-numbered values of the row at
// indexes 0, 2, 5 and 7, odd-numbered at 1, 3, 4 and 6. The blocks (a power of 2) are written and read in turn: a
// block is complete at `last`, and its read-out (two cycles after it's complete and `ready`, then 64 cycles) frees
// it. If sparse, values not written since the block was last read out read as 0.
// BEGIN-CORE
object BufferState extends SpinalEnum { val IDLE, SETUP, ACTIVE = newElement() }

// BEGIN-STITCH
case class Value(width: Int) extends Bundle {
  val data = SInt(width bits)
  val idx = UInt(6 bits)
}
case class Row(width: Int) extends Bundle {
  val data = Vec.fill(4)(SInt(width bits))
  val idx = UInt(3 bits)
}

case class BlockBuffer(width: Int, blocks: Int, transposed: Boolean = false, sparse: Boolean = false)
    extends Component {
  val io = new Bundle {
    val push = slave(Stream(Value(width))) // Ready: the block being written isn't complete.
    val last = in(Bool())                  // Completes the block being written, if push.ready.
    val ready = in(Bool())                 // Checked before each block's read-out.
    val rows = master(Flow(Row(width)))
  }
  // END-STITCH
  import BufferState._

  // Bank k holds values 2k and 2k+1 of each row (transposed: of each column), so that a cycle reads one from each.
  // A value's address in its bank: its block, then its row (column) and which of the pair it is.
  def bank(idx: UInt) = if (transposed) idx(5 downto 4) else idx(2 downto 1)
  def offset(idx: UInt) = if (transposed) idx(3 downto 0) else idx(5 downto 3) @@ idx(0)
  // The value bank k outputs at read-out position pos (row or column pos(5 downto 3), index pos(2 downto 0)).
  def value(pos: UInt, k: Int) = {
    val odd = pos(0) ^ pos(2)
    if (transposed) U(k, 2 bits) @@ odd @@ pos(5 downto 3) else pos(5 downto 3) @@ U(k, 2 bits) @@ odd
  }

  // Blocks complete and not yet read out, and the blocks being written and read.
  val state = Reg(BufferState()) init IDLE
  val complete = Reg(Bits(blocks bits)) init 0
  val wrBlk, rdBlk = Reg(UInt(log2Up(blocks) bits)) init 0
  val rdPos = Reg(UInt(6 bits)) init 0
  val rdDone = state === ACTIVE && rdPos === 63
  io.push.ready := !complete(wrBlk)
  when(io.last && io.push.ready) {
    complete(wrBlk) := True
    wrBlk := wrBlk + 1
  }
  when(rdDone) {
    complete(rdBlk) := False
    rdBlk := rdBlk + 1
  }
  switch(state) {
    is(IDLE) { when(complete(rdBlk) && io.ready) { state := SETUP } }
    is(SETUP) { state := ACTIVE }
    is(ACTIVE) {
      rdPos := rdPos + 1
      when(rdPos === 63) { state := IDLE }
    }
  }
  io.rows.valid := state === ACTIVE
  io.rows.idx := rdPos(2 downto 0)

  // The banks, read (while reading a block) a cycle ahead: in SETUP the first position, then each next one.
  val reading = state =/= IDLE
  val rdNext = rdPos + (state === ACTIVE).asUInt
  val banks = Seq.fill(4)(Mem(SInt(width bits), blocks * 16))
  for ((mem, k) <- banks.zipWithIndex)
    mem.write(wrBlk @@ offset(io.push.idx), io.push.data, enable = io.push.fire && bank(io.push.idx) === k)
  val data = banks.map(_.readSync(rdBlk @@ offset(value(rdNext, 0)), enable = reading))

  // If sparse: which values each block has had written since its last read-out, read alongside the banks.
  val written = sparse generate new Area {
    val bits = Vec.fill(blocks)(Reg(Bits(64 bits)) init 0)
    when(rdDone) { bits(rdBlk) := B(0, 64 bits) }
    when(io.push.fire) { bits(wrBlk)(io.push.idx) := True }
    val read = (0 until 4).map(k => RegNextWhen(bits(rdBlk)(value(rdNext, k)), reading))
  }
  io.rows.data := Vec(if (sparse) data.zip(written.read).map { case (d, ok) => ok ? d | S(0, width bits) } else data)
  // END-CORE
}
// END-COMPONENT

object Main extends App {
  // (Device.NONE: the default device marks StreamFifo's async-read Mem `ram_style = "distributed"`, for Vivado.)
  SpinalConfig(targetDirectory = args(0), genLineComments = true, device = Device.NONE,
    defaultConfigForClockDomains = ClockDomainConfig(resetKind = SYNC)).generateVerilog(JpegIdct2d())
}

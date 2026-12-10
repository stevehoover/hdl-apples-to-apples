// core_jpeg's 2-D IDCT, jpeg_idct (../../jpeg-idct2d/SPEC.md), in DFHDL. Dequantized coefficients arrive one at a
// time, by position in their 8x8 block, and each block's 64 results leave in column-major order with the block's id:
//
//   coefficients -> BlockBuffer (4 blocks)  -> JpegIdct (rows)    -> BlockBuffer (2 blocks, read by column)
//                -> JpegIdct (columns)      -> results, with the block's id from a FIFO of eight
//
// One BlockBuffer RT design (its Scala parameters the width, block count, read direction and whether unwritten
// values read as 0) serves as both the input buffer and the transpose buffer: four banks, register vectors written
// at a run-time index and read into a register a cycle ahead. JpegIdct is the jpeg-idct design's (JpegIdct.scala),
// instantiated for rows and columns. The id FIFO is inline: a few lines (DFHDL has no FIFO library). Reset clears
// only control state (states, pointers, valids and the input buffer's written-coefficient bits); the memories and
// read registers are written from a region of a domain without the reset (toolchains/dfhdl/README.md).
// The jpeg-idct2d design's (../../jpeg-idct2d/dfhdl/), copied as a team reuses its own designs, a sub-design of
// jpeg_core here: only the code-tier markers differ (its interface is stitching: METRICS.md "Code tiers"), and the
// `//> using` directives are JpegCore.scala's.

// BEGIN-COMPONENT
import dfhdl.*
import dfhdl.hw.constraints.timing

// BEGIN-CORE
// BEGIN-STITCH
@hw.annotation.setName("jpeg_idct")
@timing.clock(portName = "clk_i")
@timing.reset(portName = "rst_i")
class JpegIdct2d extends RTDesign:
  val img_start_i      = Bit      <> IN // Empties the IDCT (held for an image's header).
  val img_end_i        = Bit      <> IN // (Unused, as in the original.)
  val inport_valid_i   = Bit      <> IN // A coefficient, written only if inport_accept_o.
  val inport_data_i    = SInt(16) <> IN
  val inport_idx_i     = UInt(6)  <> IN // Its position in the block, row-major.
  val inport_eob_i     = Bit      <> IN // Ends the block (with or without a coefficient), if inport_accept_o.
  val inport_id_i      = Bits(32) <> IN // The block's id, taken at its end.
  val outport_accept_i = Bit      <> IN // The consumer has space for a block: checked before each block's read-out.
  val inport_accept_o  = Bit      <> OUT
  val outport_valid_o  = Bit      <> OUT
  val outport_data_o   = SInt(32) <> OUT
  val outport_idx_o    = UInt(6)  <> OUT // Of the result, row-major (results leave column by column).
  val outport_id_o     = Bits(32) <> OUT

  // The pipeline: coefficients to rows to columns.
  val blocks = BlockBuffer(16, 4, sparse = true)
  blocks.flush     <> img_start_i
  blocks.in_valid  <> inport_valid_i
  blocks.in_data   <> inport_data_i
  blocks.in_idx    <> inport_idx_i
  blocks.in_last   <> inport_eob_i
  blocks.in_accept <> inport_accept_o
  blocks.out_ready <> outport_accept_i
  val rows = JpegIdct(inWidth = 16, outShift = 11, transposed = false)
  rows.img_start_i    <> img_start_i
  rows.img_end_i      <> img_end_i
  rows.inport_valid_i <> blocks.out_valid
  rows.inport_data0_i <> blocks.out_data(0)
  rows.inport_data1_i <> blocks.out_data(1)
  rows.inport_data2_i <> blocks.out_data(2)
  rows.inport_data3_i <> blocks.out_data(3)
  rows.inport_idx_i   <> blocks.out_idx
  val transpose = BlockBuffer(32, 2, transposed = true) // (Never full: it drains as fast as it fills.)
  transpose.flush     <> img_start_i
  transpose.in_valid  <> rows.outport_valid_o
  transpose.in_data   <> rows.outport_data_o
  transpose.in_idx    <> rows.outport_idx_o
  transpose.in_last   <> (rows.outport_valid_o && rows.outport_idx_o == 63)
  transpose.out_ready <> 1
  val cols = JpegIdct(inWidth = 32, outShift = 15, transposed = true)
  cols.img_start_i    <> img_start_i
  cols.img_end_i      <> img_end_i
  cols.inport_valid_i <> transpose.out_valid
  cols.inport_data0_i <> transpose.out_data(0)
  cols.inport_data1_i <> transpose.out_data(1)
  cols.inport_data2_i <> transpose.out_data(2)
  cols.inport_data3_i <> transpose.out_data(3)
  cols.inport_idx_i   <> transpose.out_idx
  cols.outport_valid_o <> outport_valid_o
  cols.outport_data_o  <> outport_data_o
  cols.outport_idx_o   <> outport_idx_o
  // END-STITCH

  // Block ids, from each block's end of input to its last result: a FIFO of eight (pointers with a wrap bit). Ends
  // of blocks the input buffer doesn't accept are pushed too, as in the original; when it's empty, its output is
  // whatever its read pointer addresses. (Its entries have no reset, so they're held during one, as in SV.)
  // BEGIN-LIBRARY
  val ids          = Bits(32) X 8 <> VAR.REG
  val id_wr, id_rd = UInt(4)      <> VAR.REG init 0
  val ids_full     = id_wr.bits == (!id_rd.bits(3), id_rd.bits(2, 0)).toBits
  val ids_empty    = id_wr == id_rd
  if (img_start_i)
    id_wr.din := 0
    id_rd.din := 0
  else
    if (inport_eob_i && !ids_full)
      ids(id_wr.bits(2, 0).uint).din := inport_id_i
      id_wr.din := id_wr + 1
    if (outport_valid_o && outport_idx_o == 63 && !ids_empty) id_rd.din := id_rd + 1
  outport_id_o := ids(id_rd.bits(2, 0).uint)
  // END-LIBRARY
end JpegIdct2d

// Blocks of 64 values, written one at a time by row-major position and read four per cycle, a row (or transposed, a
// column) every eight cycles, in the order JpegIdct takes them (out_idx 0-7): even-numbered values of the row at
// indexes 0, 2, 5 and 7, odd-numbered at 1, 3, 4 and 6. The blocks (a power of 2) are written and read in turn: a
// block is complete at in_last, and its read-out (two cycles after it's complete and out_ready, then 64 cycles) frees
// it. If sparse, values not written since the block was last read out read as 0.
enum BufferState extends Encoded:
  case Idle, Setup, Active

// BEGIN-STITCH
class BlockBuffer(val w: Int, val blocks: Int, val transposed: Boolean = false, val sparse: Boolean = false) extends RTDesign:
  val flush     = Bit         <> IN  // (An image start.) Empties the buffer.
  val in_valid  = Bit         <> IN  // A value, written only if in_accept.
  val in_data   = SInt(w)     <> IN
  val in_idx    = UInt(6)     <> IN
  val in_last   = Bit         <> IN  // Completes the block being written, if in_accept.
  val in_accept = Bit         <> OUT // The block being written isn't complete.
  val out_ready = Bit         <> IN
  val out_valid = Bit         <> OUT
  val out_data  = SInt(w) X 4 <> OUT
  val out_idx   = UInt(3)     <> OUT
  // END-STITCH
  import BufferState.*
  val B = clog2(blocks)

  // Bank k holds values 2k and 2k+1 of each row (transposed: of each column), so that a cycle reads one from each.
  // A value's address in its bank: its block, then its row (column) and which of the pair it is.
  val bank   = (idx: Bits[6] <> VAL) => if (transposed) idx(5, 4) else idx(2, 1)
  val offset = (idx: Bits[6] <> VAL) => if (transposed) idx(3, 0) else (idx(5, 3), idx(0)).toBits

  // Blocks complete and not yet read out, and the blocks being written and read.
  val state          = BufferState  <> VAR.REG init Idle
  val complete       = Bits(blocks) <> VAR.REG init all(0)
  val wr_blk, rd_blk = UInt(B)      <> VAR.REG init 0
  val rd_pos         = UInt(6)      <> VAR.REG init 0
  val accept         = !complete(wr_blk)
  val wr             = in_valid && accept
  val rd_done        = state == Active && rd_pos == 63
  in_accept := accept
  if (flush)
    state.din    := Idle
    complete.din := all(0)
    wr_blk.din   := 0
    rd_blk.din   := 0
    rd_pos.din   := 0
  else
    if (in_last && accept)
      complete(wr_blk).din := 1
      wr_blk.din           := wr_blk + 1
    if (rd_done)
      complete(rd_blk).din := 0
      rd_blk.din           := rd_blk + 1
    state match
      case Idle => if (complete(rd_blk) && out_ready) state.din := Setup
      case Setup => state.din := Active
      case Active =>
        rd_pos.din := rd_pos + 1
        if (rd_pos == 63) state.din := Idle
  out_valid := state == Active
  out_idx   := rd_pos.bits(2, 0).uint

  // The banks, read (while reading a block) a cycle ahead: in Setup the first position, then each next one. The value
  // bank k outputs at read-out position rd_next (row or column rd_next(5, 3), index rd_next(2, 0)).
  val reading = state != Idle
  val rd_next = (if (state == Active) rd_pos + 1 else rd_pos).bits
  val odd     = rd_next(0) ^ rd_next(2)
  def value(k: Int) =
    if (transposed) (d"2'$k".bits, odd, rd_next(5, 3)).toBits else (rd_next(5, 3), d"2'$k".bits, odd).toBits
  val rd_addr = (rd_blk.bits, offset(value(0))).toBits.uint
  val wr_addr = (wr_blk.bits, offset(in_idx.bits)).toBits.uint
  val wr_bank = bank(in_idx.bits).uint
  @timing.related(this, includeReset = false) @hw.annotation.flattenMode.transparent
  val noReset = new RTDomain {}
  val banks = new noReset.RTRegion:
    val mem     = SInt(w) X (blocks * 16) X 4 <> VAR.REG
    val rd_data = SInt(w) X 4                 <> VAR.REG
    if (wr) mem(wr_bank)(wr_addr).din := in_data
    if (reading) for (k <- 0 until 4) rd_data(k).din := mem(k)(rd_addr)

  if (sparse)
    // Which values each block has had written since its last read-out, read alongside the banks.
    val written = Bits(64) X blocks <> VAR.REG init all(all(0))
    if (flush) written.din := all(all(0))
    else
      if (rd_done) written(rd_blk).din := all(0)
      if (wr) written(wr_blk)(in_idx).din := 1
    val sparseRead = new noReset.RTRegion:
      val rd_written = Bits(4) <> VAR.REG
      if (reading) for (k <- 0 until 4) rd_written(k).din := written(rd_blk)(value(k).uint)
      for (k <- 0 until 4) out_data(k) := (if (rd_written(k)) banks.rd_data(k) else 0)
  else out_data := banks.rd_data
end BlockBuffer
// END-CORE
// END-COMPONENT

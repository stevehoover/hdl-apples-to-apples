// core_jpeg's jpeg_mcu_proc and jpeg_mcu_id in DFHDL. JpegMcuProc: Huffman decoding of the scan, block by block,
// from the bit buffer. A block starts when the dequantizer has space for it; then for each code: fetch (the bit
// buffer's next 32 bits), look the code up in its table (JpegDht, a cycle), and output its coefficient, popping the
// code and the coefficient's bits. The first code is the DC difference from the component's previous DC; the rest are
// AC coefficients after runs of zeros, to the end of the block. McuId gives each block's id; after the image's last
// block, end-of-image blocks follow.

// BEGIN-COMPONENT
import dfhdl.*
import dfhdl.hw.constraints.timing

// BEGIN-CORE
enum McuState extends Encoded:
  case Idle, Fetch, Lookup, Output, EndBlock, EndImage

// BEGIN-STITCH
class JpegMcuProc extends RTDesign:
  val img_start_i, img_end_i = Bit      <> IN
  val img_width_i            = UInt(16) <> IN
  val img_mode_i             = Bits(2)  <> IN
  val inport_valid_i         = Bit      <> IN  // The bit buffer's next 32 bits.
  val inport_data_i          = Bits(32) <> IN
  val lookup_valid_i         = Bit      <> IN
  val lookup_width_i         = UInt(5)  <> IN
  val lookup_value_i         = Bits(8)  <> IN
  val outport_blk_space_i    = Bit      <> IN
  val inport_pop_o           = UInt(6)  <> OUT // Bits consumed.
  val lookup_req_o           = Bit      <> OUT
  val lookup_table_o         = UInt(2)  <> OUT // (chrominance, AC).
  val lookup_input_o         = Bits(16) <> OUT
  val outport_valid_o        = Bit      <> OUT // A coefficient,
  val outport_data_o         = UInt(16) <> OUT
  val outport_idx_o          = UInt(6)  <> OUT // at its position in zig-zag order,
  val outport_id_o           = BlockId  <> OUT // of this block.
  val outport_eob_o          = Bit      <> OUT // The block ends.
  // END-STITCH
  import McuState.*
  val state     = McuState <> VAR.REG init Idle
  val first     = Bit      <> VAR.REG init 1 // The block's first code (the DC's) is next.
  val coeff_idx = UInt(7)  <> VAR.REG init 0 // The next coefficient's (64 at the block's end; at most 79).

  // The sequence: a block's codes, or after the image's last block, end-of-image blocks (until the image ends).
  // BEGIN-STITCH
  val id = McuId()
  // END-STITCH
  val start = state == Idle && outport_blk_space_i && (id.end_of_image_o || inport_valid_i)
  // BEGIN-STITCH
  id.img_start_i      <> img_start_i
  id.img_end_i        <> img_end_i
  id.img_width_i      <> img_width_i
  id.img_mode_i       <> img_mode_i
  id.start_of_block_i <> start
  id.end_of_block_i   <> (state == EndBlock)
  outport_id_o        <> id.block_id_o
  // END-STITCH
  val kind = id.block_id_o.kind

  if (img_start_i) state.din := Idle
  else
    state match
      case Idle => if (start) state.din := (if (id.end_of_image_o) EndImage else Fetch)
      case Fetch =>
        if (coeff_idx >= 63) state.din := EndBlock
        else if (inport_valid_i) state.din := Lookup
      case Lookup   => if (lookup_valid_i) state.din := Output
      case Output   => state.din := Fetch
      case EndBlock => state.din := Idle
      case EndImage => if (!img_end_i) state.din := Idle
  if (state == Idle) first.din := 1
  else if (state == Output) first.din := 0

  // The lookup: the code's length and symbol (run of zeros (7, 4), coefficient size in bits (3, 0)), and the 16 bits
  // after the code.
  @timing.related(this, includeReset = false) @hw.annotation.flattenMode.transparent
  val noReset = new RTDomain {}
  val code = new noReset.RTRegion:
    val width  = UInt(5)  <> VAR.REG
    val symbol = Bits(8)  <> VAR.REG
    val rest   = Bits(16) <> VAR.REG
    if (state == Lookup && lookup_valid_i)
      width.din  := lookup_width_i
      symbol.din := lookup_value_i
      rest.din   := (inport_data_i >> (d"5'16" - lookup_width_i))(15, 0)
  val size = code.symbol(3, 0).uint
  lookup_req_o   := state == Fetch && inport_valid_i
  lookup_table_o := (kind != BlockKind.Y, !first).toBits.uint
  lookup_input_o := inport_data_i(31, 16)
  inport_pop_o   := (if (state == Output) code.width.resize(6) + size.resize(6) else d"6'0")

  // The coefficient: its size's bits, sign-extended as T.81 F.2.2.1's EXTEND does (a leading 0 is negative); a DC
  // coefficient's added to its component's previous DC (reset at each image's start).
  val raw = (code.rest.resize(32) >> (d"5'16" - size.resize(5)))(15, 0)
  val extended: UInt[16] <> VAL =
    if (size != 0 && !raw(size - 1)) raw.uint - (d"16'1" << size) + 1 else raw.uint
  val coefficient = new noReset.RTRegion:
    val coeff, dc = UInt(16)     <> VAR.REG
    val dc_pred   = UInt(16) X 3 <> VAR.REG
    val value     = extended + (if (coeff_idx == 0) dc_pred(kind.bits.uint) else d"16'0")
    if (state == Output) coeff.din := value
    if (state == Output && coeff_idx == 0) dc.din := value
    if (img_start_i) dc_pred.din := all(d"16'0")
    else if (state == EndBlock) dc_pred(kind.bits.uint).din := dc

  // The coefficient index: a step per code after the DC's, plus an AC code's run of zeros (ZRL, F0: 15 and its own
  // step), or to 64 at an end of block (EOB, 00).
  if (img_start_i || state == EndBlock) coeff_idx.din := 0
  else if (state == Fetch && !first && inport_valid_i) coeff_idx.din := coeff_idx + 1
  else if (state == Output && coeff_idx != 0)
    if (code.symbol == h"00") coeff_idx.din := 64
    else coeff_idx.din := coeff_idx + code.symbol(7, 4).uint.resize(7)

  // Output, the cycle after Output (an EOB code's: not valid), or each cycle of an end-of-image block.
  val push = (state == Output || state == EndImage).reg(1, init = 0)
  outport_valid_o := push && coeff_idx < 64
  outport_data_o  := coefficient.coeff
  outport_idx_o   := coeff_idx.bits(5, 0).uint
  outport_eob_o   := state == EndBlock || state == EndImage && push
end JpegMcuProc

// Each block's kind (Y, Cb, Cr) and position, in the scan's order of blocks within MCUs (monochrome: Y; 4:4:4: Y Cb
// Cr; 4:2:0: four Y blocks, a 2x2 square, then Cb and Cr), and the end of the image: the block after the last row's
// last MCU, for which it reports an end-of-image (Eoi) block.
// BEGIN-STITCH
class McuId extends RTDesign:
  val img_start_i, img_end_i           = Bit      <> IN
  val img_width_i                      = UInt(16) <> IN
  val img_mode_i                       = Bits(2)  <> IN
  val start_of_block_i, end_of_block_i = Bit      <> IN
  val block_id_o                       = BlockId  <> OUT // Its position in blocks.
  val end_of_image_o                   = Bit      <> OUT.REG init 0
  // END-STITCH
  import BlockKind.*
  val mode = img_mode_i.as(Mode)

  // The block's kind, and in 4:2:0 its index in the MCU (0-3: Y, 4: Cb, 5: Cr).
  val kind    = BlockKind <> VAR.REG init Y
  val mcu_idx = UInt(3)   <> VAR.REG init 0
  if (img_start_i)
    kind.din    := Y
    mcu_idx.din := 0
  else if (start_of_block_i && end_of_image_o)
    kind.din    := Eoi
    mcu_idx.din := 0
  else if (mode == Mode.Monochrome) kind.din := Y
  else if (mode == Mode.YCbCr444 && end_of_block_i)
    kind match
      case Y  => kind.din := Cb
      case Cb => kind.din := Cr
      case _  => kind.din := Y
  else if (mode == Mode.YCbCr420 && end_of_block_i)
    if (mcu_idx == 5) mcu_idx.din := 0
    else mcu_idx.din := mcu_idx + 1
    mcu_idx match
      case 3 => kind.din := Cb
      case 4 => kind.din := Cr
      case _ => kind.din := Y

  // The block's position. Monochrome and 4:4:4 step a block at a time (at the end of an MCU's last block); 4:2:0
  // places each Y block in its MCU's 2x2 square as it starts, from y_count (the Y blocks started in the MCU row, four
  // per MCU) and mcu_row (the MCU row's top block row). The image ends at the end of the last block row (in 4:2:0,
  // as the last MCU's Cr block starts).
  val block_x, block_y, y_count, mcu_row = UInt(16) <> VAR.REG init 0
  val blocks_x    = (img_width_i + d"16'7") >> 3 // Blocks across.
  val next_x      = block_x + 1
  val y_next      = y_count + 1
  val row_end     = next_x == blocks_x
  val mcu_row_end = y_next == blocks_x << 1
  if (img_start_i)
    block_x.din        := 0
    block_y.din        := 0
    y_count.din        := 0
    mcu_row.din        := 0
    end_of_image_o.din := 0
  else if (end_of_block_i && (mode == Mode.Monochrome || mode == Mode.YCbCr444 && kind == Cr))
    if (row_end)
      block_x.din := 0
      block_y.din := block_y + 1
    else block_x.din := next_x
    if (img_end_i && row_end) end_of_image_o.din := 1
  else if (start_of_block_i && mode == Mode.YCbCr420 && kind == Y)
    block_x.din := (y_count >> 2 << 1) + mcu_idx.bits(0, 0).uint.resize(16)
    block_y.din := mcu_row + mcu_idx.bits(1, 1).uint.resize(16)
    if (mcu_idx < 4)
      if (mcu_row_end)
        y_count.din := 0
        mcu_row.din := mcu_row + 2
      else y_count.din := y_next
  else if (start_of_block_i && mode == Mode.YCbCr420 && kind == Cr && img_end_i && row_end) end_of_image_o.din := 1

  block_id_o := BlockId(kind, block_y.bits(13, 0).uint, block_x)
end McuId
// END-CORE
// END-COMPONENT

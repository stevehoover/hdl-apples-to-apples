// core_jpeg's jpeg_output (../../jpeg-output/SPEC.md) in DFHDL: the decoder's output stage. The 2-D IDCT's samples
// (each block's 64 in column order, with the block's id: its kind and position) are written by position into three
// block buffers, Y, Cb and Cr (OutputBuffer: a RAM, a level count and a one-sample output stage), and each Y block's id
// into a FIFO (IdFifo, generic over its entry type; DFHDL has no FIFO library). Once a block is buffered in all three
// (4:2:0: a whole MCU), its pixels are read out one per cycle in raster order (in 4:2:0, each chroma sample for a 2x2
// of pixels), converted to RGB and registered as the output, with their coordinates from the id. Behavior is the
// original's, quirks included (noted "Original:"); reset clears only control state: the RAMs and data registers are
// written from regions of a domain without the reset (toolchains/dfhdl/README.md).
// The jpeg-output design's (../../jpeg-output/dfhdl/), copied as a team reuses its own designs, a sub-design of
// jpeg_core here. Changed for composition only: the code-tier markers (its interface and its outputs' wiring are
// stitching: METRICS.md "Code tiers"), the `//> using` directives (JpegCore.scala's), its Mode enum (jpeg-input's,
// identical, is shared) and its block Kind, renamed BlockKind (jpeg-input's Kind is a segment's). The entropy decoding
// uses its BlockKind and BlockId too.

// BEGIN-COMPONENT
import dfhdl.*
import dfhdl.hw.constraints.timing

// BEGIN-CORE
enum BlockKind extends Encoded:
  case Y, Cb, Cr, Eoi // Eoi: the blocks after an image's last.
case class BlockId(kind: BlockKind <> VAL, y: UInt[14] <> VAL, x: UInt[16] <> VAL) extends Struct // Position in blocks.

// A block buffer: a RAM of `blocks` 64-sample blocks, each sample written at its position in the block that the write
// count has reached, and read out in order (raster order; for 4:2:0 chroma, an MCU's pixels in turn) through an output
// stage: the RAM's registered read and a skid register, which keeps a sample offered but not taken.
// BEGIN-STITCH
class OutputBuffer(val blocks: Int, val chroma: Boolean = false) extends RTDesign:
  val flush     = Bit      <> IN  // (An image start.)
  val upsample  = Bit      <> IN  // 4:2:0 chroma read order (and levels in pixels).
  val push      = Bit      <> IN
  val push_idx  = UInt(6)  <> IN  // The sample's position in its block.
  val push_data = SInt(32) <> IN
  val pop       = Bit      <> IN
  val data      = SInt(32) <> OUT // The next sample (or, if there's none, the RAM's last read).
  val level     = UInt(32) <> OUT.REG init 0 // Samples written and not yet popped (4:2:0 chroma: pixels, four each).
  // END-STITCH
  val AW               = clog2(blocks * 64)
  val wr_ptr, rd_ptr   = UInt(AW)  <> VAR.REG init 0
  val rd_valid, skid   = Bit       <> VAR.REG init 0
  val rd_data, skid_data = SInt(32) <> VAR.REG
  val valid  = rd_valid || skid
  val popped = pop && valid

  // The level: 32 bits, as the original's, since after an image's last pixel a 4:2:0 chroma level grows unbounded.
  val added: UInt[32] <> VAL = if (!push) 0 else if (upsample) 4 else 1
  if (flush) level.din := 0
  else if (push || popped) level.din := level + added - (if (popped) d"32'1" else d"32'0")

  // A read is taken (the address advances) when there's a sample to read and the output stage is free or being
  // popped. (Original: a chroma buffer reads while its level counts more than one sample, including the one in its
  // output stage; the Y buffer while its write count is ahead of its reads.)
  val read_ok = if (chroma) level > 1 else wr_ptr != rd_ptr
  val advance = read_ok && (!valid || pop)

  // 4:2:0 chroma: pixel p of an MCU (in Y block p(7, 6), row p(5, 3), column p(2, 0)) reads row (p(7), p(5, 4)) and
  // column (p(6), p(2, 1)) of the chroma block in slot `mcu`, which advances every 256 pixels. up_addr holds the next
  // read's position. (Original: a flush doesn't clear it, so an image's first read can use the last's.)
  val pix     = UInt(8)      <> VAR.REG init 0
  val mcu     = UInt(AW - 6) <> VAR.REG init 0
  val up_addr = Bits(6)      <> VAR.REG init all(0)
  if (flush)
    wr_ptr.din := 0
    rd_ptr.din := 0
    pix.din    := 0
    mcu.din    := 0
  else
    if (push) wr_ptr.din := wr_ptr + 1
    if (advance)
      rd_ptr.din := rd_ptr + 1
      pix.din    := pix + 1
      if (pix == 255) mcu.din := mcu + 1
  val p = (pix + 1).bits
  if (advance) up_addr.din := (p(7), p(5, 4), p(6), p(2, 1)).toBits

  // The RAM: written whenever a sample comes (a flush doesn't stop it), and read every cycle, registered. (Original:
  // the read isn't held, and a pop with no sample shows it.) Then the output stage: the sample read (if a read was
  // taken), or the skid register's, which takes a read sample that isn't popped and holds it until it is.
  val rd_addr: UInt[Int] <> VAL = if (upsample) (mcu.bits, up_addr).toBits.uint else rd_ptr
  val wr_addr = (wr_ptr.bits(AW - 1, 6), push_idx.bits).toBits.uint
  @timing.related(this, includeReset = false) @hw.annotation.flattenMode.transparent
  val noReset = new RTDomain {}
  val datapath = new noReset.RTRegion:
    val ram = SInt(32) X (blocks * 64) <> VAR.REG
    if (push) ram(wr_addr).din := push_data
    rd_data.din := ram(rd_addr)
    if (rd_valid && !skid && !pop) skid_data.din := rd_data
  if (flush)
    rd_valid.din := 0
    skid.din     := 0
  else
    rd_valid.din := advance
    skid.din     := valid && !pop
  data := (if (skid) skid_data else rd_data)
end OutputBuffer

// A FIFO of `depth` entries (pushes when full are dropped), its head readable even when empty.
// BEGIN-LIBRARY
class IdFifo[T <: DFType](val entry: T, val depth: Int = 8) extends RTDesign:
  val flush, push, pop = Bit   <> IN
  val push_data        = entry <> IN
  val valid            = Bit   <> OUT
  val head             = entry <> OUT
  val AW             = clog2(depth)
  val mem            = entry X depth   <> VAR.REG // (Held during a reset, as in SV.)
  val wr_ptr, rd_ptr = UInt(AW)       <> VAR.REG init 0
  val count          = UInt(AW + 1)   <> VAR.REG init 0
  val pushed = push && count != depth
  val popped = pop && count != 0
  if (flush)
    wr_ptr.din := 0
    rd_ptr.din := 0
    count.din  := 0
  else
    if (pushed)
      mem(wr_ptr).din := push_data
      wr_ptr.din      := wr_ptr + 1
    if (popped) rd_ptr.din := rd_ptr + 1
    if (pushed && !popped) count.din := count + 1
    else if (popped && !pushed) count.din := count - 1
  valid := count != 0
  head  := mem(rd_ptr)
end IdFifo
// END-LIBRARY

// BEGIN-STITCH
@hw.annotation.setName("jpeg_output")
@timing.clock(portName = "clk_i")
@timing.reset(portName = "rst_i")
class JpegOutput extends RTDesign:
  val img_start_i, img_end_i, inport_valid_i, outport_accept_i = Bit <> IN
  val img_width_i, img_height_i = UInt(16) <> IN
  val img_mode_i                = Bits(2)  <> IN
  val inport_data_i             = SInt(32) <> IN
  val inport_idx_i              = UInt(6)  <> IN
  val inport_id_i               = Bits(32) <> IN
  val inport_accept_o           = Bit      <> OUT
  val outport_valid_o           = Bit      <> OUT.REG init 0
  val outport_width_o, outport_height_o = UInt(16) <> OUT
  val outport_pixel_x_o, outport_pixel_y_o = UInt(16) <> OUT.REG
  val outport_pixel_r_o, outport_pixel_g_o, outport_pixel_b_o = UInt(8) <> OUT.REG
  val idle_o = Bit <> OUT.REG init 1
  // END-STITCH

  // Samples go to their kind's buffer, end-of-image blocks' to all three; each Y block's id, with its first sample,
  // to the FIFO.
  val in_id    = inport_id_i.as(BlockId)
  val mode     = img_mode_i.as(Mode)
  val push_y   = inport_valid_i && (in_id.kind == BlockKind.Y || in_id.kind == BlockKind.Eoi)
  val push_cb  = inport_valid_i && (in_id.kind == BlockKind.Cb || in_id.kind == BlockKind.Eoi)
  val push_cr  = inport_valid_i && (in_id.kind == BlockKind.Cr || in_id.kind == BlockKind.Eoi)
  val upsample = mode == Mode.YCbCr420

  // Read-out: a block's 64 pixels (pix), one per cycle that the output register is free, from when it's buffered
  // (4:2:0: its whole MCU, for the first of the MCU's four Y blocks, counted by quad). (Original: an unsupported
  // mode waits as 4:2:0 does.)
  val active = Bit     <> VAR.REG init 0
  val pix    = UInt(6) <> VAR.REG init 0
  val quad   = UInt(2) <> VAR.REG init 0
  val pop    = active && (!outport_valid_o || outport_accept_i)

  // BEGIN-STITCH
  val y = OutputBuffer(8)
  y.flush     <> img_start_i
  y.upsample  <> 0
  y.push      <> push_y
  y.push_idx  <> inport_idx_i
  y.push_data <> inport_data_i
  y.pop       <> pop
  val cb = OutputBuffer(4, chroma = true)
  cb.flush     <> img_start_i
  cb.upsample  <> upsample
  cb.push      <> push_cb
  cb.push_idx  <> inport_idx_i
  cb.push_data <> inport_data_i
  cb.pop       <> pop
  val cr = OutputBuffer(4, chroma = true)
  cr.flush     <> img_start_i
  cr.upsample  <> upsample
  cr.push      <> push_cr
  cr.push_idx  <> inport_idx_i
  cr.push_data <> inport_data_i
  cr.pop       <> pop
  val ids = IdFifo(BlockId)
  ids.flush     <> img_start_i
  ids.push      <> (push_y && inport_idx_i == 0)
  ids.push_data <> in_id
  ids.pop       <> (pop && pix == 63)
  val id = ids.head // The oldest Y block's: the one being output.
  // END-STITCH

  // Blocks are taken while there's room for two more Y blocks and a chroma block's worth of 4:2:0 pixels, and always
  // once idle. (Original: the Cr level stands for both chroma buffers'.)
  inport_accept_o := y.level <= 384 && cr.level <= 128 || idle_o

  if (img_start_i)
    active.din := 0
    pix.din    := 0
    quad.din   := 0
  else if (!active)
    mode match
      case Mode.Monochrome => active.din := y.level >= 64
      case Mode.YCbCr444   => active.din := y.level >= 64 && cb.level >= 64 && cr.level >= 64
      case _               => active.din := quad != 0 || y.level >= 256 && cb.level >= 256 && cr.level >= 256
  else if (pop)
    pix.din := pix + 1
    if (pix == 63)
      active.din := 0
      if (upsample) quad.din := quad + 1

  // Color conversion (JFIF YCbCr to RGB, coefficients in 1/4096ths; samples are centered on 0), saturated.
  val luma    = y.data + 128
  val r, g, b = SInt(32) <> VAR
  if (mode == Mode.Monochrome)
    r := luma
    g := luma
    b := luma
  else
    r := luma + (cr.data * 5743 >> 12)                         // 1.402 Cr
    g := luma - (cb.data * 1410 >> 12) - (cr.data * 2925 >> 12) // 0.34414 Cb, 0.71414 Cr
    b := luma + (cb.data * 7258 >> 12)                         // 1.772 Cb
  val saturate = (v: SInt[32] <> VAL) => if (v < 0) d"8'0" else if (v > 255) d"8'255" else v.bits(7, 0).uint
  val (r8, g8, b8) = (saturate(r), saturate(g), saturate(b))

  // The output pixel, registered as it's popped (at its block's position x 8, plus its column and row), valid
  // unless it's an end-of-image block's.
  if (!outport_valid_o || outport_accept_i) outport_valid_o.din := active && id.kind != BlockKind.Eoi
  @timing.related(this, includeReset = false) @hw.annotation.flattenMode.transparent
  val noReset = new RTDomain {}
  val pixel = new noReset.RTRegion:
    if (pop)
      outport_pixel_x_o.din := (id.x.bits(12, 0), pix.bits(2, 0)).toBits.uint
      outport_pixel_y_o.din := (id.y.bits(12, 0), pix.bits(5, 3)).toBits.uint
      outport_pixel_r_o.din := r8
      outport_pixel_g_o.din := g8
      outport_pixel_b_o.din := b8

  // Idle from reset, and from when an end-of-image block is the oldest, until the next image.
  if (img_start_i) idle_o.din := 0
  else if (ids.valid && id.kind == BlockKind.Eoi) idle_o.din := 1

  // BEGIN-STITCH
  outport_width_o  := img_width_i
  outport_height_o := img_height_i
  // END-STITCH
end JpegOutput
// END-CORE
// END-COMPONENT

// core_jpeg's jpeg_output (../SPEC.md) in SpinalHDL: the decoder's output stage. The 2-D IDCT's samples (each block's
// 64 in column order, with the block's id: its kind and position) are written by position into three block buffers,
// Y, Cb and Cr (OutputBuffer: a Mem, a level count and a one-sample output stage), and each Y block's id into
// spinal.lib's StreamFifo. Once a block is buffered in all three (4:2:0: a whole MCU), its pixels are read out one
// per cycle in raster order (in 4:2:0, each chroma sample for a 2x2 of pixels), converted to RGB and registered as
// the output, with their coordinates from the id. The buffer's interface (an io Bundle, the push a Flow of a Sample
// bundle), its instantiation (a Scala function, for all three) and the StreamFifo's are the stitching. Like
// jpeg-input, the ports are the component's own vals and the clock domain's wires are renamed clk_i and rst_i
// (synchronous, by SpinalConfig). Behavior is the original's, quirks included (noted "Original:"); reset clears only
// control state.
//> using scala 2.13.16
//> using dep com.github.spinalhdl::spinalhdl-core:1.15.1
//> using dep com.github.spinalhdl::spinalhdl-lib:1.15.1
//> using plugin com.github.spinalhdl::spinalhdl-idsl-plugin:1.15.1

// BEGIN-COMPONENT
import spinal.core._
import spinal.lib._

// BEGIN-CORE
object Mode extends SpinalEnum(binarySequential) { val MONOCHROME, YCBCR_444, YCBCR_420, UNSUPPORTED = newElement() }
object Kind extends SpinalEnum(binarySequential) { val Y, CB, CR, EOI = newElement() } // EOI: after an image's last.
case class BlockId() extends Bundle { // (Fields from the least significant bit.)
  val x = UInt(16 bits)
  val y = UInt(14 bits) // The block's position, in blocks.
  val kind = Kind()
}
// END-CORE

case class JpegOutput() extends Component {
  setDefinitionName("jpeg_output")
  ClockDomain.current.renamePulledWires(clock = "clk_i", reset = "rst_i")
  val img_start_i, img_end_i = in(Bool())
  val img_width_i, img_height_i = in(UInt(16 bits))
  val img_mode_i = in(Mode())
  val inport_valid_i = in(Bool())
  val inport_data_i = in(SInt(32 bits))
  val inport_idx_i = in(UInt(6 bits))
  val inport_id_i = in(Bits(32 bits))
  val outport_accept_i = in(Bool())
  val inport_accept_o, outport_valid_o = out(Bool())
  val outport_width_o, outport_height_o, outport_pixel_x_o, outport_pixel_y_o = out(UInt(16 bits))
  val outport_pixel_r_o, outport_pixel_g_o, outport_pixel_b_o = out(UInt(8 bits))
  val idle_o = out(Bool())

  // BEGIN-CORE
  // Samples go to their kind's buffer, end-of-image blocks' to all three; each Y block's id, with its first sample,
  // to the FIFO.
  val inId = inport_id_i.as(BlockId())
  def push(kind: Kind.E) = inport_valid_i && (inId.kind === kind || inId.kind === Kind.EOI)
  val upsample = img_mode_i === Mode.YCBCR_420
  val pop = Bool()

  // BEGIN-STITCH
  def buffer(blocks: Int, chroma: Boolean, kind: Kind.E) = {
    val buffer = OutputBuffer(blocks, chroma)
    buffer.io.flush := img_start_i
    buffer.io.upsample := (if (chroma) upsample else False)
    buffer.io.push.valid := push(kind)
    buffer.io.push.idx := inport_idx_i
    buffer.io.push.data := inport_data_i
    buffer.io.pop := pop
    buffer
  }
  val (y, cb, cr) = (buffer(8, chroma = false, Kind.Y), buffer(4, chroma = true, Kind.CB),
    buffer(4, chroma = true, Kind.CR))
  val ids = StreamFifo(BlockId(), 8, latency = 1)
  ids.io.push.payload := inId
  ids.io.flush := img_start_i
  val id = ids.io.pop.payload // The oldest Y block's: the one being output.
  // END-STITCH
  ids.io.push.valid := push(Kind.Y) && inport_idx_i === 0 && !img_start_i // (A flush takes no push; StreamFifo's would.)

  // Blocks are taken while there's room for two more Y blocks and a chroma block's worth of 4:2:0 pixels, and
  // always once idle. (Original: the Cr level stands for both chroma buffers'.)
  val idle = Reg(Bool()) init True
  inport_accept_o := y.io.level <= 384 && cr.io.level <= 128 || idle

  // Read-out: a block's 64 pixels (pix), one per cycle that the output register is free, from when it's buffered
  // (4:2:0: its whole MCU, for the first of the MCU's four Y blocks, counted by quad). (Original: an unsupported
  // mode waits as 4:2:0 does.)
  val active, valid = Reg(Bool()) init False
  val pix = Reg(UInt(6 bits)) init 0
  val quad = Reg(UInt(2 bits)) init 0
  pop := active && (!valid || outport_accept_i)
  ids.io.pop.ready := pop && pix === 63
  def buffered(n: Int, buffers: OutputBuffer*) = buffers.map(_.io.level >= n).reduce(_ && _)
  when(img_start_i) {
    active := False
    pix := 0
    quad := 0
  }.elsewhen(!active) {
    switch(img_mode_i) {
      is(Mode.MONOCHROME) { active := buffered(64, y) }
      is(Mode.YCBCR_444) { active := buffered(64, y, cb, cr) }
      default { active := quad =/= 0 || buffered(256, y, cb, cr) }
    }
  }.elsewhen(pop) {
    pix := pix + 1
    when(pix === 63) {
      active := False
      when(upsample) { quad := quad + 1 }
    }
  }

  // Color conversion (JFIF YCbCr to RGB, coefficients in 1/4096ths, with the original's 32-bit products; samples
  // are centered on 0), saturated.
  def scaled(c: SInt, k: Int) = (c * S(k, 14 bits)).resize(32) |>> 12
  def saturate(v: SInt) = (v < 0) ? U(0, 8 bits) | ((v > 255) ? U(255, 8 bits) | v.asUInt.resize(8))
  val luma = y.io.data + 128
  val mono = img_mode_i === Mode.MONOCHROME
  val r = mono ? luma | luma + scaled(cr.io.data, 5743)                              // 1.402 Cr
  val g = mono ? luma | luma - scaled(cb.io.data, 1410) - scaled(cr.io.data, 2925) // 0.34414 Cb, 0.71414 Cr
  val b = mono ? luma | luma + scaled(cb.io.data, 7258)                              // 1.772 Cb

  // The output pixel, registered as it's popped (at its block's position x 8, plus its column and row), valid
  // unless it's an end-of-image block's.
  when(!valid || outport_accept_i) { valid := active && id.kind =/= Kind.EOI }
  outport_pixel_x_o := RegNextWhen(id.x(12 downto 0) @@ pix(2 downto 0), pop)
  outport_pixel_y_o := RegNextWhen(id.y(12 downto 0) @@ pix(5 downto 3), pop)
  outport_pixel_r_o := RegNextWhen(saturate(r), pop)
  outport_pixel_g_o := RegNextWhen(saturate(g), pop)
  outport_pixel_b_o := RegNextWhen(saturate(b), pop)

  // Idle from reset, and from when an end-of-image block is the oldest, until the next image.
  when(img_start_i) { idle := False }.elsewhen(ids.io.pop.valid && id.kind === Kind.EOI) { idle := True }
  // END-CORE
  outport_valid_o := valid
  idle_o := idle
  outport_width_o := img_width_i
  outport_height_o := img_height_i
}

// A block buffer: a Mem of `blocks` 64-sample blocks, each sample written at its position in the block that the
// write count has reached, and read out in order (raster order; for 4:2:0 chroma, an MCU's pixels in turn) through
// an output stage: the Mem's registered read and a skid register, which keeps a sample offered but not taken.
// BEGIN-CORE
// BEGIN-STITCH
case class Sample() extends Bundle {
  val idx = UInt(6 bits) // Its position in its block.
  val data = SInt(32 bits)
}

case class OutputBuffer(blocks: Int, chroma: Boolean) extends Component {
  val io = new Bundle {
    val flush = in(Bool())          // (An image start.)
    val upsample = in(Bool())       // 4:2:0 chroma read order (and levels in pixels).
    val push = slave(Flow(Sample()))
    val pop = in(Bool())
    val data = out(SInt(32 bits))   // The next sample (or, if there's none, the Mem's last read).
    val level = out(UInt(32 bits))  // Samples written and not yet popped (4:2:0 chroma: pixels, four per sample).
  }
  // END-STITCH
  val aw = log2Up(blocks * 64)
  val wrPtr, rdPtr = Reg(UInt(aw bits)) init 0
  val rdValid, skid = Reg(Bool()) init False
  val valid = rdValid || skid
  val popped = io.pop && valid

  // The level (count): 32 bits, as the original's, since after an image's last pixel a 4:2:0 chroma level grows unbounded.
  val count = Reg(UInt(32 bits)) init 0
  when(io.push.valid || popped) {
    count := count + (io.push.valid ? (io.upsample ? U(4, 3 bits) | U(1, 3 bits)) | U(0, 3 bits)) - popped.asUInt
  }
  io.level := count

  // A read is taken (the address advances) when there's a sample to read and the output stage is free or being
  // popped. (Original: a chroma buffer reads while its level counts more than one sample, including the one in its
  // output stage; the Y buffer while its write count is ahead of its reads.)
  val readable = if (chroma) count > 1 else wrPtr =/= rdPtr
  val advance = readable && (!valid || io.pop)

  // 4:2:0 chroma: pixel p of an MCU (in Y block p(7 downto 6), row p(5 downto 3), column p(2 downto 0)) reads row
  // p(7), p(5 downto 4) and column p(6), p(2 downto 1) of the chroma block in slot mcu, which advances every 256
  // pixels. upAddr holds the next read's position. (Original: a flush doesn't clear it, so an image's first read can
  // use the last's.)
  def chromaPos(p: UInt) = (p(7) ## p(5 downto 4) ## p(6) ## p(2 downto 1)).asUInt
  val pix = Reg(UInt(8 bits)) init 0
  val mcu = Reg(UInt(aw - 6 bits)) init 0
  val upAddr = Reg(UInt(6 bits)) init 0
  when(io.push.valid) { wrPtr := wrPtr + 1 }
  when(advance) {
    rdPtr := rdPtr + 1
    pix := pix + 1
    when(pix === 255) { mcu := mcu + 1 }
    upAddr := chromaPos(pix + 1)
  }

  // The Mem: written whenever a sample comes (a flush doesn't stop it), and read every cycle, registered.
  // (Original: the read isn't held, and a pop with no sample shows it.)
  val ram = Mem(SInt(32 bits), blocks * 64)
  ram.write(wrPtr(aw - 1 downto 6) @@ io.push.idx, io.push.data, enable = io.push.valid)
  val rdData = ram.readSync(io.upsample ? (mcu @@ upAddr) | rdPtr)

  // The output stage: the sample read (if a read was taken), or the skid register's, which takes a read sample that
  // isn't popped and holds it until it is.
  rdValid := advance
  skid := valid && !io.pop
  val skidData = RegNextWhen(rdData, rdValid && !skid && !io.pop)
  io.data := skid ? skidData | rdData

  when(io.flush) {
    count := 0
    wrPtr := 0
    rdPtr := 0
    pix := 0
    mcu := 0
    rdValid := False
    skid := False
  }
  // END-CORE
}
// END-COMPONENT

object Main extends App {
  // (Device.NONE: the default device marks StreamFifo's async-read Mem `ram_style = "distributed"`, for Vivado.)
  SpinalConfig(targetDirectory = args(0), genLineComments = true, device = Device.NONE,
    defaultConfigForClockDomains = ClockDomainConfig(resetKind = SYNC)).generateVerilog(JpegOutput())
}

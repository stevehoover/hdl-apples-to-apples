// core_jpeg's jpeg_output (../SPEC.md) in Chisel: the decoder's output stage. The 2-D IDCT's samples (each block's 64
// in column order, with the block's id: its kind and position) are written by position into three block buffers, Y, Cb
// and Cr (OutputBuffer: a Mem, a level count and a one-sample output stage), and each Y block's id into a
// chisel3.util.Queue (its fullness a flag beside its pointers, not a count). Once a block is buffered in all three
// (4:2:0: a whole MCU), its pixels are read out one per cycle in raster order (in 4:2:0, each chroma sample for a 2x2
// of pixels), converted to RGB and registered as the output, with their coordinates from the id. The buffer's interface
// (separate IO vals, the push a Valid of a Sample bundle), its instantiation (a Scala function, for all three) and the
// Queue's are the stitching. Like jpeg-input, the component is a RawModule with the host's ports, clk_i and rst_i (a
// Bool: synchronous) its implicit clock and reset. Behavior is the original's, quirks included (noted "Original:");
// reset clears only control state.
//> using scala 2.13.18
//> using dep org.chipsalliance::chisel:7.17.0
//> using plugin org.chipsalliance:::chisel-plugin:7.17.0

// BEGIN-COMPONENT
import chisel3._
import chisel3.util._

// BEGIN-CORE
object Mode extends ChiselEnum { val Monochrome, YCbCr444, YCbCr420, Unsupported = Value }
object Kind extends ChiselEnum { val Y, Cb, Cr, Eoi = Value } // Eoi: the blocks after an image's last.
class BlockId extends Bundle {
  val kind = Kind()
  val y = UInt(14.W) // The block's position, in blocks.
  val x = UInt(16.W)
}
// END-CORE

class JpegOutput extends RawModule with ImplicitClock with ImplicitReset {
  override def desiredName = "jpeg_output"
  val clk_i = IO(Input(Clock()))
  val rst_i, img_start_i, img_end_i, inport_valid_i, outport_accept_i = IO(Input(Bool()))
  val img_width_i, img_height_i = IO(Input(UInt(16.W)))
  val img_mode_i = IO(Input(Mode()))
  val inport_data_i = IO(Input(SInt(32.W)))
  val inport_idx_i = IO(Input(UInt(6.W)))
  val inport_id_i = IO(Input(UInt(32.W)))
  val inport_accept_o, outport_valid_o, idle_o = IO(Output(Bool()))
  val outport_width_o, outport_height_o, outport_pixel_x_o, outport_pixel_y_o = IO(Output(UInt(16.W)))
  val outport_pixel_r_o, outport_pixel_g_o, outport_pixel_b_o = IO(Output(UInt(8.W)))
  override protected def implicitClock = clk_i
  override protected def implicitReset = rst_i

  // BEGIN-CORE
  import Kind._

  // Samples go to their kind's buffer, end-of-image blocks' to all three; each Y block's id, with its first sample,
  // to the FIFO.
  val inId = inport_id_i.asTypeOf(new BlockId)
  def push(kind: Kind.Type) = inport_valid_i && inId.kind.isOneOf(kind, Eoi)
  val upsample = img_mode_i === Mode.YCbCr420
  val pop = Wire(Bool())

  // BEGIN-STITCH
  def buffer(blocks: Int, chroma: Boolean, kind: Kind.Type) = {
    val buffer = Module(new OutputBuffer(blocks, chroma))
    buffer.flush := img_start_i
    buffer.upsample := upsample
    buffer.push.valid := push(kind)
    buffer.push.bits.idx := inport_idx_i
    buffer.push.bits.data := inport_data_i
    buffer.pop := pop
    buffer
  }
  val (y, cb, cr) = (buffer(8, chroma = false, Y), buffer(4, chroma = true, Cb), buffer(4, chroma = true, Cr))
  val ids = Wire(Decoupled(new BlockId))
  ids.bits := inId
  val id = Queue(ids, 8, flush = Some(img_start_i)) // The oldest Y block's: the one being output.
  // END-STITCH
  ids.valid := push(Y) && inport_idx_i === 0.U && !img_start_i // (A flush takes no push, unlike Queue's.)

  // Blocks are taken while there's room for two more Y blocks and a chroma block's worth of 4:2:0 pixels, and
  // always once idle. (Original: the Cr level stands for both chroma buffers'.)
  val idle = RegInit(true.B)
  inport_accept_o := y.level <= 384.U && cr.level <= 128.U || idle

  // Read-out: a block's 64 pixels (pix), one per cycle that the output register is free, from when it's buffered
  // (4:2:0: its whole MCU, for the first of the MCU's four Y blocks, counted by quad). (Original: an unsupported
  // mode waits as 4:2:0 does.)
  val active, valid = RegInit(false.B)
  val pix = RegInit(0.U(6.W))
  val quad = RegInit(0.U(2.W))
  pop := active && (!valid || outport_accept_i)
  id.ready := pop && pix === 63.U
  def buffered(n: Int, buffers: OutputBuffer*) = buffers.map(_.level >= n.U).reduce(_ && _)
  when(img_start_i) {
    active := false.B
    pix := 0.U
    quad := 0.U
  }.elsewhen(!active) {
    active := MuxLookup(img_mode_i, quad =/= 0.U || buffered(256, y, cb, cr))(
      Seq(Mode.Monochrome -> buffered(64, y), Mode.YCbCr444 -> buffered(64, y, cb, cr)))
  }.elsewhen(pop) {
    pix := pix + 1.U
    when(pix === 63.U) {
      active := false.B
      when(upsample) { quad := quad + 1.U }
    }
  }

  // Color conversion (JFIF YCbCr to RGB, coefficients in 1/4096ths, with the original's 32-bit products; samples
  // are centered on 0), saturated.
  def scaled(c: SInt, k: Int) = (c * k.S)(31, 0).asSInt >> 12
  def saturate(v: SInt) = Mux(v < 0.S, 0.U, Mux(v > 255.S, 255.U, v(7, 0)))
  val luma = y.data + 128.S
  val mono = img_mode_i === Mode.Monochrome
  val r = Mux(mono, luma, luma + scaled(cr.data, 5743))                              // 1.402 Cr
  val g = Mux(mono, luma, luma - scaled(cb.data, 1410) - scaled(cr.data, 2925)) // 0.34414 Cb, 0.71414 Cr
  val b = Mux(mono, luma, luma + scaled(cb.data, 7258))                              // 1.772 Cb

  // The output pixel, registered as it's popped (at its block's position x 8, plus its column and row), valid
  // unless it's an end-of-image block's.
  when(!valid || outport_accept_i) { valid := active && id.bits.kind =/= Eoi }
  outport_pixel_x_o := RegEnable(id.bits.x(12, 0) ## pix(2, 0), pop)
  outport_pixel_y_o := RegEnable(id.bits.y(12, 0) ## pix(5, 3), pop)
  outport_pixel_r_o := RegEnable(saturate(r), pop)
  outport_pixel_g_o := RegEnable(saturate(g), pop)
  outport_pixel_b_o := RegEnable(saturate(b), pop)

  // Idle from reset, and from when an end-of-image block is the oldest, until the next image.
  when(img_start_i) { idle := false.B }.elsewhen(id.valid && id.bits.kind === Eoi) { idle := true.B }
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
class Sample extends Bundle {
  val idx = UInt(6.W) // Its position in its block.
  val data = SInt(32.W)
}

class OutputBuffer(blocks: Int, chroma: Boolean) extends Module {
  val flush, upsample, pop = IO(Input(Bool())) // flush: an image start; upsample: 4:2:0 (for chroma).
  val push = IO(Flipped(Valid(new Sample)))
  val data = IO(Output(SInt(32.W)))  // The next sample (or, if there's none, the Mem's last read).
  val level = IO(Output(UInt(32.W))) // Samples written and not yet popped (4:2:0 chroma: pixels, four per sample).
  // END-STITCH
  val aw = log2Ceil(blocks * 64)
  val up = chroma.B && upsample
  val wrPtr, rdPtr = RegInit(0.U(aw.W))
  val rdValid, skid = RegInit(false.B)
  val valid = rdValid || skid

  // The level: 32 bits, as the original's, since after an image's last pixel a 4:2:0 chroma level grows unbounded.
  val count = RegInit(0.U(32.W))
  when(push.valid || pop && valid) { count := count + Mux(push.valid, Mux(up, 4.U, 1.U), 0.U) - (pop && valid) }
  level := count

  // A read is taken (the address advances) when there's a sample to read and the output stage is free or being
  // popped. (Original: a chroma buffer reads while its level counts more than one sample, including the one in its
  // output stage; the Y buffer while its write count is ahead of its reads.)
  val readable = if (chroma) count > 1.U else wrPtr =/= rdPtr
  val advance = readable && (!valid || pop)

  // 4:2:0 chroma: pixel p of an MCU (in Y block p(7, 6), row p(5, 3), column p(2, 0)) reads row p(7) ## p(5, 4)
  // and column p(6) ## p(2, 1) of the chroma block in slot mcu, which advances every 256 pixels. upAddr holds the
  // next read's position. (Original: a flush doesn't clear it, so an image's first read can use the last's.)
  def chromaPos(p: UInt) = p(7) ## p(5, 4) ## p(6) ## p(2, 1)
  val pix = RegInit(0.U(8.W))
  val mcu = RegInit(0.U((aw - 6).W))
  val upAddr = RegInit(0.U(6.W))
  when(push.valid) { wrPtr := wrPtr + 1.U }
  when(advance) {
    rdPtr := rdPtr + 1.U
    pix := pix + 1.U
    when(pix === 255.U) { mcu := mcu + 1.U }
    upAddr := chromaPos(pix + 1.U)
  }

  // The Mem: written whenever a sample comes (a flush doesn't stop it), and read every cycle, registered. (Not a
  // SyncReadMem: firtool registers its address, so a read of an address being written would get the new value.)
  // (Original: the read isn't held, and a pop with no sample shows it.)
  val ram = Mem(blocks * 64, SInt(32.W))
  when(push.valid) { ram(wrPtr(aw - 1, 6) ## push.bits.idx) := push.bits.data }
  val rdData = RegNext(ram(Mux(up, mcu ## upAddr, rdPtr)))

  // The output stage: the sample read (if a read was taken), or the skid register's, which takes a read sample that
  // isn't popped and holds it until it is.
  rdValid := advance
  skid := valid && !pop
  val skidData = RegEnable(rdData, rdValid && !skid && !pop)
  data := Mux(skid, skidData, rdData)

  when(flush) {
    count := 0.U
    wrPtr := 0.U
    rdPtr := 0.U
    pix := 0.U
    mcu := 0.U
    rdValid := false.B
    skid := false.B
  }
  // END-CORE
}
// END-COMPONENT

object Main extends App {
  _root_.circt.stage.ChiselStage.emitSystemVerilogFile(new JpegOutput, Array("--target-dir", args(0)),
    Array("-disable-all-randomization", "-strip-debug-info", "-default-layer-specialization=enable"))
}

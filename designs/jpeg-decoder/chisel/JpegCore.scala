// core_jpeg's jpeg_core (../SPEC.md) in Chisel: the whole baseline JPEG decoder, JPEG file bytes in and RGB pixels
// with their coordinates out, as a pipeline of the original's stages:
//
//   JpegInput   markers and segments: DQT bodies to JpegDqt, the frame header (Image) to the stages, scan bytes
//   BitBuffer   the scan's next 32 bits, from any bit position
//   McuProc     Huffman decoding of each block's coefficients (with JpegDht, the standard tables generated from T.81
//               Annex K at elaboration, and McuId, each block's kind and position)
//   JpegDqt     dequantization, and zig-zag order to row-major
//   JpegIdct2d  the 2-D IDCT (block buffers and JpegIdct, for rows and for columns)
//   JpegOutput  YCbCr to RGB (4:2:0 chroma upsampled) and the pixel output
//
// Flow control: the bit buffer holds back scan bytes when full; a block's decoding starts only when the IDCT can take
// it; the output stage holds back IDCT blocks when its buffers are full. JpegInput, JpegIdct2d (with JpegIdct) and
// JpegOutput are this language's jpeg-input, jpeg-idct2d and jpeg-output designs, reused as RawModules with the
// host's ports (each file's header says what changed); the new stages are Modules on the implicit clock and reset,
// with Chisel bundles for interfaces (Valid, Decoupled, and bidirectional bundles connected with <>). Throughout,
// reset (and an image start) clears only control state, and the RAMs are Mems read into registers, the original's
// timing. The original's writable Huffman tables (SUPPORT_WRITABLE_DHT) aren't implemented: the host uses the
// standard ones, and DHT segments are accepted and ignored, as there. JpegCore only connects the stages: its core is
// stitching.
//> using scala 2.13.18
//> using dep org.chipsalliance::chisel:7.17.0
//> using plugin org.chipsalliance:::chisel-plugin:7.17.0

// BEGIN-COMPONENT
import chisel3._
import chisel3.util._

// The frame header's fields, and the image's start and end, for the stages.
// BEGIN-CORE
// BEGIN-STITCH
class Image extends Bundle {
  val start, end = Bool()
  val width, height = UInt(16.W)
  val mode = Mode()
  val tables = Vec(3, UInt(2.W)) // Quantization tables: Y, Cb, Cr.
}
// END-STITCH
// END-CORE

class JpegCore extends RawModule with ImplicitClock with ImplicitReset {
  override def desiredName = "jpeg_core"
  val clk_i = IO(Input(Clock()))
  val rst_i, inport_valid_i, inport_last_i, outport_accept_i = IO(Input(Bool()))
  val inport_data_i = IO(Input(UInt(32.W))) // JPEG file bytes, four per word (AXI-Stream).
  val inport_strb_i = IO(Input(UInt(4.W)))
  val inport_accept_o, outport_valid_o, idle_o = IO(Output(Bool()))
  val outport_width_o, outport_height_o, outport_pixel_x_o, outport_pixel_y_o = IO(Output(UInt(16.W)))
  val outport_pixel_r_o, outport_pixel_g_o, outport_pixel_b_o = IO(Output(UInt(8.W)))
  override protected def implicitClock = clk_i
  override protected def implicitReset = rst_i

  // BEGIN-CORE
  // BEGIN-STITCH
  val input = Module(new JpegInput)
  input.clk_i := clk_i
  input.rst_i := rst_i
  input.inport_valid_i := inport_valid_i
  input.inport_data_i := inport_data_i
  input.inport_strb_i := inport_strb_i
  input.inport_last_i := inport_last_i
  input.dqt_cfg_accept_i := true.B
  input.dht_cfg_accept_i := true.B
  inport_accept_o := input.inport_accept_o
  val img = Wire(new Image)
  img.start := input.img_start_o
  img.end := input.img_end_o
  img.width := input.img_width_o
  img.height := input.img_height_o
  img.mode := input.img_mode_o
  img.tables := VecInit(input.img_dqt_table_y_o, input.img_dqt_table_cb_o, input.img_dqt_table_cr_o)

  val bits = withReset(rst_i || img.start) { Module(new BitBuffer) }
  bits.in.valid := input.data_valid_o
  bits.in.bits := input.data_data_o
  bits.last := input.data_last_o
  input.data_accept_i := bits.in.ready

  val mcu = Module(new McuProc)
  mcu.img := img
  mcu.in <> bits.out
  Module(new JpegDht).io <> mcu.lookup

  val dqt = Module(new JpegDqt)
  dqt.img := img
  dqt.cfg.valid := input.dqt_cfg_valid_o
  dqt.cfg.bits.data := input.dqt_cfg_data_o
  dqt.cfg.bits.last := input.dqt_cfg_last_o
  dqt.in <> mcu.out

  val idct = Module(new JpegIdct2d)
  idct.clk_i := clk_i
  idct.rst_i := rst_i
  idct.img_start_i := img.start
  idct.img_end_i := img.end
  idct.inport_valid_i := dqt.out.coeff.valid
  idct.inport_data_i := dqt.out.coeff.bits.data.asSInt
  idct.inport_idx_i := dqt.out.coeff.bits.idx
  idct.inport_id_i := dqt.out.coeff.bits.id.asUInt
  idct.inport_eob_i := dqt.out.eob
  dqt.out.space := idct.inport_accept_o

  val output = Module(new JpegOutput)
  output.clk_i := clk_i
  output.rst_i := rst_i
  output.img_start_i := img.start
  output.img_end_i := img.end
  output.img_width_i := img.width
  output.img_height_i := img.height
  output.img_mode_i := img.mode
  output.inport_valid_i := idct.outport_valid_o
  output.inport_data_i := idct.outport_data_o
  output.inport_idx_i := idct.outport_idx_o
  output.inport_id_i := idct.outport_id_o
  output.outport_accept_i := outport_accept_i
  idct.outport_accept_i := output.inport_accept_o
  outport_valid_o := output.outport_valid_o
  outport_width_o := output.outport_width_o
  outport_height_o := output.outport_height_o
  outport_pixel_x_o := output.outport_pixel_x_o
  outport_pixel_y_o := output.outport_pixel_y_o
  outport_pixel_r_o := output.outport_pixel_r_o
  outport_pixel_g_o := output.outport_pixel_g_o
  outport_pixel_b_o := output.outport_pixel_b_o
  idle_o := output.idle_o
  // END-STITCH
  // END-CORE
}
// END-COMPONENT

object Main extends App {
  _root_.circt.stage.ChiselStage.emitSystemVerilogFile(new JpegCore, Array("--target-dir", args(0)),
    Array("-disable-all-randomization", "-strip-debug-info", "-default-layer-specialization=enable"))
}

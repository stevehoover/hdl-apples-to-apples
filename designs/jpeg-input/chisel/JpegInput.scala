// core_jpeg's jpeg_input (../SPEC.md) in Chisel: a RawModule (no implicit clock and reset ports) named by
// desiredName, whose ports are named after their vals, with clk_i and rst_i (a Bool: a synchronous reset) as its
// implicit clock and reset. The original's 18 states are a phase (ChiselEnum) and the kind of segment it's in.
//> using scala 2.13.18
//> using dep org.chipsalliance::chisel:7.17.0
//> using plugin org.chipsalliance:::chisel-plugin:7.17.0

// BEGIN-COMPONENT
import chisel3._
import chisel3.util._

// BEGIN-CORE
object Phase extends ChiselEnum { val Idle, Active, LengthHigh, LengthLow, Segment, ScanData = Value }
object Kind extends ChiselEnum { val Skipped, Dqt, Dht, Sof, Sos = Value }
object Mode extends ChiselEnum { val Monochrome, YCbCr444, YCbCr420, Unsupported = Value }

class Component extends Bundle {
  val factors = UInt(8.W) // Horizontal and vertical sampling factors.
  val table = UInt(2.W)   // Quantization table.
}
class FrameHeader extends Bundle {
  val height, width = UInt(16.W)
  val numComponents = UInt(8.W)
  val components = Vec(3, new Component) // Y, Cb, Cr.
}
// END-CORE

class JpegInput extends RawModule with ImplicitClock with ImplicitReset {
  override def desiredName = "jpeg_input"
  val clk_i = IO(Input(Clock()))
  val rst_i = IO(Input(Bool()))
  val inport_valid_i, inport_last_i, dqt_cfg_accept_i, dht_cfg_accept_i, data_accept_i = IO(Input(Bool()))
  val inport_data_i = IO(Input(UInt(32.W)))
  val inport_strb_i = IO(Input(UInt(4.W)))
  val inport_accept_o, img_start_o, img_end_o = IO(Output(Bool()))
  val img_width_o, img_height_o = IO(Output(UInt(16.W)))
  val img_mode_o, img_dqt_table_y_o, img_dqt_table_cb_o, img_dqt_table_cr_o = IO(Output(UInt(2.W)))
  val dqt_cfg_valid_o, dqt_cfg_last_o, dht_cfg_valid_o, dht_cfg_last_o, data_valid_o, data_last_o = IO(Output(Bool()))
  val dqt_cfg_data_o, dht_cfg_data_o, data_data_o = IO(Output(UInt(8.W)))
  override protected def implicitClock = clk_i
  override protected def implicitReset = rst_i

  // BEGIN-CORE
  import Phase._
  val phase = RegInit(Idle)
  val kind = Reg(Kind())
  val length = Reg(UInt(16.W)) // Segment bytes left.
  val accept = Wire(Bool())    // Of the current byte.
  val consumed = inport_valid_i && accept

  // The bytes of each word in turn, least significant first; a word with `last` ends at its first byte.
  val byteIndex = RegInit(0.U(2.W))
  val byte = Mux(inport_strb_i(byteIndex), inport_data_i.asTypeOf(Vec(4, UInt(8.W)))(byteIndex), 0.U)
  val previous = RegInit(0.U(8.W))
  when(consumed) {
    byteIndex := Mux(inport_last_i, 0.U, byteIndex + 1.U)
    previous := Mux(inport_last_i, 0.U, byte)
  }
  inport_accept_o := (byteIndex === 3.U || inport_last_i) && accept

  // Markers: FF and a code.
  def marker(code: Int) = inport_valid_i && previous === 0xFF.U && byte === code.U
  val soi = marker(0xD8)
  val eoi = marker(0xD9)
  val stuffing = marker(0x00)
  val segments = Seq(0xDB -> Kind.Dqt, 0xC4 -> Kind.Dht, 0xDA -> Kind.Sos, 0xC0 -> Kind.Sof) ++
    (Seq(0xC2, 0xDD, 0xFE) ++ (0xD0 to 0xD7) ++ (0xE0 to 0xEF)).map(_ -> Kind.Skipped) // (Unsupported.)

  switch(phase) {
    is(Idle) { when(soi) { phase := Active } }
    is(Active) {
      when(eoi) { phase := Idle }
      for ((code, k) <- segments) when(marker(code)) { phase := LengthHigh; kind := k }
    }
    is(LengthHigh) { when(inport_valid_i) { phase := LengthLow } }
    is(LengthLow) { // (Of the length, only the low byte counts.)
      when(inport_valid_i) { phase := Segment; length := byte.pad(16) - 2.U }
    }
    is(Segment) {
      when(consumed) {
        length := length - 1.U
        when(length <= 1.U) { phase := Mux(kind === Kind.Sos, ScanData, Active) }
      }
    }
    is(ScanData) { when(eoi) { phase := Idle } }
  }
  when(consumed && inport_last_i) { phase := Idle }

  // Table streams, and the scan data, each byte held until the next shows it isn't EOI's FF (or stuffing).
  def in(k: Kind.Type) = phase === Segment && kind === k
  dqt_cfg_valid_o := in(Kind.Dqt) && inport_valid_i
  dht_cfg_valid_o := in(Kind.Dht) && inport_valid_i
  val segmentLast = inport_last_i || length === 1.U
  // END-CORE
  dqt_cfg_data_o := byte
  dht_cfg_data_o := byte
  dqt_cfg_last_o := segmentLast
  dht_cfg_last_o := segmentLast
  // BEGIN-CORE
  accept := MuxCase(true.B, Seq(in(Kind.Dqt) -> dqt_cfg_accept_i, in(Kind.Dht) -> dht_cfg_accept_i,
                                (phase === ScanData) -> (data_accept_i || stuffing)))

  val held = RegInit(false.B)
  when(inport_valid_i && data_accept_i) { held := phase === ScanData && !stuffing && !eoi }
    .elsewhen(phase =/= ScanData) { held := false.B }
  data_valid_o := held && inport_valid_i && !eoi
  data_data_o := RegEnable(byte, inport_valid_i && data_accept_i)
  data_last_o := held && eoi // (A cycle late.)

  // The frame header (SOF0), its fields by index, cleared at each SOF0 marker.
  val header = RegInit(0.U.asTypeOf(new FrameHeader))
  val index = Reg(UInt(6.W))
  val mode = RegInit(Mode.Unsupported)
  when(phase === LengthHigh) { index := 0.U }
  when(in(Kind.Sof)) {
    when(consumed) { index := index + 1.U }
    switch(index) {
      is(1.U) { header.height := byte ## 0.U(8.W) }
      is(2.U) { header.height := header.height(15, 8) ## byte }
      is(3.U) { header.width := byte ## 0.U(8.W) }
      is(4.U) { header.width := header.width(15, 8) ## byte }
      is(5.U) { header.numComponents := byte }
    }
    for ((c, i) <- header.components.zipWithIndex) {
      when(index === (7 + 3 * i).U) { c.factors := byte }
      when(index === (8 + 3 * i).U) { c.table := byte }
    }
    when(consumed && length <= 1.U && !inport_last_i) { // The end.
      val Seq(y, cb, cr) = header.components.map(_.factors)
      when(header.numComponents === 1.U) { mode := Mode.Monochrome }
        .elsewhen(header.numComponents === 3.U && cb === 0x11.U && cr === 0x11.U) {
          when(y === 0x11.U) { mode := Mode.YCbCr444 }.elsewhen(y === 0x22.U) { mode := Mode.YCbCr420 }
        }
    }
  }
  when(marker(0xC0)) {
    header := 0.U.asTypeOf(header)
    mode := Mode.Unsupported
  }

  // Image start and end.
  val started = RegInit(false.B)
  val ended = RegInit(true.B)
  img_end_o := ended || eoi
  when(eoi) { ended := true.B }
  when(phase === Idle && soi) {
    started := true.B
    ended := false.B
  }
  when(marker(0xDA)) { started := false.B }
  // END-CORE
  img_start_o := started
  img_height_o := header.height
  img_width_o := header.width
  img_mode_o := mode.asUInt
  img_dqt_table_y_o := header.components(0).table
  img_dqt_table_cb_o := header.components(1).table
  img_dqt_table_cr_o := header.components(2).table
}
// END-COMPONENT

object Main extends App {
  _root_.circt.stage.ChiselStage.emitSystemVerilogFile(new JpegInput, Array("--target-dir", args(0)),
    Array("-disable-all-randomization", "-strip-debug-info", "-default-layer-specialization=enable"))
}

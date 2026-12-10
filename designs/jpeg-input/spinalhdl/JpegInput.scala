// core_jpeg's jpeg_input (../SPEC.md) in SpinalHDL: a Component named by setDefinitionName, with its ports declared
// directly (not in an `io` bundle, so unprefixed), and its default clock domain's pulled wires renamed clk_i and
// rst_i (synchronous, by SpinalConfig). The original's 18 states are a spinal.lib.fsm StateMachine and the kind of
// segment it's in.
//> using scala 2.13.16
//> using dep com.github.spinalhdl::spinalhdl-core:1.15.1
//> using dep com.github.spinalhdl::spinalhdl-lib:1.15.1
//> using plugin com.github.spinalhdl::spinalhdl-idsl-plugin:1.15.1

// BEGIN-COMPONENT
import spinal.core._
import spinal.lib._
import spinal.lib.fsm._

// BEGIN-CORE
object Kind extends SpinalEnum { val SKIPPED, DQT, DHT, SOF, SOS = newElement() }
object Mode extends SpinalEnum(binarySequential) { val MONOCHROME, YCBCR_444, YCBCR_420, UNSUPPORTED = newElement() }

case class ColorComponent() extends Bundle {
  val factors = Bits(8 bits) // Horizontal and vertical sampling factors.
  val table = Bits(2 bits)   // Quantization table.
}
case class FrameHeader() extends Bundle {
  val height, width = UInt(16 bits)
  val numComponents = UInt(8 bits)
  val components = Vec.fill(3)(ColorComponent()) // Y, Cb, Cr.
}
// END-CORE

case class JpegInput() extends Component {
  setDefinitionName("jpeg_input")
  ClockDomain.current.renamePulledWires(clock = "clk_i", reset = "rst_i")
  val inport_valid_i, inport_last_i, dqt_cfg_accept_i, dht_cfg_accept_i, data_accept_i = in(Bool())
  val inport_data_i = in(Bits(32 bits))
  val inport_strb_i = in(Bits(4 bits))
  val inport_accept_o, img_start_o, img_end_o = out(Bool())
  val img_width_o, img_height_o = out(UInt(16 bits))
  val img_mode_o, img_dqt_table_y_o, img_dqt_table_cb_o, img_dqt_table_cr_o = out(Bits(2 bits))
  val dqt_cfg_valid_o, dqt_cfg_last_o, dht_cfg_valid_o, dht_cfg_last_o, data_valid_o, data_last_o = out(Bool())
  val dqt_cfg_data_o, dht_cfg_data_o, data_data_o = out(Bits(8 bits))

  // BEGIN-CORE
  val kind = Reg(Kind())
  val length = Reg(UInt(16 bits)) // Segment bytes left.
  val accept = Bool()             // Of the current byte.
  val consumed = inport_valid_i && accept

  // The bytes of each word in turn, least significant first; a word with `last` ends at its first byte.
  val byteIndex = Reg(UInt(2 bits)) init 0
  val byte = inport_strb_i(byteIndex) ? inport_data_i.subdivideIn(8 bits)(byteIndex) | B(0, 8 bits)
  val previous = Reg(Bits(8 bits)) init 0
  when(consumed) {
    byteIndex := byteIndex + 1
    previous := byte
    when(inport_last_i) {
      byteIndex := 0
      previous := 0
    }
  }
  inport_accept_o := (byteIndex === 3 || inport_last_i) && accept

  // Markers: FF and a code.
  def marker(code: Int) = inport_valid_i && previous === 0xFF && byte === code
  val soi = marker(0xD8)
  val eoi = marker(0xD9)
  val stuffing = marker(0x00)
  def segments = Seq(0xDB -> Kind.DQT, 0xC4 -> Kind.DHT, 0xDA -> Kind.SOS, 0xC0 -> Kind.SOF) ++
    (Seq(0xC2, 0xDD, 0xFE) ++ (0xD0 to 0xD7) ++ (0xE0 to 0xEF)).map(_ -> Kind.SKIPPED) // (Unsupported.)

  val fsm = new StateMachine {
    val idle = makeInstantEntry()
    val active, lengthHigh, lengthLow, segment, scanData = new State
    idle.whenIsActive { when(soi) { goto(active) } }
    active.whenIsActive {
      when(eoi) { goto(idle) }
      for ((code, k) <- segments) when(marker(code)) { kind := k; goto(lengthHigh) }
    }
    lengthHigh.whenIsActive { when(inport_valid_i) { goto(lengthLow) } }
    lengthLow.whenIsActive { // (Of the length, only the low byte counts.)
      when(inport_valid_i) { length := byte.asUInt.resize(16 bits) - 2; goto(segment) }
    }
    segment.whenIsActive {
      when(consumed) {
        length := length - 1
        when(length <= 1) { when(kind === Kind.SOS) { goto(scanData) } otherwise { goto(active) } }
      }
    }
    scanData.whenIsActive { when(eoi) { goto(idle) } }
    always { when(consumed && inport_last_i) { goto(idle) } }
  }
  val scanning = fsm.isActive(fsm.scanData)

  // Table streams, and the scan data, each byte held until the next shows it isn't EOI's FF (or stuffing).
  def inSegment(k: Kind.E) = fsm.isActive(fsm.segment) && kind === k
  dqt_cfg_valid_o := inSegment(Kind.DQT) && inport_valid_i
  dht_cfg_valid_o := inSegment(Kind.DHT) && inport_valid_i
  val segmentLast = inport_last_i || length === 1
  // END-CORE
  dqt_cfg_data_o := byte
  dht_cfg_data_o := byte
  dqt_cfg_last_o := segmentLast
  dht_cfg_last_o := segmentLast
  // BEGIN-CORE
  accept := True
  when(inSegment(Kind.DQT)) { accept := dqt_cfg_accept_i }
  when(inSegment(Kind.DHT)) { accept := dht_cfg_accept_i }
  when(scanning) { accept := data_accept_i || stuffing }

  val held = Reg(Bool()) init False
  when(inport_valid_i && data_accept_i) { held := scanning && !stuffing && !eoi }
    .elsewhen(!scanning) { held := False }
  data_valid_o := held && inport_valid_i && !eoi
  data_data_o := RegNextWhen(byte, inport_valid_i && data_accept_i)
  data_last_o := held && eoi // (A cycle late.)

  // The frame header (SOF0), its fields by index, cleared at each SOF0 marker.
  val header = RegInit(FrameHeader().getZero)
  val index = Reg(UInt(6 bits))
  val mode = RegInit(Mode.UNSUPPORTED)
  when(fsm.isActive(fsm.lengthHigh)) { index := 0 }.elsewhen(inSegment(Kind.SOF) && consumed) { index := index + 1 }
  when(inSegment(Kind.SOF)) {
    switch(index) {
      is(1) { header.height := (byte ## B(0, 8 bits)).asUInt }
      is(2) { header.height(7 downto 0) := byte.asUInt }
      is(3) { header.width := (byte ## B(0, 8 bits)).asUInt }
      is(4) { header.width(7 downto 0) := byte.asUInt }
      is(5) { header.numComponents := byte.asUInt }
    }
    for ((c, i) <- header.components.zipWithIndex) {
      when(index === 7 + 3 * i) { c.factors := byte }
      when(index === 8 + 3 * i) { c.table := byte(1 downto 0) }
    }
    when(consumed && length <= 1 && !inport_last_i) { // The end.
      val Seq(y, cb, cr) = header.components.toSeq.map(_.factors)
      when(header.numComponents === 1) { mode := Mode.MONOCHROME }
        .elsewhen(header.numComponents === 3 && cb === 0x11 && cr === 0x11) {
          when(y === 0x11) { mode := Mode.YCBCR_444 }.elsewhen(y === 0x22) { mode := Mode.YCBCR_420 }
        }
    }
  }
  when(marker(0xC0)) {
    header.clearAll()
    mode := Mode.UNSUPPORTED
  }

  // Image start and end.
  val started = Reg(Bool()) init False
  val ended = Reg(Bool()) init True
  img_end_o := ended || eoi
  when(eoi) { ended := True }
  when(fsm.isActive(fsm.idle) && soi) {
    started := True
    ended := False
  }
  when(marker(0xDA)) { started := False }
  // END-CORE
  img_start_o := started
  img_height_o := header.height
  img_width_o := header.width
  img_mode_o := mode.asBits
  img_dqt_table_y_o := header.components(0).table
  img_dqt_table_cb_o := header.components(1).table
  img_dqt_table_cr_o := header.components(2).table
}
// END-COMPONENT

object Main extends App {
  SpinalConfig(targetDirectory = args(0), defaultConfigForClockDomains = ClockDomainConfig(resetKind = SYNC))
    .generateVerilog(JpegInput())
}

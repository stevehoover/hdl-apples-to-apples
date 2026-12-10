// core_jpeg's jpeg_input (../../jpeg-input/SPEC.md) in DFHDL: the jpeg-input design's
// (../../jpeg-input/dfhdl/JpegInput.scala), copied as a team reuses its own designs, a sub-design of jpeg_core here.
// Changed for composition only: the `//> using` directives are JpegCore.scala's, and the code-tier markers (its
// interface and its outputs' wiring are stitching: METRICS.md "Code tiers"). Its Mode enum is shared with the other
// stages. The original's 18 states are a phase and the kind of segment it's in.

// BEGIN-COMPONENT
import dfhdl.*
import dfhdl.hw.constraints.timing

// BEGIN-CORE
enum Phase extends Encoded:
  case Idle, Active, LengthHigh, LengthLow, Segment, ScanData
enum Kind extends Encoded:
  case Skipped, Dqt, Dht, Sof, Sos
enum Mode extends Encoded:
  case Monochrome, YCbCr444, YCbCr420, Unsupported

// BEGIN-STITCH
@hw.annotation.setName("jpeg_input")
@timing.clock(portName = "clk_i", inclusionPolicy = _.alwaysattop)
@timing.reset(portName = "rst_i", inclusionPolicy = _.alwaysattop)
class JpegInput extends RTDesign:
  val inport_valid_i, inport_last_i, dqt_cfg_accept_i, dht_cfg_accept_i, data_accept_i = Bit <> IN
  val inport_data_i = Bits(32) <> IN
  val inport_strb_i = Bits(4)  <> IN
  val inport_accept_o, img_start_o, img_end_o = Bit <> OUT
  val img_width_o, img_height_o = UInt(16) <> OUT
  val img_mode_o, img_dqt_table_y_o, img_dqt_table_cb_o, img_dqt_table_cr_o = Bits(2) <> OUT
  val dqt_cfg_valid_o, dqt_cfg_last_o, dht_cfg_valid_o, dht_cfg_last_o, data_valid_o, data_last_o = Bit <> OUT
  val dqt_cfg_data_o, dht_cfg_data_o, data_data_o = Bits(8) <> OUT
  // END-STITCH

  val phase  = Phase    <> VAR.REG init Phase.Idle
  val kind   = Kind     <> VAR.REG
  val length = UInt(16) <> VAR.REG // Segment bytes left.
  val inDqt  = phase == Phase.Segment && kind == Kind.Dqt
  val inDht  = phase == Phase.Segment && kind == Kind.Dht
  val inSof  = phase == Phase.Segment && kind == Kind.Sof
  val scanning = phase == Phase.ScanData

  // The bytes of each word in turn, least significant first; a word with `last` ends at its first byte.
  val byteIndex = UInt(2) <> VAR.REG init 0
  val bytes     = inport_data_i.as(Bits(8) X 4) // (The most significant first.)
  val data      = if (inport_strb_i(byteIndex)) bytes(3 - byteIndex) else h"00"
  val previous  = Bits(8) <> VAR.REG init h"00"

  // Markers: FF and a code.
  def marker(code: Int) = inport_valid_i && previous == h"FF" && data.uint == code
  val soi      = marker(0xD8)
  val eoi      = marker(0xD9)
  val stuffing = marker(0x00)
  val segments = Seq(0xDB -> Kind.Dqt, 0xC4 -> Kind.Dht, 0xDA -> Kind.Sos, 0xC0 -> Kind.Sof) ++
    (Seq(0xC2, 0xDD, 0xFE) ++ (0xD0 to 0xD7) ++ (0xE0 to 0xEF)).map(_ -> Kind.Skipped) // (Unsupported.)

  val accept: Bit <> VAL = // Of the current byte.
    if (inDqt) dqt_cfg_accept_i
    else if (inDht) dht_cfg_accept_i
    else if (scanning) data_accept_i || stuffing
    else 1
  val consumed = inport_valid_i && accept
  inport_accept_o := (byteIndex == 3 || inport_last_i) && accept
  if (consumed)
    if (inport_last_i)
      byteIndex.din := 0
      previous.din  := h"00"
    else
      byteIndex.din := byteIndex + 1
      previous.din  := data

  phase match
    case Phase.Idle => if (soi) phase.din := Phase.Active
    case Phase.Active =>
      if (eoi) phase.din := Phase.Idle
      for ((code, k) <- segments)
        if (marker(code))
          phase.din := Phase.LengthHigh
          kind.din  := k
    case Phase.LengthHigh => if (inport_valid_i) phase.din := Phase.LengthLow
    case Phase.LengthLow => // (Of the length, only the low data counts.)
      if (inport_valid_i)
        phase.din  := Phase.Segment
        length.din := data.uint.resize(16) - 2
    case Phase.Segment =>
      if (consumed)
        length.din := length - 1
        if (length <= 1)
          if (kind == Kind.Sos) phase.din := Phase.ScanData
          else phase.din := Phase.Active
    case Phase.ScanData => if (eoi) phase.din := Phase.Idle
  if (consumed && inport_last_i) phase.din := Phase.Idle

  // Table streams, and the scan data, each data held until the next shows it isn't EOI's FF (or stuffing).
  dqt_cfg_valid_o := inDqt && inport_valid_i
  dht_cfg_valid_o := inDht && inport_valid_i
  val segmentLast = inport_last_i || length == 1
  // BEGIN-STITCH
  dqt_cfg_data_o := data
  dht_cfg_data_o := data
  dqt_cfg_last_o := segmentLast
  dht_cfg_last_o := segmentLast
  // END-STITCH
  val held     = Bit     <> VAR.REG init 0
  val heldByte = Bits(8) <> VAR.REG
  if (inport_valid_i && data_accept_i)
    held.din     := scanning && !stuffing && !eoi
    heldByte.din := data
  else if (!scanning) held.din := 0
  data_valid_o := held && inport_valid_i && !eoi
  data_last_o  := held && eoi // (A cycle late.)

  // The frame header (SOF0), its fields by index, cleared at each SOF0 marker.
  val height, width   = UInt(16)    <> VAR.REG init 0
  val numComponents   = UInt(8)     <> VAR.REG init 0
  val factors         = Bits(8) X 3 <> VAR.REG init all(h"00") // Each component's sampling factors: Y, Cb, Cr.
  val tables          = Bits(2) X 3 <> VAR.REG init all(b"00") // And quantization tables.
  val mode            = Mode        <> VAR.REG init Mode.Unsupported
  val index           = UInt(6)     <> VAR.REG
  if (phase == Phase.LengthHigh) index.din := 0
  else if (inSof && consumed) index.din := index + 1
  if (marker(0xC0))
    height.din        := 0
    width.din         := 0
    numComponents.din := 0
    factors.din       := all(h"00")
    tables.din        := all(b"00")
    mode.din          := Mode.Unsupported
  else if (inSof)
    index match
      case 1 => height.din := (data, h"00").toBits.uint
      case 2 => height.din := (height.bits(15, 8), data).toBits.uint
      case 3 => width.din := (data, h"00").toBits.uint
      case 4 => width.din := (width.bits(15, 8), data).toBits.uint
      case 5 => numComponents.din := data.uint
      case _ =>
    for (i <- 0 until 3)
      if (index == 7 + 3 * i) factors(i).din := data
      if (index == 8 + 3 * i) tables(i).din := data(1, 0)
    if (consumed && length <= 1 && !inport_last_i) // The end.
      if (numComponents == 1) mode.din := Mode.Monochrome
      else if (numComponents == 3 && factors(1) == h"11" && factors(2) == h"11")
        if (factors(0) == h"11") mode.din := Mode.YCbCr444
        else if (factors(0) == h"22") mode.din := Mode.YCbCr420

  // Image start and end.
  val started = Bit <> VAR.REG init 0
  val ended   = Bit <> VAR.REG init 1
  val end     = ended || eoi
  if (phase == Phase.Idle && soi)
    started.din := 1
    ended.din   := 0
  else if (end) ended.din := 1
  if (marker(0xDA)) started.din := 0
  // BEGIN-STITCH
  data_data_o        := heldByte
  img_start_o        := started
  img_end_o          := end
  img_height_o       := height
  img_width_o        := width
  img_mode_o         := mode.bits
  img_dqt_table_y_o  := tables(0)
  img_dqt_table_cb_o := tables(1)
  img_dqt_table_cr_o := tables(2)
  // END-STITCH
end JpegInput
// END-CORE
// END-COMPONENT

// core_jpeg's 1-D IDCTs, jpeg_idct_x and jpeg_idct_y (../SPEC.md), in DFHDL, written once: JpegIdct is an RT design
// whose design parameters (`<> CONST`, DFHDL's own parameter mechanism, kept as SV parameters) are the three
// differences: the input width (sign-extended to 32 bits), the output shift, and whether the output index is
// transposed; a width and two constants, which design parameters express directly. (The `if` on `transposed` is
// resolved while elaborating: the output keeps the parameter, but checks it has its value.) The two modules are
// subclasses fixing the parameters, named by @hw.annotation.setName and marked as tops without their own
// command-line program; Main compiles and commits both. Like jpeg-input, ports are named after their vals, and the
// clock and reset ports by @timing annotations.
//> using scala 3.8.4
//> using dep io.github.dfianthdl::dfhdl::0.23.3
//> using plugin io.github.dfianthdl:::dfhdl-plugin:0.23.3
//> using mainClass Main

// BEGIN-COMPONENT
import dfhdl.*
import dfhdl.hw.constraints.timing

@timing.clock(portName = "clk_i")
@timing.reset(portName = "rst_i")
class JpegIdct(
    val inWidth: Int <> CONST,
    val outShift: Int <> CONST,
    val transposed: Boolean <> CONST
) extends RTDesign:
  val img_start_i, img_end_i, inport_valid_i = Bit <> IN
  val inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i = SInt(inWidth) <> IN
  val inport_idx_i    = UInt(3)  <> IN
  val outport_valid_o = Bit      <> OUT
  val outport_data_o  = SInt(32) <> OUT
  val outport_idx_o   = UInt(6)  <> OUT

  // BEGIN-CORE
  // A row's four coefficients each cycle; its index selects what each pipeline stage does with them.
  val data = Seq(inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i).map(_.resize(32))
  def cos(k: Int) = Math.round(4096 * Math.cos(k * Math.PI / 16)).toInt // cos(k pi/16), 12 fraction bits.

  // Only the sequencing is reset (a reset abandons any row in flight): the datapath's registers are written from a
  // region of a domain without it.
  val valid  = inport_valid_i.reg(4, init = 0)
  val result = SInt(32) X 8 <> VAR.REG
  @timing.related(this, includeReset = false) @hw.annotation.flattenMode.transparent
  val noReset = new RTDomain {}
  val datapath = new noReset.RTRegion:
    // Five multipliers, each loaded with an operand and a cosine; their products two cycles later.
    val i0      = SInt(32)     <> VAR.REG
    val operand = SInt(32) X 5 <> VAR.REG
    val cosine  = SInt(13) X 5 <> VAR.REG
    val mul = (m: Int, x: SInt[32] <> VAL, k: Int) =>
      operand(m).din := x
      cosine(m).din  := cos(k)
    inport_idx_i match
      case 0 =>
        i0.din := data(0) + data(2)
        mul(0, data(1), 2); mul(1, data(3), 6)
      case 1 => mul(0, data(0), 1); mul(1, data(3), 7); mul(2, data(2), 5); mul(3, data(1), 3); mul(4, i0, 4)
      case 2 => i0.din := data(0) - data(2)
      case 3 | 4 => mul(0, data(0), 7); mul(1, data(3), 1); mul(2, data(2), 3); mul(3, data(1), 5)
      case 5 => mul(0, data(1), 6); mul(1, data(3), 2); mul(4, i0, 4)
      case _ =>
    val Seq(m0, m1, m2, m3, m4) = for (m <- 0 until 5) yield (operand(m) * cosine(m).resize(32)).reg(2, init = ?)

    // The even and odd halves' butterflies, three cycles behind the input.
    val t                    = SInt(32) X 8 <> VAR.REG
    val s5, s6, s7, t65, t56 = SInt(32)     <> VAR.REG
    val idx                  = inport_idx_i.reg(3, init = ?)
    idx match
      case 0 => t(3).din := m0 + m1
      case 1 =>
        s7.din   := m0 + m1
        s6.din   := m2 + m3
        t(0).din := m4
      case 2 =>
        t(0).din := t(0) + t(3)
        t(3).din := t(0) - t(3)
        t(7).din := s6 + s7
      case 3 => t(4).din := (m0 - m1) + (m2 - m3)
      case 4 =>
        t(0).din := m0 - m1
        s5.din   := m2 - m3
      case 5 =>
        t(3).din := m0 - m1
        t(4).din := m4
        t(5).din := t(0) - s5
        t(6).din := s7 - s6
      case 6 =>
        t(1).din := t(4) + t(3)
        t(2).din := t(4) - t(3)
        t65.din  := t(6) - t(5)
        t56.din  := t(5) + t(6)
      case _ => // x/sqrt(2), with the original's 32-bit product (which can wrap).
        s5.din := t65 * 181 / 256
        s6.din := t56 * 181 / 256

    // The row's results, from the final butterflies, scaled by outShift; then sent one per cycle.
    val lastIdx = idx.reg(1, init = ?)
    val result7 = SInt(32) <> VAR.REG // Until result(7) has been sent.
    if (valid)
      lastIdx match
        case 3 =>
          result(0).din := (t(0) + t(7)) >> outShift
          result7.din   := (t(0) - t(7)) >> outShift
          result(3).din := (t(3) + t(4)) >> outShift
          result(4).din := (t(3) - t(4)) >> outShift
        case 6 => result(7).din := result7
        case 7 =>
          result(2).din := (t(2) + s5) >> outShift
          result(5).din := (t(2) - s5) >> outShift
          result(1).din := (t(1) + s6) >> outShift
          result(6).din := (t(1) - s6) >> outShift
        case _ =>

  val pending = Bits(7) <> VAR.REG init all(0) // The results' valid bits, sent seven cycles later.
  val ptr     = UInt(6) <> VAR.REG init 0
  if (img_start_i)
    pending.din := all(0)
    ptr.din     := 0
  else
    pending.din := (pending(5, 0), valid).toBits
    if (pending(6)) ptr.din := ptr + 1
  outport_valid_o := pending(6)
  outport_data_o  := result(ptr(2, 0))
  outport_idx_o   := (if (transposed) (ptr.bits(2, 0), ptr.bits(5, 3)).toBits.uint else ptr)
  // END-CORE
end JpegIdct
// END-COMPONENT

@hw.annotation.top(genMain = false) @hw.annotation.setName("jpeg_idct_x")
class JpegIdctX extends JpegIdct(inWidth = 16, outShift = 11, transposed = false)
@hw.annotation.top(genMain = false) @hw.annotation.setName("jpeg_idct_y")
class JpegIdctY extends JpegIdct(inWidth = 32, outShift = 15, transposed = true)

@main def Main(): Unit =
  JpegIdctX().compile.commit
  JpegIdctY().compile.commit

// core_jpeg's 1-D IDCTs, jpeg_idct_x and jpeg_idct_y (../SPEC.md), in SpinalHDL, written once: JpegIdct is a
// case class Component whose parameters are the three differences, an Int input width (sign-extended to 32 bits),
// an Int output shift, and a Boolean that transposes the output index. Scala evaluates them while elaborating, so
// each instance is its own specialized Verilog module; Main generates the two, naming each with
// setDefinitionName (two files). Plain constructor parameters, as SpinalHDL's own components take them (e.g.
// StreamFifo(dataType, depth)): the differences are a width and two constants, which need no more. Like
// jpeg-input, the ports are the component's own vals, and the clock domain's wires are renamed clk_i and rst_i
// (synchronous, by SpinalConfig).
//> using scala 2.13.16
//> using dep com.github.spinalhdl::spinalhdl-core:1.15.1
//> using dep com.github.spinalhdl::spinalhdl-lib:1.15.1
//> using plugin com.github.spinalhdl::spinalhdl-idsl-plugin:1.15.1

// BEGIN-COMPONENT
import spinal.core._
import spinal.lib._

case class JpegIdct(inWidth: Int, outShift: Int, transposed: Boolean) extends Component {
  ClockDomain.current.renamePulledWires(clock = "clk_i", reset = "rst_i")
  val img_start_i, img_end_i, inport_valid_i = in(Bool())
  val inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i = in(SInt(inWidth bits))
  val inport_idx_i = in(UInt(3 bits))
  val outport_valid_o = out(Bool())
  val outport_data_o = out(SInt(32 bits))
  val outport_idx_o = out(UInt(6 bits))

  // BEGIN-CORE
  // A row's four coefficients each cycle; its index selects what each pipeline stage does with them.
  val data = Seq(inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i).map(_.resize(32))
  def cos(k: Int) = S(Math.round(4096 * Math.cos(k * Math.PI / 16)), 13 bits) // cos(k pi/16), 12 fraction bits.

  def reg() = Reg(SInt(32 bits))

  // Five multipliers, each loaded with an operand and a cosine; their products two cycles later. (Only the
  // sequencing is reset: a reset abandons any row in flight.)
  val i0 = reg()
  val operand = Vec.fill(5)(reg())
  val cosine = Vec.fill(5)(Reg(SInt(13 bits)))
  def mul(m: Int, x: SInt, k: Int) = { operand(m) := x; cosine(m) := cos(k) }
  switch(inport_idx_i) {
    is(0) { i0 := data(0) + data(2); mul(0, data(1), 2); mul(1, data(3), 6) }
    is(1) { mul(0, data(0), 1); mul(1, data(3), 7); mul(2, data(2), 5); mul(3, data(1), 3); mul(4, i0, 4) }
    is(2) { i0 := data(0) - data(2) }
    is(3, 4) { mul(0, data(0), 7); mul(1, data(3), 1); mul(2, data(2), 3); mul(3, data(1), 5) }
    is(5) { mul(0, data(1), 6); mul(1, data(3), 2); mul(4, i0, 4) }
  }
  val Seq(m0, m1, m2, m3, m4) =
    operand.toSeq.zip(cosine).map { case (x, c) => Delay((x * c).resize(32), 2) }

  // The even and odd halves' butterflies, three cycles behind the input.
  val t = Vec.fill(8)(reg())
  val s5, s6, s7, t65, t56 = reg()
  val idx = Delay(inport_idx_i, 3)
  def invSqrt2(x: SInt) = (x * 181).resize(32) / 256 // (With the original's 32-bit product, which can wrap.)
  switch(idx) {
    is(0) { t(3) := m0 + m1 }
    is(1) { s7 := m0 + m1; s6 := m2 + m3; t(0) := m4 }
    is(2) { t(0) := t(0) + t(3); t(3) := t(0) - t(3); t(7) := s6 + s7 }
    is(3) { t(4) := (m0 - m1) + (m2 - m3) }
    is(4) { t(0) := m0 - m1; s5 := m2 - m3 }
    is(5) { t(3) := m0 - m1; t(4) := m4; t(5) := t(0) - s5; t(6) := s7 - s6 }
    is(6) { t(1) := t(4) + t(3); t(2) := t(4) - t(3); t65 := t(6) - t(5); t56 := t(5) + t(6) }
    is(7) { s5 := invSqrt2(t65); s6 := invSqrt2(t56) }
  }

  // The row's results, from the final butterflies, scaled by outShift; then sent one per cycle.
  val valid = Delay(inport_valid_i, 4, init = False)
  val lastIdx = RegNext(idx)
  val result = Vec.fill(8)(reg())
  val result7 = reg() // Until result(7) has been sent.
  def butterfly(a: SInt, b: SInt, sum: SInt, diff: SInt) = { sum := (a + b) |>> outShift; diff := (a - b) |>> outShift }
  when(valid && lastIdx === 3) { butterfly(t(0), t(7), result(0), result7); butterfly(t(3), t(4), result(3), result(4)) }
  when(valid && lastIdx === 6) { result(7) := result7 }
  when(valid && lastIdx === 7) { butterfly(t(2), s5, result(2), result(5)); butterfly(t(1), s6, result(1), result(6)) }

  val pending = Reg(Bits(7 bits)) init 0 // The results' valid bits, sent seven cycles later.
  pending := pending(5 downto 0) ## valid
  when(img_start_i) { pending := 0 }
  outport_valid_o := pending.msb
  val ptr = Counter(64, inc = outport_valid_o)
  when(img_start_i) { ptr.clear() }
  outport_data_o := result(ptr(2 downto 0))
  outport_idx_o := (if (transposed) ptr(2 downto 0) @@ ptr(5 downto 3) else ptr.value)
  // END-CORE
}
// END-COMPONENT

object Main extends App {
  val config = SpinalConfig(targetDirectory = args(0), defaultConfigForClockDomains = ClockDomainConfig(resetKind = SYNC))
  config.generateVerilog(JpegIdct(inWidth = 16, outShift = 11, transposed = false).setDefinitionName("jpeg_idct_x"))
  config.generateVerilog(JpegIdct(inWidth = 32, outShift = 15, transposed = true).setDefinitionName("jpeg_idct_y"))
}

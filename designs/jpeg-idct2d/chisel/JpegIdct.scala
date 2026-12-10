// core_jpeg's 1-D IDCT, JpegIdct: the jpeg-idct design's (../../jpeg-idct/chisel/JpegIdct.scala, whose header
// describes it), copied as a team reuses its own modules: here a sub-block of jpeg_idct (JpegIdct2d.scala), which
// instantiates it for rows and for columns, so the host's subclasses (jpeg_idct_x, jpeg_idct_y) and their Main aren't
// needed. Only the code-tier markers differ: its interface is stitching here (METRICS.md "Code tiers"). (Its interface
// is still the host's ports, img_end_i included; JpegIdct2d.scala's idct() connects them.)

// BEGIN-COMPONENT
import chisel3._
import chisel3.util._

// BEGIN-CORE
// BEGIN-STITCH
class JpegIdct(inWidth: Int, outShift: Int, transposed: Boolean)
    extends RawModule with ImplicitClock with ImplicitReset {
  val clk_i = IO(Input(Clock()))
  val rst_i, img_start_i, img_end_i, inport_valid_i = IO(Input(Bool()))
  val inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i = IO(Input(SInt(inWidth.W)))
  val inport_idx_i = IO(Input(UInt(3.W)))
  val outport_valid_o = IO(Output(Bool()))
  val outport_data_o = IO(Output(SInt(32.W)))
  val outport_idx_o = IO(Output(UInt(6.W)))
  override protected def implicitClock = clk_i
  override protected def implicitReset = rst_i
  // END-STITCH

  // A row's four coefficients each cycle; its index selects what each pipeline stage does with them.
  val in = Seq(inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i).map(_.pad(32))
  def cos(k: Int) = math.round(4096 * math.cos(k * math.Pi / 16)).S // cos(k pi/16), 12 fraction bits.

  // Five multipliers, each loaded with an operand and a cosine; their products two cycles later. (Only the
  // sequencing is reset: a reset abandons any row in flight.)
  val i0 = Reg(SInt(32.W))
  val operand = Reg(Vec(5, SInt(32.W)))
  val cosine = Reg(Vec(5, SInt(13.W)))
  def mul(m: Int, x: SInt, k: Int) = { operand(m) := x; cosine(m) := cos(k) }
  switch(inport_idx_i) {
    is(0.U) { i0 := in(0) + in(2); mul(0, in(1), 2); mul(1, in(3), 6) }
    is(1.U) { mul(0, in(0), 1); mul(1, in(3), 7); mul(2, in(2), 5); mul(3, in(1), 3); mul(4, i0, 4) }
    is(2.U) { i0 := in(0) - in(2) }
    is(3.U, 4.U) { mul(0, in(0), 7); mul(1, in(3), 1); mul(2, in(2), 3); mul(3, in(1), 5) }
    is(5.U) { mul(0, in(1), 6); mul(1, in(3), 2); mul(4, i0, 4) }
  }
  val Seq(m0, m1, m2, m3, m4) =
    operand.zip(cosine).map { case (x, c) => ShiftRegister((x * c)(31, 0).asSInt, 2) }

  // The even and odd halves' butterflies, three cycles behind the input.
  val t = Reg(Vec(8, SInt(32.W)))
  val s5, s6, s7, t65, t56 = Reg(SInt(32.W))
  val idx = ShiftRegister(inport_idx_i, 3)
  def invSqrt2(x: SInt) = (x * 181.S)(31, 0).asSInt / 256.S // (With the original's 32-bit product, which can wrap.)
  switch(idx) {
    is(0.U) { t(3) := m0 + m1 }
    is(1.U) { s7 := m0 + m1; s6 := m2 + m3; t(0) := m4 }
    is(2.U) { t(0) := t(0) + t(3); t(3) := t(0) - t(3); t(7) := s6 + s7 }
    is(3.U) { t(4) := (m0 - m1) + (m2 - m3) }
    is(4.U) { t(0) := m0 - m1; s5 := m2 - m3 }
    is(5.U) { t(3) := m0 - m1; t(4) := m4; t(5) := t(0) - s5; t(6) := s7 - s6 }
    is(6.U) { t(1) := t(4) + t(3); t(2) := t(4) - t(3); t65 := t(6) - t(5); t56 := t(5) + t(6) }
    is(7.U) { s5 := invSqrt2(t65); s6 := invSqrt2(t56) }
  }

  // The row's results, from the final butterflies, scaled by outShift; then sent one per cycle.
  val valid = ShiftRegister(inport_valid_i, 4, false.B, true.B)
  val lastIdx = RegNext(idx)
  val result = Reg(Vec(8, SInt(32.W)))
  val result7 = Reg(SInt(32.W)) // Until result(7) has been sent.
  def butterfly(a: SInt, b: SInt, sum: SInt, diff: SInt) = { sum := (a + b) >> outShift; diff := (a - b) >> outShift }
  when(valid && lastIdx === 3.U) { butterfly(t(0), t(7), result(0), result7); butterfly(t(3), t(4), result(3), result(4)) }
  when(valid && lastIdx === 6.U) { result(7) := result7 }
  when(valid && lastIdx === 7.U) { butterfly(t(2), s5, result(2), result(5)); butterfly(t(1), s6, result(1), result(6)) }

  val pending = RegInit(0.U(7.W)) // The results' valid bits, sent seven cycles later.
  pending := Mux(img_start_i, 0.U, pending(5, 0) ## valid)
  outport_valid_o := pending(6)
  val (ptr, _) = Counter(0 until 64, outport_valid_o, img_start_i)
  outport_data_o := result(ptr(2, 0))
  outport_idx_o := (if (transposed) ptr(2, 0) ## ptr(5, 3) else ptr)
  // END-CORE
}
// END-COMPONENT

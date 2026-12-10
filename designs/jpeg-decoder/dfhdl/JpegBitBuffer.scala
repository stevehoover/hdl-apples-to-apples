// core_jpeg's jpeg_bitbuffer in DFHDL: the scan's bytes into an eight-byte circular buffer, and its next 32 bits out,
// from any bit position: the decoder consumes a Huffman code and its coefficient's bits (up to 31) at once. Output is
// valid with at least 32 bits buffered, or any after the scan's end. (The original's unused ports are left out.)

// BEGIN-COMPONENT
import dfhdl.*

// BEGIN-CORE
// BEGIN-STITCH
class JpegBitBuffer extends RTDesign:
  val img_start_i     = Bit      <> IN  // Empties the buffer.
  val inport_valid_i  = Bit      <> IN
  val inport_data_i   = Bits(8)  <> IN
  val inport_last_i   = Bit      <> IN  // The scan has ended (with no byte).
  val outport_pop_i   = UInt(6)  <> IN  // Bits consumed (when valid).
  val inport_accept_o = Bit      <> OUT
  val outport_valid_o = Bit      <> OUT
  val outport_data_o  = Bits(32) <> OUT // The next 32 bits, the first in bit 31.
  // END-STITCH

  // (The bytes have no reset: like SV's, they're written only outside a reset.)
  val ram            = Bits(8) X 8 <> VAR.REG
  val wr_ptr, rd_ptr = UInt(6)     <> VAR.REG init 0 // In bits: byte (5, 3), bit (2, 0).
  val count          = UInt(7)     <> VAR.REG init 0 // Bits buffered.
  val drain          = Bit         <> VAR.REG init 0 // The scan has ended.

  val accept = count <= 56
  val valid  = count >= 32 || drain && count != 0
  val push   = inport_valid_i && accept
  val pop    = valid && outport_pop_i != 0
  inport_accept_o := accept
  outport_valid_o := valid

  if (img_start_i)
    wr_ptr.din := 0
    rd_ptr.din := 0
    count.din  := 0
    drain.din  := 0
  else
    if (push)
      ram(wr_ptr.bits(5, 3).uint).din := inport_data_i
      wr_ptr.din                      := wr_ptr + 8
    if (pop) rd_ptr.din := rd_ptr + outport_pop_i
    if (push || pop)
      val added: UInt[7] <> VAL   = if (push) d"7'8" else d"7'0"
      val removed: UInt[7] <> VAL = if (pop) outport_pop_i.resize(7) else d"7'0"
      count.din := count + added - removed
    if (inport_last_i) drain.din := 1

  // The five bytes from the read pointer's, shifted to its bit.
  def byte(k: Int) = ram(rd_ptr.bits(5, 3).uint + k)
  val window  = (byte(0), byte(1), byte(2), byte(3), byte(4)).toBits
  val aligned = window << rd_ptr.bits(2, 0).uint.resize(6)
  outport_data_o := aligned(39, 8)
end JpegBitBuffer
// END-CORE
// END-COMPONENT

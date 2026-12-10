// core_jpeg's jpeg_bitbuffer: the scan's bytes into an eight-byte circular buffer, and its next 32 bits out, from any
// bit position: the decoder consumes a Huffman code and its coefficient's bits (up to 31) at once. Output is valid with
// at least 32 bits buffered, or any after the scan's end. Its reset is also an image start (JpegCore's withReset),
// which empties it. (The original's unused ports are left out.)

// BEGIN-COMPONENT
import chisel3._
import chisel3.util._

// BEGIN-CORE
// BEGIN-STITCH
class ScanBits extends Bundle {
  val valid = Output(Bool())
  val data = Output(UInt(32.W)) // The next 32 bits, the first in bit 31.
  val pop = Input(UInt(6.W))    // Bits consumed (when valid).
}

class BitBuffer extends Module {
  val in = IO(Flipped(Decoupled(UInt(8.W))))
  val last = IO(Input(Bool())) // The scan has ended (with no byte).
  val out = IO(new ScanBits)
  // END-STITCH
  val ram = Mem(8, UInt(8.W))
  val wrPtr, rdPtr = RegInit(0.U(6.W)) // In bits: byte (5, 3), bit (2, 0).
  val count = RegInit(0.U(7.W))        // Bits buffered.
  val drain = RegInit(false.B)         // The scan has ended.

  val pop = out.valid && out.pop =/= 0.U
  in.ready := count <= 56.U
  out.valid := count >= 32.U || drain && count =/= 0.U
  when(in.fire && !reset.asBool) { // (A Mem's write ignores the reset; the original's doesn't.)
    ram(wrPtr(5, 3)) := in.bits
    wrPtr := wrPtr + 8.U
  }
  when(pop) { rdPtr := rdPtr + out.pop }
  when(in.fire || pop) { count := count + Mux(in.fire, 8.U, 0.U) - Mux(pop, out.pop, 0.U) }
  when(last) { drain := true.B }

  // The five bytes from the read pointer's, shifted to its bit.
  val window = Cat((0 until 5).map(k => ram(rdPtr(5, 3) + k.U)))
  out.data := (window << rdPtr(2, 0))(39, 8)
  // END-CORE
}
// END-COMPONENT

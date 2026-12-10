// core_jpeg's jpeg_dht in the host's configuration (SUPPORT_WRITABLE_DHT = 0): the four standard Huffman tables of ITU
// T.81 Annex K, generated at elaboration from the standard's own definitions (HuffmanTable, plain Scala run while
// elaborating), and a lookup registered for a cycle. (The original's DHT configuration port only accepts and ignores
// DHT segments here, so it's left out: JpegCore accepts them itself.)

// BEGIN-COMPONENT
import chisel3._
import chisel3.util._

// BEGIN-CORE
// BEGIN-STITCH
class Query extends Bundle {
  val table = UInt(2.W)  // Luminance DC, luminance AC, chrominance DC, chrominance AC.
  val input = UInt(16.W) // The next 16 bits of the scan.
}
class Code extends Bundle {
  val width = UInt(5.W)  // The matching code's length (0 if none matches),
  val symbol = UInt(8.W) // and its symbol.
}
class LookupPort extends Bundle {
  val req = Valid(new Query)
  val resp = Flipped(Valid(new Code)) // The request's result, a cycle later.
}

class JpegDht extends Module {
  val io = IO(Flipped(new LookupPort))
  // END-STITCH
  val tables = Seq(HuffmanTable.yDc, HuffmanTable.yAc, HuffmanTable.cDc, HuffmanTable.cAc)
  val codes = VecInit(tables.map(_.lookup(io.req.bits.input)))
  io.resp.valid := RegNext(io.req.valid, false.B)
  io.resp.bits := RegEnable(codes(io.req.bits.table), io.req.valid)
}

// A Huffman table (T.81 Annex C), its codes built at elaboration: BITS, the number of codes of each length 1-16, and
// HUFFVAL, the symbols in code order, take consecutive codes of each length in turn, and each length's first code is
// the previous length's next one, doubled. A lookup compares the next 16 bits with every code (they're prefix-free,
// so at most one matches).
class HuffmanTable(bits: Seq[Int], huffval: Seq[Int]) {
  val first = bits.scanLeft(0)((code, n) => (code + n) * 2) // Each length's first code.
  val codes = for (len <- 1 to 16; code <- first(len - 1) until first(len - 1) + bits(len - 1)) yield (len, code)
  // HUFFVAL, then (the AC tables' 16-bit codes) every other run/size symbol: a run of zeros (s(7, 4)) and a
  // coefficient's size 1-10, in increasing order.
  val symbols = huffval ++ (0 until 256).filter(s => s % 16 >= 1 && s % 16 <= 10 && !huffval.contains(s))

  def lookup(input: UInt) = codes.zip(symbols).map { case ((len, code), symbol) =>
    Mux(input(15, 16 - len) === code.U, (len << 8 | symbol).U(13.W), 0.U)
  }.reduce(_ | _).asTypeOf(new Code)
}

// The tables (T.81 K.3-K.6). In the AC tables, the symbols of the 16-bit codes are left out (HuffmanTable adds them).
object HuffmanTable {
  def yDc = new HuffmanTable(Seq(0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0), 0 to 11)
  def yAc = new HuffmanTable(Seq(0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125), Seq(
    0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07,
    0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xA1, 0x08, 0x23, 0x42, 0xB1, 0xC1, 0x15, 0x52, 0xD1, 0xF0,
    0x24, 0x33, 0x62, 0x72, 0x82))
  def cDc = new HuffmanTable(Seq(0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0), 0 to 11)
  def cAc = new HuffmanTable(Seq(0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119), Seq(
    0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71,
    0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xA1, 0xB1, 0xC1, 0x09, 0x23, 0x33, 0x52, 0xF0,
    0x15, 0x62, 0x72, 0xD1, 0x0A, 0x16, 0x24, 0x34, 0xE1, 0x25, 0xF1))
}
// END-CORE
// END-COMPONENT

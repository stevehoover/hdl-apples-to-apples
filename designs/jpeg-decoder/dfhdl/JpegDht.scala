// core_jpeg's jpeg_dht in the host's configuration (SUPPORT_WRITABLE_DHT = 0), in DFHDL: the four standard Huffman
// tables of ITU T.81 Annex K, generated in Scala at elaboration from the standard's own definitions (HuffmanTable),
// and a lookup registered for a cycle. (The original's DHT configuration port only accepts and ignores DHT segments
// here, so it's left out: jpeg_core accepts them itself.)

// BEGIN-COMPONENT
import dfhdl.*
import dfhdl.hw.constraints.timing

// BEGIN-CORE
// A Huffman table (T.81 Annex C), from BITS (the number of codes of each length 1-16) and HUFFVAL (the symbols in
// code order, the first listed first; in the AC tables, the 16-bit codes' symbols are left out: they're every other
// run/size symbol, a run of zeros (7, 4) and a coefficient's size 1-10, in increasing order). The symbols take
// consecutive codes of each length in turn, and each length's first code is the previous length's next one, doubled.
class HuffmanTable(bits: Seq[Int], huffval: String):
  val listed  = huffval.split(' ').toSeq.map(Integer.parseInt(_, 16))
  val runSize = (0 until 256).filter(s => s % 16 >= 1 && s % 16 <= 10 && !listed.contains(s))
  val symbols = listed ++ runSize.take(bits.sum - listed.size)
  val firsts  = bits.scanLeft(0)((code, n) => (code + n) * 2) // Each length's first code.
  val codes   = for ((n, len) <- bits.zip(1 to 16); j <- 0 until n) yield (len, firsts(len - 1) + j)
  val entries = codes.zip(symbols) // ((length, code), symbol)

object HuffmanTable: // T.81 K.3-K.6.
  val dcHuffval = "00 01 02 03 04 05 06 07 08 09 0A 0B"
  val yDc = HuffmanTable(Seq(0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0), dcHuffval)
  val yAc = HuffmanTable(Seq(0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125),
    "01 02 03 00 04 11 05 12 21 31 41 06 13 51 61 07 22 71 14 32 81 91 A1 08 23 42 B1 C1 15 52 D1 F0 24 33 62 72 82")
  val cDc = HuffmanTable(Seq(0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0), dcHuffval)
  val cAc = HuffmanTable(Seq(0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119),
    "00 01 02 03 11 04 05 21 31 06 12 41 51 07 61 71 13 22 32 81 08 14 42 91 A1 B1 C1 09 23 33 52 F0 15 62 72 D1 0A " +
      "16 24 34 E1 25 F1")

// BEGIN-STITCH
class JpegDht extends RTDesign:
  val lookup_req_i   = Bit      <> IN
  val lookup_table_i = UInt(2)  <> IN // Luminance DC, luminance AC, chrominance DC, chrominance AC.
  val lookup_input_i = Bits(16) <> IN // The next 16 bits of the scan.
  val lookup_valid_o = Bit      <> OUT.REG init 0 // The request's result, a cycle later:
  val lookup_width_o = UInt(5)  <> OUT.REG        // the matching code's length (0 if none matches),
  val lookup_value_o = Bits(8)  <> OUT.REG        // and its symbol.
  // END-STITCH

  // Each table compares the next 16 bits with every code (they're prefix-free, so at most one matches).
  import HuffmanTable.*
  val width = UInt(5) X 4 <> VAR
  val value = Bits(8) X 4 <> VAR
  for ((table, t) <- Seq(yDc, yAc, cDc, cAc).zipWithIndex)
    width(t) := 0
    value(t) := all(0)
    for (((len, code), symbol) <- table.entries)
      if (lookup_input_i(15, 16 - len).uint == code)
        width(t) := len
        value(t) := d"8'$symbol".bits

  lookup_valid_o.din := lookup_req_i
  @timing.related(this, includeReset = false) @hw.annotation.flattenMode.transparent
  val noReset = new RTDomain {}
  val result = new noReset.RTRegion:
    if (lookup_req_i)
      lookup_width_o.din := width(lookup_table_i)
      lookup_value_o.din := value(lookup_table_i)
end JpegDht
// END-CORE
// END-COMPONENT

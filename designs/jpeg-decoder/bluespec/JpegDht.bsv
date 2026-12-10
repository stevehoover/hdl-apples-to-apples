// core_jpeg's jpeg_dht in the host's configuration (SUPPORT_WRITABLE_DHT = 0) in Bluespec SystemVerilog: the four
// standard Huffman tables of ITU T.81 Annex K, generated at elaboration from the standard's own definitions
// (huffman, standard), and a lookup registered for a cycle. (DHT segments are accepted and ignored, by jpeg_core.)
package JpegDht;

// BEGIN-COMPONENT
import Vector::*;
import List::*;
import BuildVector::*;

// BEGIN-CORE
// A Huffman table (T.81 Annex C) as a lookup of the next 16 bits of the scan, giving the matching code's length (0
// if none matches) and its symbol, built at elaboration from BITS, the number of codes of each length 1-16, and
// HUFFVAL, the symbols in code order, the first listed in the MSBs. In the AC tables, the symbols of the 16-bit codes
// are left out of HUFFVAL: they're every other run/size symbol (a run of zeros [7:4] and a size 1-10 [3:0]), in
// increasing order. The symbols take consecutive codes of each length in turn, and each length's first code is the
// previous length's next one, doubled. The codes are prefix-free, so at most one matches.
function Tuple2#(Bit#(5), Bit#(8)) huffman(Vector#(16, Integer) bits, Bit#(n) huffval, Bit#(16) in)
      provisos (Mul#(listed, 8, n));
   Vector#(listed, Bit#(8)) bytes = unpack(huffval);
   List#(Bit#(8)) given = List::reverse(toList(bytes));
   function Bool runSize(Integer s) = s % 16 >= 1 && s % 16 <= 10 && !List::elem(fromInteger(s), given);
   List#(Bit#(8)) symbols = List::append(given, List::map(fromInteger, List::filter(runSize, upto(0, 255))));
   Tuple2#(Bit#(5), Bit#(8)) found = tuple2(0, 0);
   Integer code = 0;
   Integer k = 0;
   for (Integer len = 1; len <= 16; len = len + 1) begin
      for (Integer j = 0; j < bits[len - 1]; j = j + 1) begin
         if (in >> (16 - len) == fromInteger(code)) found = tuple2(fromInteger(len), symbols[k]);
         code = code + 1;
         k = k + 1;
      end
      code = code * 2;
   end
   return found;
endfunction

// The standard tables (T.81 K.3-K.6): luminance DC, luminance AC, chrominance DC, chrominance AC.
function Tuple2#(Bit#(5), Bit#(8)) standard(Bit#(2) t, Bit#(16) in);
   Vector#(4, Tuple2#(Bit#(5), Bit#(8))) results = vec(
      huffman(vec(0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0), 96'h00_01_02_03_04_05_06_07_08_09_0A_0B, in),
      huffman(vec(0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125),
              {128'h01_02_03_00_04_11_05_12_21_31_41_06_13_51_61_07,
               128'h22_71_14_32_81_91_A1_08_23_42_B1_C1_15_52_D1_F0, 40'h24_33_62_72_82}, in),
      huffman(vec(0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0), 96'h00_01_02_03_04_05_06_07_08_09_0A_0B, in),
      huffman(vec(0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119),
              {128'h00_01_02_03_11_04_05_21_31_06_12_41_51_07_61_71,
               128'h13_22_32_81_08_14_42_91_A1_B1_C1_09_23_33_52_F0, 88'h15_62_72_D1_0A_16_24_34_E1_25_F1}, in));
   return results[t];
endfunction

// BEGIN-STITCH
interface Dht;
   method Action lookup(Bit#(2) tbl, Bit#(16) code);    // A standard table, and the next 16 bits of the scan.
   method Bool valid;                                   // The lookup's result, a cycle later:
   method Bit#(5) width;                                // the code's length,
   method Bit#(8) value;                                // and its symbol.
endinterface

module mkDht(Dht);
   RWire#(Tuple2#(Bit#(2), Bit#(16))) req <- mkRWire;
   // END-STITCH
   Reg#(Bool) done <- mkReg(False);
   Reg#(Bit#(5)) len <- mkRegU;
   Reg#(Bit#(8)) symbol <- mkRegU;
   rule register;
      done <= isValid(req.wget);
      if (req.wget matches tagged Valid {.t, .in}) begin
         match {.w, .v} = standard(t, in);
         len <= w;
         symbol <= v;
      end
   endrule

   // BEGIN-STITCH
   method Action lookup(Bit#(2) t, Bit#(16) code) = req.wset(tuple2(t, code));
   method valid = done;
   method width = len;
   method value = symbol;
   // END-STITCH
endmodule
// END-CORE
// END-COMPONENT

endpackage

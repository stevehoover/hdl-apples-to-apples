// core_jpeg's 1-D IDCT: the jpeg-idct design's mkJpegIdct (../../jpeg-idct/bluespec/JpegIdct.bsv, whose header
// describes it), copied as a team reuses its own modules: here a sub-block of the 2-D IDCT (JpegIdct2d.bsv), which
// instantiates it for rows and for columns, so its drop-in wrappers (jpeg_idct_x, jpeg_idct_y) aren't needed. Only
// the code-tier markers differ: its interface (the interface, module header, argument wires and methods) is
// stitching here (METRICS.md "Code tiers").
package JpegIdct;

// BEGIN-COMPONENT
import Vector::*;
import Real::*;
import BuildVector::*;

// BEGIN-CORE
typedef Int#(32) Word;

// BEGIN-STITCH
interface JpegIdct#(numeric type w);
   (* prefix = "" *) method Action img(Bool img_start_i, Bool img_end_i);
   (* prefix = "" *) method Action inport(Bool inport_valid_i, Int#(w) inport_data0_i, Int#(w) inport_data1_i,
                                          Int#(w) inport_data2_i, Int#(w) inport_data3_i, UInt#(3) inport_idx_i);
   method Bool outport_valid_o;
   method Word outport_data_o;
   method Bit#(6) outport_idx_o;
endinterface
// END-STITCH

// A row of coefficients, four a cycle for eight cycles (index 0-7), feeds five multipliers on a schedule the index
// selects, then butterflies, whose results go out a cycle each, six cycles after the row, with a running index (in
// order's order). An image start clears the output sequencing.
// BEGIN-STITCH
module mkJpegIdct#(Integer outShift, function Bit#(6) order(Bit#(6) i))(JpegIdct#(w)) provisos (Add#(w, _, 32));
   Wire#(Bool) start <- mkBypassWire;
   Wire#(Bool) valid <- mkBypassWire;
   Wire#(Vector#(4, Word)) data <- mkBypassWire;
   Wire#(UInt#(3)) idx <- mkBypassWire;
   // END-STITCH

   function Word c(Integer k) = fromInteger(round(4096 * cos(fromInteger(k) * pi / 16)));  // cos(k pi/16) x4096
   function Word rsqrt2(Word v) = v * 181 / 256;  // 1/sqrt(2)
   function Word scale(Word v) = v >> outShift;

   // The index, valid with it, through the pipeline: the multipliers' operands, products, and results.
   Vector#(4, Reg#(UInt#(3))) stage <- replicateM(mkRegU);
   Vector#(4, Reg#(Bool)) stageValid <- replicateM(mkReg(False));
   rule advance;
      writeVReg(stage, shiftInAt0(readVReg(stage), idx));
      writeVReg(stageValid, shiftInAt0(readVReg(stageValid), valid));
   endrule

   // Multiplier operands, loaded at the indices whose products are used (held otherwise). i0: the sum, then the
   // difference, of inputs 0 and 2.
   Reg#(Word) i0 <- mkRegU;
   Vector#(5, Reg#(Word)) opA <- replicateM(mkRegU);
   Vector#(5, Reg#(Word)) opB <- replicateM(mkRegU);
   Vector#(5, Reg#(Word)) product <- replicateM(mkRegU);
   Vector#(5, Reg#(Word)) m <- replicateM(mkRegU);
   rule operands;
      case (idx)
         0: begin
            i0 <= data[0] + data[2];
            writeVReg(take(opA), vec(data[1], data[3]));
            writeVReg(take(opB), map(c, vec(2, 6)));
         end
         1: begin
            writeVReg(opA, vec(data[0], data[3], data[2], data[1], i0));
            writeVReg(opB, map(c, vec(1, 7, 5, 3, 4)));
         end
         2: i0 <= data[0] - data[2];
         3, 4: begin
            writeVReg(take(opA), vec(data[0], data[3], data[2], data[1]));
            writeVReg(take(opB), map(c, vec(7, 1, 3, 5)));
         end
         5: begin
            writeVReg(take(opA), vec(data[1], data[3]));
            writeVReg(take(opB), map(c, vec(6, 2)));
            opA[4] <= i0;
            opB[4] <= c(4);
         end
      endcase
   endrule
   rule multiply;
      writeVReg(product, zipWith(\* , readVReg(opA), readVReg(opB)));
      writeVReg(m, readVReg(product));
   endrule

   Vector#(8, Reg#(Word)) t <- replicateM(mkRegU);
   Reg#(Word) s5 <- mkRegU;
   Reg#(Word) s6 <- mkRegU;
   Reg#(Word) s7 <- mkRegU;
   Reg#(Word) t65 <- mkRegU;
   Reg#(Word) t56 <- mkRegU;
   rule butterflies;
      case (stage[2])
         0: t[3] <= m[0] + m[1];
         1: begin s7 <= m[0] + m[1]; s6 <= m[2] + m[3]; t[0] <= m[4]; end
         2: begin t[0] <= t[0] + t[3]; t[3] <= t[0] - t[3]; t[7] <= s6 + s7; end
         3: t[4] <= (m[0] - m[1]) + (m[2] - m[3]);
         4: begin t[0] <= m[0] - m[1]; s5 <= m[2] - m[3]; end
         5: begin t[3] <= m[0] - m[1]; t[4] <= m[4]; t[5] <= t[0] - s5; t[6] <= s7 - s6; end
         6: begin t[1] <= t[4] + t[3]; t[2] <= t[4] - t[3]; t65 <= t[6] - t[5]; t56 <= t[5] + t[6]; end
         7: begin s5 <= rsqrt2(t65); s6 <= rsqrt2(t56); end
      endcase
   endrule

   // Final butterflies, results i and 7 - i: 0, 3, 4 and 7 at index 3 (7 held back until index 6, as the previous
   // row's is still to go out), 1, 2, 5 and 6 at index 7.
   Vector#(8, Reg#(Word)) result <- replicateM(mkRegU);
   Reg#(Word) held <- mkRegU;
   rule results (stageValid[3]);
      case (stage[3])
         3: begin
            result[0] <= scale(t[0] + t[7]);
            held <= scale(t[0] - t[7]);
            result[3] <= scale(t[3] + t[4]);
            result[4] <= scale(t[3] - t[4]);
         end
         6: result[7] <= held;
         7: begin
            result[1] <= scale(t[1] + s6);
            result[6] <= scale(t[1] - s6);
            result[2] <= scale(t[2] + s5);
            result[5] <= scale(t[2] - s5);
         end
      endcase
   endrule

   // Rows go out seven cycles on, a result a cycle.
   Reg#(Bit#(7)) pending <- mkReg(0);
   Reg#(Bit#(6)) ptr <- mkReg(0);
   Bool outValid = pending[6] == 1;
   rule emit;
      pending <= start ? 0 : {pending[5:0], pack(stageValid[3])};
      if (start) ptr <= 0;
      else if (outValid) ptr <= ptr + 1;
   endrule
   // BEGIN-STITCH
   method Action img(Bool img_start_i, Bool img_end_i);
      start <= img_start_i;
   endmethod
   method Action inport(Bool inport_valid_i, Int#(w) inport_data0_i, Int#(w) inport_data1_i, Int#(w) inport_data2_i,
                        Int#(w) inport_data3_i, UInt#(3) inport_idx_i);
      valid <= inport_valid_i;
      data <= map(signExtend, vec(inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i));
      idx <= inport_idx_i;
   endmethod
   method outport_valid_o = outValid;
   // END-STITCH
   method outport_data_o = result[ptr[2:0]];
   method outport_idx_o = order(ptr);
endmodule
// END-CORE
// END-COMPONENT

endpackage

// core_jpeg's jpeg_dqt in Bluespec SystemVerilog: the quantization tables (DQT segments' bodies, jpeg_input's DQT
// stream, written into a 4 x 64-byte RAM) and a two-stage pipeline that dequantizes each coefficient (times its table's
// entry, read from the RAM in the first stage) and moves it from zig-zag order to its row-major position in the block.
// Coefficients come in by method calls (CoeffSink, the Huffman decoder's output), and go out as value methods.
package JpegDqt;

// BEGIN-COMPONENT
import Vector::*;
import BRAMCore::*;
import JpegInput::*;
import JpegOutput::*;

// BEGIN-CORE
// BEGIN-STITCH
typedef struct {
   Int#(16) data;
   Bit#(6) idx;     // Its position in the block.
   BlockId id;      // Its block's.
} Coeff deriving (Bits);

interface CoeffSink;
   method Action put(Coeff c);  // A coefficient, by zig-zag position.
   method Action eob;           // The block ends (with or without a coefficient).
   method Bool blkSpace;        // A block may start: the IDCT can take it and no block end is in flight.
endinterface

interface Dqt;
   interface CoeffSink in;
   method Bool valid;
   method Coeff first;          // By row-major position.
   method Bool eob;
endinterface
// END-STITCH

// Zig-zag order (T.81 Figure 5): the k-th coefficient's row-major position is zigzag[k]. The scan runs along the
// anti-diagonals (row + column = d), down-left on odd ones and up-right on even ones.
function Vector#(64, Bit#(6)) zigzagOrder;
   Vector#(64, Bit#(6)) z = ?;
   Integer k = 0;
   for (Integer d = 0; d < 15; d = d + 1)
      for (Integer i = 0; i < 8; i = i + 1)
         if (d - i >= 0 && d - i <= 7) begin
            z[k] = fromInteger(d % 2 == 1 ? i * 8 + d - i : (d - i) * 8 + i);
            k = k + 1;
         end
   return z;
endfunction

// BEGIN-STITCH
module mkDqt#(ImageOut img, ByteOut cfg, Bool idctAccept)(Dqt);
   RWire#(Coeff) putting <- mkRWire;
   PulseWire ending <- mkPulseWire;
   BRAM_DUAL_PORT#(Bit#(8), Bit#(8)) dqt <- mkBRAMCore2(256, False);
   // END-STITCH
   Vector#(64, Bit#(6)) zigzag = zigzagOrder;

   // The tables: a segment's bytes are numbered from its first table's number (FF), as the original does, so that a
   // second table in the same segment overwrites the first's.
   Reg#(Bit#(8)) cfgIdx <- mkReg('hFF);
   Reg#(Bit#(2)) cfgTable <- mkRegU;
   rule configure (cfg.valid_o);
      cfgIdx <= cfg.last_o ? 'hFF : cfgIdx + 1;
      if (cfgIdx == 'hFF) cfgTable <= cfg.data_o[1:0];
      else dqt.a.put(True, {cfgTable, cfgIdx[5:0]}, cfg.data_o);
   endrule

   // Stage 1: the coefficient, and its table's entry (by its block's kind: Y, Cb or Cr; end-of-image blocks use table
   // 0) read from the RAM (its registered read). Stage 2: the dequantized coefficient at its position.
   Reg#(Bool) valid1 <- mkReg(False);
   Reg#(Coeff) coeff1 <- mkRegU;
   Reg#(Bool) outValid <- mkReg(False);
   Reg#(Coeff) out <- mkRegU;
   Reg#(Bit#(2)) eobs <- mkReg(0);  // Per stage.
   rule dequantize;
      valid1 <= isValid(putting.wget) && !img.start_o;
      outValid <= valid1 && !img.start_o;
      eobs <= {eobs[0], pack(ending)};
      if (putting.wget matches tagged Valid .c) begin
         coeff1 <= c;
         Bit#(2) tbl = case (c.id.kind)
                          Y: img.dqt_table_y_o;
                          Cb: img.dqt_table_cb_o;
                          Cr: img.dqt_table_cr_o;
                          Eoi: 0;
                       endcase;
         dqt.b.put(False, {tbl, c.idx}, ?);
      end
      if (valid1) out <= Coeff {data: coeff1.data * unpack(zeroExtend(dqt.b.read)), idx: zigzag[coeff1.idx],
                                id: coeff1.id};
   endrule

   interface CoeffSink in;
      // BEGIN-STITCH
      method put = putting.wset;
      method eob = ending.send;
      // END-STITCH
      method blkSpace = idctAccept && eobs == 0;
   endinterface
   // BEGIN-STITCH
   method valid = outValid;
   method first = out;
   // END-STITCH
   method eob = eobs[1] == 1;
endmodule
// END-CORE
// END-COMPONENT

endpackage

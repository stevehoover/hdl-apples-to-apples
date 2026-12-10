// core_jpeg's 2-D IDCT, jpeg_idct (../SPEC.md), in Bluespec SystemVerilog. Dequantized coefficients arrive one at a
// time, by position in their 8x8 block, and each block's 64 results leave in column-major order with the block's id:
//
//   coefficients -> mkBlockBuffer (4 blocks)  -> mkJpegIdct (rows)    -> mkBlockBuffer (2 blocks, read by column)
//                -> mkJpegIdct (columns)      -> results, with the block's id from a FIFO of eight
//
// One polymorphic module, mkBlockBuffer, serves as both the input buffer and the transpose buffer: four banks of
// BRAMCore dual-port memory (bsc's library RAM: registered read, enabled per cycle), so that a cycle reads four values
// of a row (or column) in the order mkJpegIdct takes them. mkJpegIdct is the jpeg-idct design's (JpegIdct.bsv),
// instantiated for rows and for columns. The id FIFO is inline. Reset (and an image start) clears only control state.
// The ports are always-enabled methods named like core_jpeg's; arguments reach the rules through wires, and each
// sub-block's methods are called every cycle (or as their enables), by one connecting rule.
package JpegIdct2d;

import Clocks::*;
// BEGIN-COMPONENT
import Vector::*;
import BRAMCore::*;
import JpegIdct::*;

interface JpegIdct2d;
   (* prefix = "" *) method Action img(Bool img_start_i, Bool img_end_i);
   (* prefix = "" *) method Action inport(Bool inport_valid_i, Int#(16) inport_data_i, Bit#(6) inport_idx_i,
                                          Bool inport_eob_i, Bit#(32) inport_id_i);
   (* prefix = "" *) method Action outport(Bool outport_accept_i);
   method Bool inport_accept_o;
   method Bool outport_valid_o;
   method Word outport_data_o;
   method Bit#(6) outport_idx_o;  // Of the result, row-major (results leave column by column).
   method Bit#(32) outport_id_o;
endinterface

// BEGIN-CORE
// Blocks of 64 values, written one at a time by row-major position and read four per cycle, a row (or with transpose,
// a column) every eight cycles, in the order mkJpegIdct takes them (idx 0-7): even-numbered values of the row at
// indexes 0, 2, 5 and 7, odd-numbered at 1, 3, 4 and 6. n blocks (a power of 2) are written and read in turn: a block
// is complete at last, and its read-out (two cycles after it's complete and ready, then 64 cycles) frees it. With
// sparse, values not written since the block was last read out read as 0.
// BEGIN-STITCH
interface BlockBuffer#(numeric type n, numeric type w);
   method Action flush;
   method Action put(Bit#(6) idx, Int#(w) v);  // A value, written if notFull.
   method Action last;                         // Completes the block being written, if notFull.
   method Bool notFull;                        // The block being written isn't complete.
   method Action ready;                        // The consumer has space: a complete block's read-out may start.
   method Bool valid;
   method Vector#(4, Int#(w)) data;
   method UInt#(3) idx;
endinterface
// END-STITCH

typedef enum {Idle, Setup, Active} ReadState deriving (Bits, Eq);

// BEGIN-STITCH
module mkBlockBuffer#(Bool transpose, Bool sparse)(BlockBuffer#(n, w)) provisos (Log#(n, b));
   PulseWire flushing <- mkPulseWire;
   RWire#(Tuple2#(Bit#(6), Int#(w))) putting <- mkRWire;
   PulseWire lasting <- mkPulseWire;
   PulseWire readying <- mkPulseWire;
   // END-STITCH

   // Bank k holds values 2k and 2k+1 of each row (transpose: of each column), so that a cycle reads one from each.
   // A value's address in its bank: its block, then its row (column) and which of the pair it is.
   function Bit#(2) bank(Bit#(6) i) = transpose ? i[5:4] : i[2:1];
   function Bit#(4) offset(Bit#(6) i) = transpose ? i[3:0] : {i[5:3], i[0]};
   // The value bank k outputs at read-out position pos (row or column pos[5:3], index pos[2:0]).
   function Bit#(6) value(Bit#(6) pos, Bit#(2) k);
      Bit#(1) odd = pos[0] ^ pos[2];
      return transpose ? {k, odd, pos[5:3]} : {pos[5:3], k, odd};
   endfunction

   // Blocks complete and not yet read out, and the blocks being written and read.
   Reg#(ReadState) state <- mkReg(Idle);
   Vector#(n, Reg#(Bool)) complete <- replicateM(mkReg(False));
   Reg#(Bit#(b)) wrBlk <- mkReg(0);
   Reg#(Bit#(b)) rdBlk <- mkReg(0);
   Reg#(Bit#(6)) rdPos <- mkReg(0);
   Bool open = !complete[wrBlk];
   Bool wr = isValid(putting.wget) && open;
   match {.wrIdx, .wrData} = validValue(putting.wget);
   Bool rdDone = state == Active && rdPos == 63;
   rule control;
      if (flushing) begin
         state <= Idle;
         writeVReg(complete, replicate(False));
         wrBlk <= 0;
         rdBlk <= 0;
         rdPos <= 0;
      end else begin
         for (Integer i = 0; i < valueOf(n); i = i + 1)
            if (lasting && open && wrBlk == fromInteger(i)) complete[i] <= True;
            else if (rdDone && rdBlk == fromInteger(i)) complete[i] <= False;
         if (lasting && open) wrBlk <= wrBlk + 1;
         if (rdDone) rdBlk <= rdBlk + 1;
         case (state)
            Idle: if (complete[rdBlk] && readying) state <= Setup;
            Setup: state <= Active;
            Active: begin
               rdPos <= rdPos + 1;
               if (rdPos == 63) state <= Idle;
            end
         endcase
      end
   endrule

   // The banks, read (while reading a block) a cycle ahead: in Setup the first position, then each next one.
   // BEGIN-STITCH
   Vector#(4, BRAM_DUAL_PORT#(Bit#(TAdd#(b, 4)), Int#(w))) banks <- replicateM(mkBRAMCore2(valueOf(n) * 16, False));
   function Int#(w) read(BRAM_DUAL_PORT#(Bit#(TAdd#(b, 4)), Int#(w)) m) = m.b.read;
   Vector#(4, Int#(w)) out = map(read, banks);
   // END-STITCH
   Bit#(6) rdNext = state == Active ? rdPos + 1 : rdPos;
   rule writeBank (wr);
      for (Integer k = 0; k < 4; k = k + 1)
         if (bank(wrIdx) == fromInteger(k)) banks[k].a.put(True, {wrBlk, offset(wrIdx)}, wrData);
   endrule
   rule readBanks (state != Idle);
      for (Integer k = 0; k < 4; k = k + 1) banks[k].b.put(False, {rdBlk, offset(value(rdNext, 0))}, ?);
   endrule

   if (sparse) begin
      // Which values each block has had written since its last read-out, read alongside the banks.
      Vector#(n, Vector#(64, Reg#(Bool))) written <- replicateM(replicateM(mkReg(False)));
      Vector#(4, Reg#(Bool)) rdWritten <- replicateM(mkRegU);
      rule track;
         for (Integer i = 0; i < valueOf(n); i = i + 1)
            for (Integer j = 0; j < 64; j = j + 1)
               if (flushing) written[i][j] <= False;
               else if (wr && wrBlk == fromInteger(i) && wrIdx == fromInteger(j)) written[i][j] <= True;
               else if (rdDone && rdBlk == fromInteger(i)) written[i][j] <= False;
      endrule
      rule readWritten (state != Idle);
         for (Integer k = 0; k < 4; k = k + 1) rdWritten[k] <= written[rdBlk][value(rdNext, fromInteger(k))];
      endrule
      function Int#(w) gate(Reg#(Bool) ok, Int#(w) v) = ok ? v : 0;
      out = zipWith(gate, rdWritten, out);
   end

   // BEGIN-STITCH
   method flush = flushing.send;
   method Action put(Bit#(6) i, Int#(w) v) = putting.wset(tuple2(i, v));
   method last = lasting.send;
   method notFull = open;
   method ready = readying.send;
   method valid = state == Active;
   method data = out;
   method idx = unpack(rdPos[2:0]);
   // END-STITCH
endmodule
// END-CORE

module mkJpegIdct2d(JpegIdct2d);
   Wire#(Bool) start <- mkBypassWire;
   Wire#(Bool) coefValid <- mkBypassWire;
   Wire#(Int#(16)) coef <- mkBypassWire;
   Wire#(Bit#(6)) coefIdx <- mkBypassWire;
   Wire#(Bool) eob <- mkBypassWire;
   Wire#(Bit#(32)) blockId <- mkBypassWire;
   Wire#(Bool) accept <- mkBypassWire;

   // BEGIN-CORE
   // The pipeline: coefficients to rows to columns.
   // BEGIN-STITCH
   BlockBuffer#(4, 16) blocks <- mkBlockBuffer(False, True);
   JpegIdct#(16) rows <- mkJpegIdct(11, id);
   BlockBuffer#(2, 32) columns <- mkBlockBuffer(True, False);  // (Never full: it drains as fast as it fills.)
   function Bit#(6) transposed(Bit#(6) i) = {i[2:0], i[5:3]};
   JpegIdct#(32) cols <- mkJpegIdct(15, transposed);
   rule connect;
      if (start) begin
         blocks.flush;
         columns.flush;
      end
      if (coefValid) blocks.put(coefIdx, coef);
      if (eob) blocks.last;
      if (accept) blocks.ready;
      rows.img(start, False);
      rows.inport(blocks.valid, blocks.data[0], blocks.data[1], blocks.data[2], blocks.data[3], blocks.idx);
      if (rows.outport_valid_o) columns.put(rows.outport_idx_o, rows.outport_data_o);
      if (rows.outport_valid_o && rows.outport_idx_o == 63) columns.last;
      columns.ready;
      cols.img(start, False);
      cols.inport(columns.valid, columns.data[0], columns.data[1], columns.data[2], columns.data[3], columns.idx);
   endrule
   // END-STITCH

   // Block ids, from each block's end of input to its last result: a FIFO of eight (pointers with a wrap bit). Ends
   // of blocks the input buffer doesn't accept are pushed too, as in the original; when it's empty, its output is
   // whatever its read pointer addresses (hence not a bsc FIFO: their head, a register, holds the last value
   // dequeued).
   // BEGIN-LIBRARY
   Vector#(8, Reg#(Bit#(32))) ids <- replicateM(mkRegU);
   Reg#(Bit#(4)) idWr <- mkReg(0);
   Reg#(Bit#(4)) idRd <- mkReg(0);
   Bool idsFull = idWr == (idRd ^ 'b1000);
   Bool idsEmpty = idWr == idRd;
   rule idFifo;
      if (start) begin
         idWr <= 0;
         idRd <= 0;
      end else begin
         if (eob && !idsFull) begin
            ids[idWr[2:0]] <= blockId;
            idWr <= idWr + 1;
         end
         if (cols.outport_valid_o && cols.outport_idx_o == 63 && !idsEmpty) idRd <= idRd + 1;
      end
   endrule
   Bit#(32) headId = ids[idRd[2:0]];
   // END-LIBRARY
   // END-CORE

   method Action img(Bool img_start_i, Bool img_end_i);
      start <= img_start_i;
   endmethod
   method Action inport(Bool inport_valid_i, Int#(16) inport_data_i, Bit#(6) inport_idx_i, Bool inport_eob_i,
                        Bit#(32) inport_id_i);
      coefValid <= inport_valid_i;
      coef <= inport_data_i;
      coefIdx <= inport_idx_i;
      eob <= inport_eob_i;
      blockId <= inport_id_i;
   endmethod
   method Action outport(Bool outport_accept_i);
      accept <= outport_accept_i;
   endmethod
   method inport_accept_o = blocks.notFull;
   method outport_valid_o = cols.outport_valid_o;
   method outport_data_o = cols.outport_data_o;
   method outport_idx_o = cols.outport_idx_o;
   method outport_id_o = headId;
endmodule
// END-COMPONENT

// The drop-in module. rst_i is active high, and BSV's resets active low (unless the Verilog defines
// BSV_POSITIVE_RESET): invert it.
(* synthesize, always_enabled, default_clock_osc = "clk_i", default_reset = "rst_i" *)
module jpeg_idct(JpegIdct2d);
   Reset rst <- invertCurrentReset;
   let idct <- mkJpegIdct2d(reset_by rst);
   return idct;
endmodule

endpackage

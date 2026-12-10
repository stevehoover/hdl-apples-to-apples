// core_jpeg's jpeg_output (../SPEC.md) in Bluespec SystemVerilog: the decoder's output stage. The 2-D IDCT's samples
// (each block's 64 in column order, with the block's id: its kind and position) are written by position into three
// block buffers, Y, Cb and Cr (mkBlockBuffer: a BRAMCore RAM, a level count and a one-sample output stage), and each
// Y block's id into a FIFO (mkDropFifo). Once a block is buffered in all three (4:2:0: a whole MCU), its pixels are
// read out one per cycle in raster order (in 4:2:0, each chroma sample for a 2x2 of pixels), converted to RGB and
// registered as the output, with their coordinates from the id. The block buffer's interface, module header and RAM
// instantiation, the sub-blocks' instantiation and the rule calling their methods are the stitching; the FIFO, a
// generic one, is library code. Behavior is the original's, quirks included (noted "Original:"); reset clears only
// control state. The ports are always-enabled methods named like core_jpeg's, whose arguments reach the rules through
// wires.
package JpegOutput;

import Clocks::*;
// BEGIN-COMPONENT
import Vector::*;
import BRAMCore::*;

// BEGIN-CORE
typedef enum {Monochrome, YCbCr444, YCbCr420, Unsupported} Mode deriving (Bits, Eq);
typedef enum {Y, Cb, Cr, Eoi} Kind deriving (Bits, Eq);  // Eoi: the blocks after an image's last.
typedef struct {
   Kind kind;
   Bit#(14) y;  // The block's position, in blocks.
   Bit#(16) x;
} BlockId deriving (Bits);

// A block buffer: a RAM of n 64-sample blocks, each sample written at its position in the block that the write count
// has reached, and read out in order (raster order; for 4:2:0 chroma, an MCU's pixels in turn) through an output
// stage: the RAM's registered read and a skid register, which keeps a sample offered but not taken.
// BEGIN-STITCH
interface BlockBuffer#(numeric type n);
   method Action flush;                          // (An image start.)
   method Action upsample;                       // 4:2:0 chroma read order (and levels in pixels).
   method Action push(Bit#(6) idx, Bit#(32) v);  // A sample at its position in its block.
   method Action pop;
   method Bit#(32) first;                        // The next sample (or, if there's none, the RAM's last read).
   method UInt#(32) level;                       // Samples written and not yet popped (4:2:0 chroma: pixels).
endinterface

module mkBlockBuffer#(Bool chroma)(BlockBuffer#(n)) provisos (Mul#(n, 64, size), Log#(size, aw), Add#(m, 6, aw));
   PulseWire flushing <- mkPulseWire;
   PulseWire upsampling <- mkPulseWire;
   RWire#(Tuple2#(Bit#(6), Bit#(32))) pushing <- mkRWire;
   PulseWire popping <- mkPulseWire;
   Bool wr = isValid(pushing.wget);
   match {.pushIdx, .pushData} = validValue(pushing.wget);
   BRAM_DUAL_PORT#(Bit#(aw), Bit#(32)) ram <- mkBRAMCore2(valueOf(size), False);
   // END-STITCH
   Reg#(Bit#(aw)) wrPtr <- mkReg(0);
   Reg#(Bit#(aw)) rdPtr <- mkReg(0);
   Reg#(UInt#(32)) count <- mkReg(0);
   Reg#(Bool) rdValid <- mkReg(False);
   Reg#(Bool) skid <- mkReg(False);
   Reg#(Bit#(32)) skidData <- mkRegU;
   Bool valid = rdValid || skid;
   Bool popped = popping && valid;

   // A read is taken (the address advances) when there's a sample to read and the output stage is free or being
   // popped. (Original: a chroma buffer reads while its level counts more than one sample, including the one in its
   // output stage; the Y buffer while its write count is ahead of its reads.)
   Bool readable = chroma ? count > 1 : wrPtr != rdPtr;
   Bool advance = readable && (!valid || popping);

   // 4:2:0 chroma: pixel p of an MCU (in Y block p[7:6], row p[5:3], column p[2:0]) reads row {p[7], p[5:4]} and
   // column {p[6], p[2:1]} of the chroma block in slot mcu, which advances every 256 pixels. upAddr holds the next
   // read's position. (Original: a flush doesn't clear it, so an image's first read can use the last's.)
   function Bit#(6) chromaPos(Bit#(8) p) = {p[7], p[5:4], p[6], p[2:1]};
   Reg#(Bit#(8)) pix <- mkReg(0);
   Reg#(Bit#(m)) mcu <- mkReg(0);
   Reg#(Bit#(6)) upAddr <- mkReg(0);

   // (One rule: the level, pointers and output stage each read state another writes.)
   rule update;
      // The level: 32 bits, as the original's, since after an image's last pixel a 4:2:0 chroma level grows
      // unbounded.
      if (flushing) count <= 0;
      else if (wr || popped) count <= count + (wr ? (upsampling ? 4 : 1) : 0) - (popped ? 1 : 0);

      if (flushing) begin
         wrPtr <= 0;
         rdPtr <= 0;
         pix <= 0;
         mcu <= 0;
      end else begin
         if (wr) wrPtr <= wrPtr + 1;
         if (advance) begin
            rdPtr <= rdPtr + 1;
            pix <= pix + 1;
            if (pix == 255) mcu <= mcu + 1;
         end
      end
      if (advance) upAddr <= chromaPos(pix + 1);

      // The RAM: written whenever a sample comes (a flush doesn't stop it), and read every cycle, registered.
      // (Original: the read isn't held, and a pop with no sample shows it.)
      if (wr) ram.a.put(True, {truncateLSB(wrPtr), pushIdx}, pushData);
      ram.b.put(False, upsampling ? {mcu, upAddr} : rdPtr, ?);

      // The output stage: the sample read (if a read was taken), or the skid register's, which takes a read sample
      // that isn't popped and holds it until it is.
      if (flushing) begin
         rdValid <= False;
         skid <= False;
      end else begin
         rdValid <= advance;
         skid <= valid && !popping;
      end
      if (rdValid && !skid && !popping) skidData <= ram.b.read;
   endrule

   method first = skid ? skidData : ram.b.read;
   // BEGIN-STITCH
   method flush = flushing.send;
   method upsample = upsampling.send;
   method Action push(Bit#(6) idx, Bit#(32) v) = pushing.wset(tuple2(idx, v));
   method pop = popping.send;
   method level = count;
   // END-STITCH
endmodule

// A FIFO of n values of type t (pushes when full are dropped), its head readable even when empty: what its read
// pointer addresses, as in the original (hence not a bsc FIFO: their head, a register, holds the last value dequeued).
// BEGIN-LIBRARY
interface DropFifo#(numeric type n, type t);
   method Action flush;
   method Action push(t x);
   method Action pop;
   method Bool notEmpty;
   method t first;
endinterface

module mkDropFifo(DropFifo#(n, t)) provisos (Bits#(t, tSz), Log#(n, pw));
   PulseWire flushing <- mkPulseWire;
   RWire#(t) pushing <- mkRWire;
   PulseWire popping <- mkPulseWire;
   Vector#(n, Reg#(t)) mem <- replicateM(mkRegU);
   Reg#(Bit#(pw)) wrPtr <- mkReg(0);
   Reg#(Bit#(pw)) rdPtr <- mkReg(0);
   Reg#(UInt#(TAdd#(pw, 1))) count <- mkReg(0);
   Bool enq = isValid(pushing.wget) && count != fromInteger(valueOf(n));
   Bool deq = popping && count != 0;
   rule update;
      if (flushing) begin
         wrPtr <= 0;
         rdPtr <= 0;
         count <= 0;
      end else begin
         if (enq) begin
            mem[wrPtr] <= validValue(pushing.wget);
            wrPtr <= wrPtr + 1;
         end
         if (deq) rdPtr <= rdPtr + 1;
         if (enq != deq) count <= enq ? count + 1 : count - 1;
      end
   endrule

   method flush = flushing.send;
   method push = pushing.wset;
   method pop = popping.send;
   method notEmpty = count != 0;
   method first = mem[rdPtr];
endmodule
// END-LIBRARY
// END-CORE

interface JpegOutput;
   (* prefix = "" *) method Action img(Bool img_start_i, Bool img_end_i, Bit#(16) img_width_i, Bit#(16) img_height_i,
                                       Mode img_mode_i);
   (* prefix = "" *) method Action inport(Bool inport_valid_i, Bit#(32) inport_data_i, Bit#(6) inport_idx_i,
                                          BlockId inport_id_i);
   (* prefix = "" *) method Action outport(Bool outport_accept_i);
   method Bool inport_accept_o;
   method Bool outport_valid_o;
   method Bit#(16) outport_width_o;
   method Bit#(16) outport_height_o;
   method Bit#(16) outport_pixel_x_o;
   method Bit#(16) outport_pixel_y_o;
   method Bit#(8) outport_pixel_r_o;
   method Bit#(8) outport_pixel_g_o;
   method Bit#(8) outport_pixel_b_o;
   method Bool idle_o;
endinterface

module mkJpegOutput(JpegOutput);
   Wire#(Bool) start <- mkBypassWire;
   Wire#(Bit#(16)) width <- mkBypassWire;
   Wire#(Bit#(16)) height <- mkBypassWire;
   Wire#(Mode) mode <- mkBypassWire;
   Wire#(Bool) inValid <- mkBypassWire;
   Wire#(Bit#(32)) inData <- mkBypassWire;
   Wire#(Bit#(6)) inIdx <- mkBypassWire;
   Wire#(BlockId) inId <- mkBypassWire;
   Wire#(Bool) accept <- mkBypassWire;

   // BEGIN-CORE
   // Samples go to their kind's buffer, end-of-image blocks' to all three; each Y block's id, with its first sample,
   // to the FIFO.
   Bool pushY = inValid && (inId.kind == Y || inId.kind == Eoi);
   Bool pushCb = inValid && (inId.kind == Cb || inId.kind == Eoi);
   Bool pushCr = inValid && (inId.kind == Cr || inId.kind == Eoi);
   Bool pushId = pushY && inIdx == 0;
   Bool upsample = mode == YCbCr420;
   Reg#(Bool) active <- mkReg(False);
   Reg#(Bit#(6)) pix <- mkReg(0);
   Reg#(Bit#(2)) quad <- mkReg(0);
   Reg#(Bool) outValid <- mkReg(False);
   Bool pop = active && (!outValid || accept);
   Bool popId = pop && pix == 63;

   // BEGIN-STITCH
   BlockBuffer#(8) yBuf <- mkBlockBuffer(False);
   BlockBuffer#(4) cbBuf <- mkBlockBuffer(True);
   BlockBuffer#(4) crBuf <- mkBlockBuffer(True);
   DropFifo#(8, BlockId) ids <- mkDropFifo;  // The oldest Y block's id: the one being output.
   rule connect;
      if (start) begin
         yBuf.flush;
         cbBuf.flush;
         crBuf.flush;
         ids.flush;
      end
      if (upsample) begin
         cbBuf.upsample;
         crBuf.upsample;
      end
      if (pushY) yBuf.push(inIdx, inData);
      if (pushCb) cbBuf.push(inIdx, inData);
      if (pushCr) crBuf.push(inIdx, inData);
      if (pushId) ids.push(inId);
      if (pop) begin
         yBuf.pop;
         cbBuf.pop;
         crBuf.pop;
      end
      if (popId) ids.pop;
   endrule
   BlockId id = ids.first;
   // END-STITCH

   // Color conversion (JFIF YCbCr to RGB, coefficients in 1/4096ths; samples are centered on 0), saturated.
   function Bit#(8) saturate(Int#(32) v) = v < 0 ? 0 : v > 255 ? 255 : truncate(pack(v));
   Int#(32) luma = 128 + unpack(yBuf.first);
   Int#(32) cb = unpack(cbBuf.first);
   Int#(32) cr = unpack(crBuf.first);
   Bool mono = mode == Monochrome;
   Int#(32) r = mono ? luma : luma + (cr * 5743 >> 12);                    // 1.402 Cr
   Int#(32) g = mono ? luma : luma - (cb * 1410 >> 12) - (cr * 2925 >> 12);  // 0.34414 Cb, 0.71414 Cr
   Int#(32) b = mono ? luma : luma + (cb * 7258 >> 12);                    // 1.772 Cb

   // Read-out: a block's 64 pixels (pix), one per cycle that the output register is free, from when it's buffered
   // (4:2:0: its whole MCU, for the first of the MCU's four Y blocks, counted by quad), into the output register:
   // the pixel, at its block's position x 8 plus its column and row, valid unless it's an end-of-image block's.
   // (Original: an unsupported mode waits as 4:2:0 does.)
   Reg#(Bit#(16)) pixelX <- mkRegU;
   Reg#(Bit#(16)) pixelY <- mkRegU;
   Reg#(Bit#(8)) red <- mkRegU;
   Reg#(Bit#(8)) green <- mkRegU;
   Reg#(Bit#(8)) blue <- mkRegU;
   rule readOut;  // (One rule: the read-out and the output register each read the other's state.)
      if (start) begin
         active <= False;
         pix <= 0;
         quad <= 0;
      end else if (!active)
         case (mode)
            Monochrome: active <= yBuf.level >= 64;
            YCbCr444: active <= yBuf.level >= 64 && cbBuf.level >= 64 && crBuf.level >= 64;
            default: active <= quad != 0 || yBuf.level >= 256 && cbBuf.level >= 256 && crBuf.level >= 256;
         endcase
      else if (pop) begin
         pix <= pix + 1;
         if (pix == 63) begin
            active <= False;
            if (upsample) quad <= quad + 1;
         end
      end
      if (!outValid || accept) outValid <= active && id.kind != Eoi;
      if (pop) begin
         pixelX <= {id.x[12:0], pix[2:0]};
         pixelY <= {id.y[12:0], pix[5:3]};
         red <= saturate(r);
         green <= saturate(g);
         blue <= saturate(b);
      end
   endrule

   // Idle from reset, and from when an end-of-image block is the oldest, until the next image.
   Reg#(Bool) idle <- mkReg(True);
   rule idling;
      if (start) idle <= False;
      else if (ids.notEmpty && id.kind == Eoi) idle <= True;
   endrule

   // Blocks are taken while there's room for two more Y blocks and a chroma block's worth of 4:2:0 pixels, and always
   // once idle. (Original: the Cr level stands for both chroma buffers'.)
   Bool takes = yBuf.level <= 384 && crBuf.level <= 128 || idle;
   // END-CORE

   method Action img(Bool img_start_i, Bool img_end_i, Bit#(16) img_width_i, Bit#(16) img_height_i, Mode img_mode_i);
      start <= img_start_i;
      width <= img_width_i;
      height <= img_height_i;
      mode <= img_mode_i;
   endmethod
   method Action inport(Bool inport_valid_i, Bit#(32) inport_data_i, Bit#(6) inport_idx_i, BlockId inport_id_i);
      inValid <= inport_valid_i;
      inData <= inport_data_i;
      inIdx <= inport_idx_i;
      inId <= inport_id_i;
   endmethod
   method Action outport(Bool outport_accept_i);
      accept <= outport_accept_i;
   endmethod
   method inport_accept_o = takes;
   method outport_valid_o = outValid;
   method outport_width_o = width;
   method outport_height_o = height;
   method outport_pixel_x_o = pixelX;
   method outport_pixel_y_o = pixelY;
   method outport_pixel_r_o = red;
   method outport_pixel_g_o = green;
   method outport_pixel_b_o = blue;
   method idle_o = idle;
endmodule
// END-COMPONENT

// The drop-in module. rst_i is active high, and BSV's resets active low (unless the Verilog defines
// BSV_POSITIVE_RESET): invert it.
(* synthesize, always_enabled, default_clock_osc = "clk_i", default_reset = "rst_i" *)
module jpeg_output(JpegOutput);
   Reset rst <- invertCurrentReset;
   let stage <- mkJpegOutput(reset_by rst);
   return stage;
endmodule

endpackage

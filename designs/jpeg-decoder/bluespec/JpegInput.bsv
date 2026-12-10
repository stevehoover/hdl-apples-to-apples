// core_jpeg's jpeg_input (../../jpeg-input/SPEC.md) in Bluespec SystemVerilog: its ports always-enabled methods named
// by attributes and subinterfaces. A byte of the input word per cycle feeds a marker/segment parser, header field
// registers and the three output streams; four rules, all firing every cycle, update them. The jpeg-input design's
// (../../jpeg-input/bluespec/), copied as a team reuses its own modules: a sub-block of jpeg_core here, so its drop-in
// wrapper is left out, it exports only its interface (its Kind and Mode would clash with JpegOutput's), and its
// interface (the interfaces, module header, argument wires and methods) is stitching (METRICS.md "Code tiers").
package JpegInput;

// BEGIN-COMPONENT
export WordIn(..), ImageOut(..), ByteOut(..), JpegInput(..), mkJpegInput;
import Vector::*;

// BEGIN-CORE
// What the parser is in: before an image, between segments, a segment's header and body, or entropy-coded data.
typedef enum {Idle, Active, Ecs, Skip, Dqt, Dht, Sof, Sos} Kind deriving (Bits, Eq);
typedef enum {Monochrome, YCbCr444, YCbCr420, Unsupported} Mode deriving (Bits, Eq);

// Between segments, where a marker's code leads (skipping SOF2, DRI, RSTn, APPn and COM).
function Kind segment(Bit#(8) code) =
   code == 'hD9 ? Idle : code == 'hDA ? Sos : code == 'hC0 ? Sof : code == 'hDB ? Dqt : code == 'hC4 ? Dht :
   code == 'hC2 || code == 'hDD || code[7:3] == 'b11010 || code[7:4] == 'hE || code == 'hFE ? Skip : Active;

// BEGIN-STITCH
// The ports, as always-enabled methods named like core_jpeg's (a subinterface's name prefixes its methods').
interface WordIn;  // The input stream: AXI-Stream words of 4 bytes.
   (* prefix = "" *) method Action put(Bool valid_i, Bit#(32) data_i, Bit#(4) strb_i, Bool last_i);
   method Bool accept_o;
endinterface

interface ImageOut;
   method Bool start_o;
   method Bool end_o;
   method Bit#(16) width_o;
   method Bit#(16) height_o;
   method Bit#(2) mode_o;
   method Bit#(2) dqt_table_y_o;
   method Bit#(2) dqt_table_cb_o;
   method Bit#(2) dqt_table_cr_o;
endinterface

interface ByteOut;  // An output stream, a byte at a time.
   method Bool valid_o;
   method Bit#(8) data_o;
   method Bool last_o;
   method Action accept(Bool i);
endinterface

interface JpegInput;
   interface WordIn inport;
   interface ImageOut img;
   interface ByteOut dqt_cfg;
   interface ByteOut dht_cfg;
   interface ByteOut data;
endinterface

function ByteOut byteOut(Bool valid, Bit#(8) data, Bool last, Wire#(Bool) accepted) = interface ByteOut
      method valid_o = valid;
      method data_o = data;
      method last_o = last;
      method Action accept(Bool i);
         accepted <= i;
      endmethod
   endinterface;

module mkJpegInput(JpegInput);
   Wire#(Bool) valid <- mkBypassWire;
   Wire#(Bit#(32)) word <- mkBypassWire;
   Wire#(Bit#(4)) strb <- mkBypassWire;
   Wire#(Bool) last <- mkBypassWire;
   Wire#(Bool) dqtAccept <- mkBypassWire;
   Wire#(Bool) dhtAccept <- mkBypassWire;
   Wire#(Bool) dataAccept <- mkBypassWire;
   // END-STITCH

   Reg#(UInt#(2)) byteIdx <- mkReg(0);
   Reg#(Bit#(8)) prev <- mkReg(0);
   Reg#(Kind) kind <- mkReg(Idle);
   Reg#(UInt#(2)) hdr <- mkRegU;  // In a segment, length bytes to come,
   Reg#(UInt#(16)) len <- mkRegU;  // then body bytes. (Only the length's low byte counts, as in the original.)

   // The current byte of the input word. A word is accepted with its last byte (or its first, if last).
   Vector#(4, Bit#(8)) bytes = unpack(word);
   Bit#(8) b = strb[byteIdx] == 1 ? bytes[byteIdx] : 0;
   // Markers: FF, then a code.
   Bool marker = valid && prev == 'hFF;
   Bool soi = marker && b == 'hD8;
   Bool eoi = marker && b == 'hD9;
   Bool sos = marker && b == 'hDA;
   Bool sof0 = marker && b == 'hC0;
   Bool stuffed = marker && b == 0;

   Bool body = hdr == 0;
   Bool inSegment = kind != Idle && kind != Active && kind != Ecs;
   Bool dqt = valid && body && kind == Dqt;  // A byte for the DQT stream.
   Bool dht = valid && body && kind == Dht;
   Bool ecs = kind == Ecs;
   // The input waits for the stream its byte goes to.
   Bool accept = dqt ? dqtAccept : dht ? dhtAccept : ecs ? dataAccept || stuffed : True;
   Bool take = valid && accept;
   Bool wordAccept = (byteIdx == 3 || last) && accept;
   Bool segEnd = body && take && len <= 1;
   Bool segLast = last || len == 1;

   rule parse;
      if (take) begin
         byteIdx <= last ? 0 : byteIdx + 1;
         prev <= last ? 0 : b;
      end
      if (take && last) kind <= Idle;
      else case (kind)
         Idle: if (soi) kind <= Active;
         Active: if (marker) kind <= segment(b);
         Ecs: if (eoi) kind <= Idle;
         default: if (segEnd) kind <= kind == Sos ? Ecs : Active;
      endcase
      if (kind == Active) hdr <= 2;
      else if (valid && !body) hdr <= hdr - 1;
      if (valid && hdr == 1) len <= zeroExtend(unpack(b)) - 2;
      else if (inSegment && body && take) len <= len - 1;
   endrule

   // The frame header (SOF0): fields at byte idx of its body (written in input gaps too, with their 0 data, as in the
   // original), cleared by any SOF0 marker.
   Reg#(UInt#(6)) idx <- mkRegU;
   Reg#(Bit#(16)) height <- mkReg(0);
   Reg#(Bit#(16)) width <- mkReg(0);
   Reg#(UInt#(8)) comps <- mkReg(0);
   Vector#(3, Reg#(Bit#(8))) factors <- replicateM(mkReg(0));  // Y, Cb, Cr sampling factors (horizontal, vertical)
   Vector#(3, Reg#(Bit#(2))) tables <- replicateM(mkReg(0));  // and quantization tables.
   Reg#(Mode) mode <- mkReg(Unsupported);
   Bool sof = body && kind == Sof;
   Bool chroma11 = factors[1] == 'h11 && factors[2] == 'h11;

   rule frameHeader;
      if (!body) idx <= 0;
      else if (sof && valid) idx <= idx + 1;
      if (sof0) begin
         height <= 0;
         width <= 0;
         comps <= 0;
         writeVReg(factors, replicate(0));
         writeVReg(tables, replicate(0));
         mode <= Unsupported;
      end else if (sof) begin
         case (idx)
            1: height <= {b, 0};
            2: height[7:0] <= b;
            3: width <= {b, 0};
            4: width[7:0] <= b;
            5: comps <= unpack(b);
         endcase
         for (Integer c = 0; c < 3; c = c + 1) begin
            if (idx == fromInteger(7 + 3 * c)) factors[c] <= b;
            if (idx == fromInteger(8 + 3 * c)) tables[c] <= b[1:0];
         end
         if (segEnd && !last)
            mode <= comps == 1 ? Monochrome :
                    comps == 3 && chroma11 && factors[0] == 'h11 ? YCbCr444 :
                    comps == 3 && chroma11 && factors[0] == 'h22 ? YCbCr420 :
                                                                   Unsupported;
      end
   endrule

   // Entropy-coded data goes out a byte behind, so that EOI marks its last byte, without the 00 stuffed after each FF.
   Reg#(Bool) pending <- mkReg(False);
   Reg#(Bit#(8)) held <- mkRegU;
   Bool shift = valid && dataAccept;
   Bool dataValid = pending && valid && !eoi;
   Bool dataLast = pending && eoi;

   rule entropyData;
      if (shift) held <= b;
      if (shift) pending <= ecs && !stuffed && !eoi;
      else if (!ecs) pending <= False;
   endrule

   // Image start (SOI to SOS) and end (from EOI to the next SOI).
   Reg#(Bool) started <- mkReg(False);
   Reg#(Bool) ended <- mkReg(True);
   Bool newImage = kind == Idle && soi;
   Bool imgEnd = ended || eoi;

   rule image;
      if (newImage) started <= True;
      else if (sos) started <= False;
      if (newImage) ended <= False;
      else if (eoi) ended <= True;
   endrule

   // BEGIN-STITCH
   interface WordIn inport;
      method Action put(Bool valid_i, Bit#(32) data_i, Bit#(4) strb_i, Bool last_i);
         valid <= valid_i;
         word <= data_i;
         strb <= strb_i;
         last <= last_i;
      endmethod
      method accept_o = wordAccept;
   endinterface
   interface ImageOut img;
      method start_o = started;
      method end_o = imgEnd;
      method width_o = width;
      method height_o = height;
      method mode_o = pack(mode);
      method dqt_table_y_o = tables[0];
      method dqt_table_cb_o = tables[1];
      method dqt_table_cr_o = tables[2];
   endinterface
   interface dqt_cfg = byteOut(dqt, b, segLast, dqtAccept);
   interface dht_cfg = byteOut(dht, b, segLast, dhtAccept);
   interface data = byteOut(dataValid, held, dataLast, dataAccept);
   // END-STITCH
endmodule
// END-CORE
// END-COMPONENT

endpackage

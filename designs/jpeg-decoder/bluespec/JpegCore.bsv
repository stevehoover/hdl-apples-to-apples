// core_jpeg's jpeg_core (../SPEC.md) in Bluespec SystemVerilog: the whole baseline JPEG decoder, JPEG file bytes in
// and RGB pixels with their coordinates out, as a pipeline of the original's modules:
//
//   mkJpegInput    markers and segments: DQT bodies to the Dqt, the frame header's fields to the stages, scan bytes
//   mkBitBuffer    the scan's next 32 bits, from any bit position
//   mkMcuProc      Huffman decoding of each block's coefficients (with mkDht, the standard tables generated from
//                  T.81 Annex K, and mkMcuId, each block's kind and position)
//   mkDqt          dequantization, and zig-zag order to row-major
//   mkJpegIdct2d   the 2-D IDCT (block buffers and mkJpegIdct, for rows and for columns)
//   mkJpegOutput   YCbCr to RGB (4:2:0 chroma upsampled) and the pixel output
//
// Flow control: the bit buffer holds back scan bytes when full; a block's decoding starts only when the IDCT can
// take it; the output stage holds back IDCT blocks when its buffers are full. The new stages take the interfaces they
// read and call as module arguments (the bit buffer jpeg_input's data stream; the Huffman decoder the bit buffer, the
// tables and the dequantizer's input), so they connect themselves; the reused ones (jpeg-input, jpeg-idct2d,
// jpeg-output), whose methods take their inputs every cycle, are called by one connecting rule here. Throughout,
// reset (and an image start) clears only control state, and the RAMs are synchronous-read (BRAMCore) with the
// original's timing. The original's writable Huffman tables (SUPPORT_WRITABLE_DHT) aren't implemented: the host uses
// the standard ones, and DHT segments are accepted and ignored, as there.
package JpegCore;

import Clocks::*;
// BEGIN-COMPONENT
import JpegInput::*;
import JpegBitBuffer::*;
import JpegDht::*;
import JpegMcuProc::*;
import JpegDqt::*;
import JpegIdct2d::*;
import JpegOutput::*;

interface JpegCore;
   interface WordIn inport;  // JPEG file bytes, four per word (AXI-Stream).
   (* prefix = "" *) method Action outport(Bool outport_accept_i);
   method Bool outport_valid_o;  // A pixel.
   method Bit#(16) outport_width_o;
   method Bit#(16) outport_height_o;
   method Bit#(16) outport_pixel_x_o;
   method Bit#(16) outport_pixel_y_o;
   method Bit#(8) outport_pixel_r_o;
   method Bit#(8) outport_pixel_g_o;
   method Bit#(8) outport_pixel_b_o;
   method Bool idle_o;
endinterface

module mkJpegCore(JpegCore);
   // BEGIN-CORE
   // BEGIN-STITCH
   JpegInput parser <- mkJpegInput;
   ImageOut img = parser.img;
   BitBuffer bits <- mkBitBuffer(img, parser.data);
   Dht dht <- mkDht;
   JpegIdct2d idct <- mkJpegIdct2d;
   JpegOutput pixels <- mkJpegOutput;
   Dqt dqt <- mkDqt(img, parser.dqt_cfg, idct.inport_accept_o);
   Empty mcu <- mkMcuProc(img, bits, dht, dqt.in);
   rule connect;
      parser.dqt_cfg.accept(True);
      parser.dht_cfg.accept(True);
      idct.img(img.start_o, img.end_o);
      idct.inport(dqt.valid, dqt.first.data, dqt.first.idx, dqt.eob, pack(dqt.first.id));
      idct.outport(pixels.inport_accept_o);
      pixels.img(img.start_o, img.end_o, img.width_o, img.height_o, unpack(img.mode_o));
      pixels.inport(idct.outport_valid_o, pack(idct.outport_data_o), idct.outport_idx_o, unpack(idct.outport_id_o));
   endrule

   interface inport = parser.inport;
   method outport = pixels.outport;
   method outport_valid_o = pixels.outport_valid_o;
   method outport_width_o = pixels.outport_width_o;
   method outport_height_o = pixels.outport_height_o;
   method outport_pixel_x_o = pixels.outport_pixel_x_o;
   method outport_pixel_y_o = pixels.outport_pixel_y_o;
   method outport_pixel_r_o = pixels.outport_pixel_r_o;
   method outport_pixel_g_o = pixels.outport_pixel_g_o;
   method outport_pixel_b_o = pixels.outport_pixel_b_o;
   method idle_o = pixels.idle_o;
   // END-STITCH
   // END-CORE
endmodule
// END-COMPONENT

// The drop-in module. rst_i is active high, and BSV's resets active low (unless the Verilog defines
// BSV_POSITIVE_RESET): invert it.
(* synthesize, always_enabled, default_clock_osc = "clk_i", default_reset = "rst_i" *)
module jpeg_core(JpegCore);
   Reset rst <- invertCurrentReset;
   let decoder <- mkJpegCore(reset_by rst);
   return decoder;
endmodule

endpackage

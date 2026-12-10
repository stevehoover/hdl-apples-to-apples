\m5_TLV_version 1d --clkAlways: tl-x.org
\m5
   // core_jpeg's jpeg_output (../SPEC.md) in TL-Verilog: the decoder's output stage, as a macro (one |out stage)
   // instantiated in a drop-in module with the original's ports. The 2-D IDCT's samples (each block's 64 in column
   // order, with the block's id: its kind and position) are written by position into three block buffers, /luma, /cb
   // and /cr (the buffer macro: a RAM, a level count and a one-sample output stage), and each Y block's id into a
   // FIFO, /ids (the UART design's, fifo.tlv). Once a block is buffered in all three (4:2:0: a whole MCU), its
   // pixels are read out one per cycle in raster order (in 4:2:0, each chroma sample for a 2x2 of pixels), converted
   // to RGB and registered as the output, with their coordinates from the id. The sub-blocks are scopes of the stage,
   // made by macros whose arguments name the stage's signals. Behavior is the original's, quirks included (noted
   // "Original:"); reset clears only control state. (--clkAlways: when-conditions don't gate clocks here.)
   // BEGIN-COMPONENT
   use(m5-1.0)
\SV
   m4_include_lib(['./fifo.tlv'])
// BEGIN-CORE
// BEGIN-STITCH
\TLV buffer(/_buf, #_blk_bits, #_chroma, $_reset, $_flush, $_upsample, $_push, $_idx, $_data, $_pop)
   // END-STITCH
   // A block buffer: a RAM of 2^#_blk_bits 64-sample blocks, each sample ($_push, $_data) written at its position
   // in the block ($_idx) that the write count has reached, and read out in order (raster order; for 4:2:0 chroma,
   // $_upsample, an MCU's pixels in turn) through an output stage: the RAM's registered read and a skid register,
   // which keeps a sample offered ($valid, $out) but not taken ($_pop). $Level counts the samples written and not
   // yet popped (4:2:0 chroma: pixels, four per sample). With #_chroma, the read order and level are chroma's.
   /_buf
      // BEGIN-STITCH
      $reset = $_reset;
      $flush = $_flush;
      $upsample = $_upsample;
      $push = $_push;
      $idx[5:0] = $_idx;
      $data[31:0] = $_data;
      $pop = $_pop;
      // END-STITCH
      // The level: 32 bits, as the original's, since after an image's last pixel a 4:2:0 chroma level grows
      // unbounded.
      $taken = $pop && $valid;
      $Level[31:0] <= $flush ? 32'b0 :
                      $push || $taken ? $Level + ($push ? ($upsample ? 4 : 1) : 0) - $taken :
                                        $Level;
      // A read is taken (the address advances) when there's a sample to read and the output stage is free or being
      // popped. (Original: a chroma buffer reads while its level counts more than one sample, including the one in
      // its output stage; the Y buffer while its write count is ahead of its reads.)
      $advance = (#_chroma ? $Level > 1 : $WrPtr != $RdPtr) && (! $valid || $pop);
      $WrPtr[#_blk_bits+5:0] <= $flush ? '0 : $push ? $WrPtr + 1 : $WrPtr;
      $RdPtr[#_blk_bits+5:0] <= $flush ? '0 : $advance ? $RdPtr + 1 : $RdPtr;
      // 4:2:0 chroma: pixel p of an MCU (in Y block p[7:6], row p[5:3], column p[2:0]) reads row {p[7], p[5:4]} and
      // column {p[6], p[2:1]} of the chroma block in slot $Mcu, which advances every 256 pixels. $UpAddr holds the
      // next read's position. (Original: a flush doesn't clear it, so an image's first read can use the last's.)
      $Pix[7:0] <= $flush ? 8'b0 : $advance ? $Pix + 1 : $Pix;
      $Mcu[#_blk_bits-1:0] <= $flush ? '0 : $advance && $Pix == 255 ? $Mcu + 1 : $Mcu;
      $next_pix[7:0] = $Pix + 1;
      $UpAddr[5:0] <= $reset ? 6'b0 :
                      $advance ? {$next_pix[7], $next_pix[5:4], $next_pix[6], $next_pix[2:1]} :
                                 $UpAddr;
      // The RAM: written whenever a sample comes (a flush doesn't stop it), and read every cycle, registered.
      // (Original: the read isn't held, and a pop with no sample shows it.) TL-Verilog has no memory primitive, so
      // it's built from registers: a replicated scope, each entry decoding its write.
      $wr_addr[#_blk_bits+5:0] = {$WrPtr[#_blk_bits+5:6], $idx};
      $rd_addr[#_blk_bits+5:0] = $upsample ? {$Mcu, $UpAddr} : $RdPtr;
      // BEGIN-LIBRARY
      /entry[m5_calc((64 << #_blk_bits) - 1):0]
         $write = /_buf$push && /_buf$wr_addr == #entry;
         ?$write
            $Value[31:0] <= /_buf$data;
      $RdData[31:0] <= /entry[$rd_addr]$Value;
      // END-LIBRARY
      // The output stage: the sample read (if a read was taken), or the skid register's, which takes a read sample
      // that isn't popped and holds it until it is.
      $RdValid <= $flush ? 1'b0 : $advance;
      $Skid <= $flush ? 1'b0 : $valid && ! $pop;
      $SkidData[31:0] <= $RdValid && ! $Skid && ! $pop ? $RdData : $SkidData;
      $valid = $RdValid || $Skid;
      $out[31:0] = $Skid ? $SkidData : $RdData;

\TLV jpeg_output($_reset, $_start, $_mode, $_valid, $_data, $_idx, $_id, $_accept)
   // |out@1: takes the 2-D IDCT's samples ($_valid, $_data at block position $_idx, with the block's $_id) while
   // $accept, and outputs pixels ($OutValid, $PosX, $PosY, $Red, $Green, $Blue, held until $_accept) in the
   // image's mode ($_mode, from an image start, $_start, to the next); $Idle after an image's end.
   \SV_plus
      typedef enum logic [1:0] {MONOCHROME, YCBCR_444, YCBCR_420, UNSUPPORTED} mode_t;
      typedef enum logic [1:0] {Y, CB, CR, EOI} kind_t;  // EOI: the blocks after an image's last.
      // JFIF color conversion: v x k/4096 (samples are centered on 0); and saturation to a byte.
      function automatic logic [31:0] scaled(logic signed [31:0] v, int k); return v * k >>> 12; endfunction
      function automatic logic [7:0] saturate(logic signed [31:0] v);
         return v < 0 ? 8'd0 : v > 255 ? 8'd255 : v[7:0];
      endfunction
   |out
      @1
         // BEGIN-STITCH
         $reset = $_reset;
         $start = $_start;
         $mode[1:0] = $_mode;
         // END-STITCH
         // Samples go to their kind's buffer, end-of-image blocks' to all three; each Y block's id, with its first
         // sample, to the FIFO. (An id: its kind in 31:30, then its position in blocks, y in 29:16 and x in 15:0.)
         $kind[1:0] = $_id[31:30];
         $push_y = $_valid && ($kind == Y || $kind == EOI);
         $push_cb = $_valid && ($kind == CB || $kind == EOI);
         $push_cr = $_valid && ($kind == CR || $kind == EOI);
         $upsample = $mode == YCBCR_420;
         // BEGIN-STITCH
         m5+buffer(/luma, 3, 0, |out$reset, |out$reset || |out$start, 1'b0, |out$push_y, $_idx, $_data, |out$pop)
         m5+buffer(/cb, 2, 1, |out$reset, |out$reset || |out$start, |out$upsample, |out$push_cb, $_idx, $_data,
                   |out$pop)
         m5+buffer(/cr, 2, 1, |out$reset, |out$reset || |out$start, |out$upsample, |out$push_cr, $_idx, $_data,
                   |out$pop)
         m5+fifo(/ids, 32, |out$push_y && $_idx == 0, |out$pop_id, $_id, |out$reset || |out$start)
         // END-STITCH
         $head_eoi = /ids$data[31:30] == EOI;  // (The oldest Y block's: the one being output.)

         // Blocks are taken while there's room for two more Y blocks and a chroma block's worth of 4:2:0 pixels,
         // and always once idle. (Original: the Cr level stands for both chroma buffers'.)
         $accept = /luma$Level <= 384 && /cr$Level <= 128 || $Idle;

         // Read-out: a block's 64 pixels ($Pix), one per cycle that the output register is free, from when it's
         // buffered (4:2:0: its whole MCU, for the first of the MCU's four Y blocks, counted by $Quad). (Original:
         // an unsupported mode waits as 4:2:0 does.)
         $pop = $Active && (! $OutValid || $_accept);
         $pop_id = $pop && $Pix == 63;
         $ready = $mode == MONOCHROME ? /luma$Level >= 64 :
                  $mode == YCBCR_444  ? /luma$Level >= 64 && /cb$Level >= 64 && /cr$Level >= 64 :
                                        $Quad != 0 || /luma$Level >= 256 && /cb$Level >= 256 && /cr$Level >= 256;
         $flush = $reset || $start;
         $Active <= $flush ? 1'b0 : ! $Active ? $ready : $pop_id ? 1'b0 : $Active;
         $Pix[5:0] <= $flush ? 6'b0 : $pop ? $Pix + 1 : $Pix;
         $Quad[1:0] <= $flush ? 2'b0 : $pop_id && $upsample ? $Quad + 1 : $Quad;

         // Color conversion (coefficients in 1/4096ths), saturated.
         $luma[31:0] = 128 + /luma$out;
         $r[31:0] = $luma + scaled(/cr$out, 5743);                              // 1.402 Cr
         $g[31:0] = $luma - scaled(/cb$out, 1410) - scaled(/cr$out, 2925);      // 0.34414 Cb, 0.71414 Cr
         $b[31:0] = $luma + scaled(/cb$out, 7258);                              // 1.772 Cb
         $mono = $mode == MONOCHROME;

         // The output pixel, registered as it's popped (at its block's position x 8, plus its column and row), valid
         // unless it's an end-of-image block's.
         $OutValid <= $reset ? 1'b0 : ! $OutValid || $_accept ? $Active && ! $head_eoi : $OutValid;
         ?$pop
            $PosX[15:0] <= {/ids$data[12:0], $Pix[2:0]};
            $PosY[15:0] <= {/ids$data[28:16], $Pix[5:3]};
            $Red[7:0] <= saturate($mono ? $luma : $r);
            $Green[7:0] <= saturate($mono ? $luma : $g);
            $Blue[7:0] <= saturate($mono ? $luma : $b);

         // Idle from reset, and from when an end-of-image block is the oldest, until the next image.
         $Idle <= $reset ? 1'b1 : $start ? 1'b0 : /ids$valid && $head_eoi ? 1'b1 : $Idle;
// END-CORE
// END-COMPONENT
\SV
   module jpeg_output (
      input clk_i, rst_i, img_start_i, img_end_i,
      input [15:0] img_width_i, img_height_i,
      input [1:0] img_mode_i,
      input inport_valid_i,
      input [31:0] inport_data_i,
      input [5:0] inport_idx_i,
      input [31:0] inport_id_i,
      input outport_accept_i,
      output inport_accept_o, outport_valid_o,
      output [15:0] outport_width_o, outport_height_o, outport_pixel_x_o, outport_pixel_y_o,
      output [7:0] outport_pixel_r_o, outport_pixel_g_o, outport_pixel_b_o,
      output idle_o);
   wire clk = clk_i;  // (SandPiper's flip-flops use clk.)
   assign outport_width_o = img_width_i;
   assign outport_height_o = img_height_i;
\TLV
   m5+jpeg_output(*rst_i, *img_start_i, *img_mode_i, *inport_valid_i, *inport_data_i, *inport_idx_i, *inport_id_i,
                  *outport_accept_i)
   |out
      @1
         *inport_accept_o = $accept;
         *outport_valid_o = $OutValid;
         *outport_pixel_x_o = $PosX;
         *outport_pixel_y_o = $PosY;
         *outport_pixel_r_o = $Red;
         *outport_pixel_g_o = $Green;
         *outport_pixel_b_o = $Blue;
         *idle_o = $Idle;
\SV
   endmodule

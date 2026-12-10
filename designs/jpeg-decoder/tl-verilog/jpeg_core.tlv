\m5_TLV_version 1d --clkAlways --fmtFullHdlHier: tl-x.org
\m5
   // core_jpeg's jpeg_core (../SPEC.md) in TL-Verilog: the whole baseline JPEG decoder, JPEG file bytes in and RGB
   // pixels with their coordinates out, as a macro composing the stages, each a macro (a file of its own):
   //
   //   jpeg_input      /input|parse: markers and segments: DQT bodies to |dqt, the frame header's fields, scan bytes
   //   jpeg_bitbuffer  |bits: the scan's next 32 bits, from any bit position
   //   jpeg_mcu        /mcu|mcu: Huffman decoding of each block's coefficients (with jpeg_dht, |dht: the standard
   //                   tables, generated from T.81 Annex K), and each block's kind and position
   //   jpeg_dqt        |dqt: dequantization, and zig-zag order to row-major
   //   jpeg_idct2d     the 2-D IDCT (jpeg_idct.tlv: /blocks, /rows, /trans, /cols, |ids)
   //   jpeg_output     /output|out: YCbCr to RGB (4:2:0 chroma upsampled) and the pixel output
   //
   // instantiated in a drop-in module with the original's ports. Flow control: the bit buffer holds back scan bytes
   // when full; a block's decoding starts only when the IDCT can take it; the output stage holds back IDCT blocks
   // when its buffers are full. The jpeg-input, jpeg-idct2d and jpeg-output macros are reused as a team reuses its
   // own components (each file's header says what changed); the entropy decoding is new. Stages connect by naming
   // each other's pipesignals in the arguments, aligned to the stage that reads them (>>N, <<N). A stage whose
   // \SV_plus declarations would clash with another's (types, enum values) is in a scope of its own (with
   // --fmtFullHdlHier, a generate block); the others are at the top, where constant functions can be declared and
   // where the 2-D IDCT's scopes name each other. Reset (and an image start) clears only control state, and the
   // RAMs (registers: TL-Verilog has no memory primitive) have the original's read timing. The original's writable
   // Huffman tables (SUPPORT_WRITABLE_DHT) aren't implemented: the host uses the standard ones, and DHT segments are
   // accepted and ignored, as there. (--clkAlways: when-conditions don't gate clocks.)
   // BEGIN-COMPONENT
   use(m5-1.0)
\SV
   m4_include_lib(['./jpeg_input.tlv'])
   m4_include_lib(['./jpeg_bitbuffer.tlv'])
   m4_include_lib(['./jpeg_dht.tlv'])
   m4_include_lib(['./jpeg_mcu.tlv'])
   m4_include_lib(['./jpeg_dqt.tlv'])
   m4_include_lib(['./jpeg_idct.tlv'])
   m4_include_lib(['./jpeg_output.tlv'])
\TLV jpeg_decoder($_reset, $_valid, $_data, $_strb, $_last, $_accept)
   // JPEG file bytes in (AXI-Stream words: $_valid, $_data, $_strb, $_last; accepted when /input|parse$word_accept),
   // pixels out (/output|out: $OutValid, $PosX, $PosY, $Red, $Green, $Blue, held until $_accept, in an image of
   // /input|parse$Width by $Height; $Idle).
   // BEGIN-CORE
   // BEGIN-STITCH
   \SV_plus
      // The image start and the coefficients' ends of blocks: SystemVerilog signals, since the 2-D IDCT reads them
      // at more than one stage (a pipesignal argument would name one stage's value).
      logic img_start, coeff_eob;
   /input
      m5+jpeg_input($_reset, $_valid, $_data, $_strb, $_last, 1'b1, 1'b1, /top|bits>>0$accept)
      |parse
         @1
            *img_start = $Start;
   m5+jpeg_bitbuffer($_reset, *img_start, /top/input|parse>>0$data_valid, /top/input|parse>>0$Data,
                     /top/input|parse>>0$data_last, /top/mcu|mcu>>0$pop)
   m5+jpeg_dht($_reset, /top/mcu|mcu>>0$lookup_req, /top/mcu|mcu>>0$lookup_table, /top/mcu|mcu>>0$lookup_input)
   /mcu
      m5+jpeg_mcu($_reset, *img_start, /top/input|parse>>0$img_end, /top/input|parse>>0$Width,
                  /top/input|parse>>0$Mode, /top|bits>>0$out_valid, /top|bits>>0$out,
                  /top|dht>>0$Valid, /top|dht>>0$Width, /top|dht>>0$Value, /top|dqt>>0$blk_space)
   m5+jpeg_dqt($_reset, *img_start, /top/input|parse/comp[0]>>0$Table, /top/input|parse/comp[1]>>0$Table,
               /top/input|parse/comp[2]>>0$Table, /top/input|parse>>0$dqt_valid, /top/input|parse>>0$byte,
               /top/input|parse>>0$seg_last, /top/mcu|mcu>>0$out_valid, /top/mcu|mcu>>0$Coeff,
               /top/mcu|mcu>>0$out_idx, /top/mcu|mcu>>0$id, /top/mcu|mcu>>0$out_eob, /top/blocks|buf>>0$accept)
   |dqt
      @1
         *coeff_eob = $out_eob;
   m5+jpeg_idct2d($_reset, *img_start, /top|dqt>>0$OutValid, /top|dqt>>0$OutData, /top|dqt>>0$OutIdx,
                  *coeff_eob, /top|dqt<<3$OutId, /top/output|out>>0$accept)
   /output
      m5+jpeg_output($_reset, *img_start, /top/input|parse>>0$Mode, /top/cols|idct>>3$out_valid,
                     /top/cols|idct>>3$out_data, /top/cols|idct>>3$out_idx, /top|ids/fifo>>3$data, $_accept)
   // END-STITCH
   // END-CORE
// END-COMPONENT
\SV
   module jpeg_core (
      input clk_i, rst_i, inport_valid_i,
      input [31:0] inport_data_i,
      input [3:0] inport_strb_i,
      input inport_last_i, outport_accept_i,
      output inport_accept_o, outport_valid_o,
      output [15:0] outport_width_o, outport_height_o, outport_pixel_x_o, outport_pixel_y_o,
      output [7:0] outport_pixel_r_o, outport_pixel_g_o, outport_pixel_b_o,
      output idle_o);
   wire clk = clk_i;  // (SandPiper's flip-flops use clk.)
\TLV
   m5+jpeg_decoder(*rst_i, *inport_valid_i, *inport_data_i, *inport_strb_i, *inport_last_i, *outport_accept_i)
   /input
      |parse
         @1
            *inport_accept_o = $word_accept;
            *outport_width_o = $Width;
            *outport_height_o = $Height;
   /output
      |out
         @1
            *outport_valid_o = $OutValid;
            *outport_pixel_x_o = $PosX;
            *outport_pixel_y_o = $PosY;
            *outport_pixel_r_o = $Red;
            *outport_pixel_g_o = $Green;
            *outport_pixel_b_o = $Blue;
            *idle_o = $Idle;
\SV
   endmodule

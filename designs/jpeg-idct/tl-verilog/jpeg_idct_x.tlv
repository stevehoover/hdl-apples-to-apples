\m5_TLV_version 1d --clkAlways: tl-x.org
\SV
   // core_jpeg's jpeg_idct_x, the row IDCT: 16-bit inputs, results >>> 11, row-major index (jpeg_idct.tlv).
   m4_include_lib(['./jpeg_idct.tlv'])
   module jpeg_idct_x (
      input clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
      input [15:0] inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i,
      input [2:0] inport_idx_i,
      output outport_valid_o,
      output [31:0] outport_data_o,
      output [5:0] outport_idx_o);
   wire clk = clk_i;  // (SandPiper's flip-flops use clk.)
\TLV
   m5+jpeg_idct(*rst_i, *img_start_i, *inport_valid_i, *inport_idx_i, *inport_data0_i, *inport_data1_i,
                *inport_data2_i, *inport_data3_i, 11)
   |idct
      @4
         *outport_valid_o = $out_valid;
         *outport_data_o = $out_data;
         *outport_idx_o = $Ptr;
\SV
   endmodule

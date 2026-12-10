// jpeg_idct_x and jpeg_idct_y from PyMTL3's JpegIdct_x and JpegIdct_y, renaming their clock and reset: PyMTL3
// always names them clk and reset, with no option to rename them.
module jpeg_idct_x (
   input         clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
   input  [15:0] inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i,
   input  [2:0]  inport_idx_i,
   output        outport_valid_o,
   output [31:0] outport_data_o,
   output [5:0]  outport_idx_o
);
   JpegIdct_x core (.clk(clk_i), .reset(rst_i), .*);
endmodule

module jpeg_idct_y (
   input         clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
   input  [31:0] inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i,
   input  [2:0]  inport_idx_i,
   output        outport_valid_o,
   output [31:0] outport_data_o,
   output [5:0]  outport_idx_o
);
   JpegIdct_y core (.clk(clk_i), .reset(rst_i), .*);
endmodule

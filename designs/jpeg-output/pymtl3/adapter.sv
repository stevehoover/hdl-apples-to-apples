// jpeg_output from PyMTL3's JpegOutput, renaming its clock and reset: PyMTL3 always names them clk and reset, with no
// option to rename them. (inport_id_i connects to a packed-struct port.)
module jpeg_output (
   input         clk_i, rst_i, img_start_i, img_end_i,
   input  [15:0] img_width_i, img_height_i,
   input  [1:0]  img_mode_i,
   input         inport_valid_i,
   input  [31:0] inport_data_i,
   input  [5:0]  inport_idx_i,
   input  [31:0] inport_id_i,
   input         outport_accept_i,
   output        inport_accept_o, outport_valid_o,
   output [15:0] outport_width_o, outport_height_o, outport_pixel_x_o, outport_pixel_y_o,
   output [7:0]  outport_pixel_r_o, outport_pixel_g_o, outport_pixel_b_o,
   output        idle_o
);
   JpegOutput_noparam core (.clk(clk_i), .reset(rst_i), .*);
endmodule

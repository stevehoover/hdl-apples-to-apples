// jpeg_core from PyMTL3's JpegCore, renaming its clock and reset: PyMTL3 always names them clk and reset, with no
// option to rename them.
module jpeg_core (
   input         clk_i, rst_i, inport_valid_i,
   input  [31:0] inport_data_i,
   input  [3:0]  inport_strb_i,
   input         inport_last_i, outport_accept_i,
   output        inport_accept_o, outport_valid_o,
   output [15:0] outport_width_o, outport_height_o, outport_pixel_x_o, outport_pixel_y_o,
   output [7:0]  outport_pixel_r_o, outport_pixel_g_o, outport_pixel_b_o,
   output        idle_o
);
   JpegCore_noparam core (.clk(clk_i), .reset(rst_i), .*);
endmodule

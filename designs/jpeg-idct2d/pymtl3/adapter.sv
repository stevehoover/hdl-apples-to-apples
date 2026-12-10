// jpeg_idct from PyMTL3's JpegIdct2d, renaming its clock and reset: PyMTL3 always names them clk and reset, with no
// option to rename them.
module jpeg_idct (
   input         clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
   input  [15:0] inport_data_i,
   input  [5:0]  inport_idx_i,
   input         inport_eob_i,
   input  [31:0] inport_id_i,
   input         outport_accept_i,
   output        inport_accept_o, outport_valid_o,
   output [31:0] outport_data_o,
   output [5:0]  outport_idx_o,
   output [31:0] outport_id_o
);
   JpegIdct2d_noparam core (.clk(clk_i), .reset(rst_i), .*);
endmodule

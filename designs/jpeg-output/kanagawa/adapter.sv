// Only what Kanagawa can't do: name ports (always <method>_<arg>_in and <method>_result_out, a struct first field in
// the LSBs; the clock and reset clk and rst) or call a method every cycle by itself (cycle_valid_in = 1), and its
// reset is followed by a ~20-cycle startup, so rst_i is cycle's argument and rst is tied low (see
// toolchains/kanagawa/README.md).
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
   jpeg_output_kanagawa kanagawa (.clk(clk_i), .rst(1'b0), .cycle_valid_in(1'b1), .cycle_reset_in(rst_i),
      .cycle_img_start_in(img_start_i), .cycle_img_width_in(img_width_i), .cycle_img_height_in(img_height_i),
      .cycle_img_mode_in(img_mode_i), .cycle_inport_valid_in(inport_valid_i), .cycle_inport_data_in(inport_data_i),
      .cycle_inport_idx_in(inport_idx_i), .cycle_inport_id_in(inport_id_i), .cycle_outport_accept_in(outport_accept_i),
      .cycle_result_out({idle_o, outport_pixel_b_o, outport_pixel_g_o, outport_pixel_r_o, outport_pixel_y_o,
                         outport_pixel_x_o, outport_height_o, outport_width_o, outport_valid_o, inport_accept_o}),
      .stall_rate_in(3'b0), .stall_rate_valid_in(1'b0), .rst_and_startup_done_out(), .stall_rate_supported_out());
endmodule

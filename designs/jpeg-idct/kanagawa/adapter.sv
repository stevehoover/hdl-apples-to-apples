// Only what Kanagawa can't do: name ports (always <method>_<arg>_in and <method>_result_out, a struct first field in
// the LSBs, an array element 0 too; the clock and reset clk and rst) or call a method every cycle by itself
// (cycle_valid_in = 1), and its reset is followed by a ~20-cycle startup, so rst_i is cycle's argument and rst is tied
// low (see toolchains/kanagawa/README.md).
module jpeg_idct_x (
   input         clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
   input  [15:0] inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i,
   input  [2:0]  inport_idx_i,
   output        outport_valid_o,
   output [31:0] outport_data_o,
   output [5:0]  outport_idx_o
);
   jpeg_idct_x_kanagawa kanagawa (.clk(clk_i), .rst(1'b0), .cycle_valid_in(1'b1), .cycle_reset_in(rst_i),
      .cycle_img_start_in(img_start_i), .cycle_inport_valid_in(inport_valid_i),
      .cycle_inport_data_in({inport_data3_i, inport_data2_i, inport_data1_i, inport_data0_i}),
      .cycle_inport_idx_in(inport_idx_i), .cycle_result_out({outport_idx_o, outport_data_o, outport_valid_o}),
      .stall_rate_in(3'b0), .stall_rate_valid_in(1'b0), .rst_and_startup_done_out(), .stall_rate_supported_out());
endmodule

module jpeg_idct_y (
   input         clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
   input  [31:0] inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i,
   input  [2:0]  inport_idx_i,
   output        outport_valid_o,
   output [31:0] outport_data_o,
   output [5:0]  outport_idx_o
);
   jpeg_idct_y_kanagawa kanagawa (.clk(clk_i), .rst(1'b0), .cycle_valid_in(1'b1), .cycle_reset_in(rst_i),
      .cycle_img_start_in(img_start_i), .cycle_inport_valid_in(inport_valid_i),
      .cycle_inport_data_in({inport_data3_i, inport_data2_i, inport_data1_i, inport_data0_i}),
      .cycle_inport_idx_in(inport_idx_i), .cycle_result_out({outport_idx_o, outport_data_o, outport_valid_o}),
      .stall_rate_in(3'b0), .stall_rate_valid_in(1'b0), .rst_and_startup_done_out(), .stall_rate_supported_out());
endmodule

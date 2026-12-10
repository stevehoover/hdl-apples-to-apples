// The flow's measurement top for this design (design.toml): both drop-in modules, side by side, so that their
// synthesis, timing and power are measured together. Not part of any implementation.
module jpeg_idct_pair (
   input         clk_i, rst_i,
   input         x_img_start_i, x_img_end_i, x_inport_valid_i,
   input  [15:0] x_inport_data0_i, x_inport_data1_i, x_inport_data2_i, x_inport_data3_i,
   input  [2:0]  x_inport_idx_i,
   output        x_outport_valid_o,
   output [31:0] x_outport_data_o,
   output [5:0]  x_outport_idx_o,
   input         y_img_start_i, y_img_end_i, y_inport_valid_i,
   input  [31:0] y_inport_data0_i, y_inport_data1_i, y_inport_data2_i, y_inport_data3_i,
   input  [2:0]  y_inport_idx_i,
   output        y_outport_valid_o,
   output [31:0] y_outport_data_o,
   output [5:0]  y_outport_idx_o
);
   jpeg_idct_x u_x (.clk_i, .rst_i, .img_start_i(x_img_start_i), .img_end_i(x_img_end_i),
                    .inport_valid_i(x_inport_valid_i), .inport_data0_i(x_inport_data0_i),
                    .inport_data1_i(x_inport_data1_i), .inport_data2_i(x_inport_data2_i),
                    .inport_data3_i(x_inport_data3_i), .inport_idx_i(x_inport_idx_i),
                    .outport_valid_o(x_outport_valid_o), .outport_data_o(x_outport_data_o),
                    .outport_idx_o(x_outport_idx_o));
   jpeg_idct_y u_y (.clk_i, .rst_i, .img_start_i(y_img_start_i), .img_end_i(y_img_end_i),
                    .inport_valid_i(y_inport_valid_i), .inport_data0_i(y_inport_data0_i),
                    .inport_data1_i(y_inport_data1_i), .inport_data2_i(y_inport_data2_i),
                    .inport_data3_i(y_inport_data3_i), .inport_idx_i(y_inport_idx_i),
                    .outport_valid_o(y_outport_valid_o), .outport_data_o(y_outport_data_o),
                    .outport_idx_o(y_outport_idx_o));
endmodule

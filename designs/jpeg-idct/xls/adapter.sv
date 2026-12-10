// Only what XLS can't do: codegen can't name the clock (always clk) or a channel's ports (always _<name>,
// _<name>_vld and _<name>_rdy), so these give the originals' ports to each module's channels (a struct is packed
// first field in the MSBs, an array element 0 in the LSBs). The results have no backpressure: rdy = 1.
module jpeg_idct_x (
   input         clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
   input  [15:0] inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i,
   input  [2:0]  inport_idx_i,
   output        outport_valid_o,
   output [31:0] outport_data_o,
   output [5:0]  outport_idx_o
);
   jpeg_idct_x_xls xls (.clk(clk_i), .rst_i,
      ._coefs({inport_idx_i, inport_data3_i, inport_data2_i, inport_data1_i, inport_data0_i}),
      ._coefs_vld(inport_valid_i), ._coefs_rdy(), ._img_start_vld(img_start_i), ._img_start_rdy(),
      ._results({outport_data_o, outport_idx_o}), ._results_vld(outport_valid_o), ._results_rdy(1'b1));
endmodule

module jpeg_idct_y (
   input         clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
   input  [31:0] inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i,
   input  [2:0]  inport_idx_i,
   output        outport_valid_o,
   output [31:0] outport_data_o,
   output [5:0]  outport_idx_o
);
   jpeg_idct_y_xls xls (.clk(clk_i), .rst_i,
      ._coefs({inport_idx_i, inport_data3_i, inport_data2_i, inport_data1_i, inport_data0_i}),
      ._coefs_vld(inport_valid_i), ._coefs_rdy(), ._img_start_vld(img_start_i), ._img_start_rdy(),
      ._results({outport_data_o, outport_idx_o}), ._results_vld(outport_valid_o), ._results_rdy(1'b1));
endmodule

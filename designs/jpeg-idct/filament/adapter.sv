// The host's two modules, each the Filament top JpegIdct specialized by its bindings file (build.sh names it
// <file>_JpegIdct), with core_jpeg's names for the clock and reset (Filament's are always clk and reset); the other
// ports match by name.
module jpeg_idct_x (
   input         clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
   input  [15:0] inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i,
   input  [2:0]  inport_idx_i,
   output        outport_valid_o,
   output [31:0] outport_data_o,
   output [5:0]  outport_idx_o
);
   jpeg_idct_x_JpegIdct filament (.clk(clk_i), .reset(rst_i), .*);
endmodule

module jpeg_idct_y (
   input         clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
   input  [31:0] inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i,
   input  [2:0]  inport_idx_i,
   output        outport_valid_o,
   output [31:0] outport_data_o,
   output [5:0]  outport_idx_o
);
   jpeg_idct_y_JpegIdct filament (.clk(clk_i), .reset(rst_i), .*);
endmodule

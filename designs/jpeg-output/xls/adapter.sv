// Only what XLS can't do: codegen can't name the clock (always clk) or a channel's ports (always _<name>,
// _<name>_vld and _<name>_rdy), so this gives jpeg_output's ports to the module's two channels (a struct is packed
// first field in the MSBs). Both channels are always valid and ready.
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
   jpeg_output_xls xls (.clk(clk_i), .rst_i,
      ._inputs({img_start_i, img_mode_i, img_width_i, img_height_i, inport_valid_i, inport_data_i, inport_idx_i,
                inport_id_i, outport_accept_i}), ._inputs_vld(1'b1), ._inputs_rdy(),
      ._outputs({inport_accept_o, outport_valid_o, outport_width_o, outport_height_o, outport_pixel_x_o,
                 outport_pixel_y_o, outport_pixel_r_o, outport_pixel_g_o, outport_pixel_b_o, idle_o}),
      ._outputs_vld(), ._outputs_rdy(1'b1));
endmodule

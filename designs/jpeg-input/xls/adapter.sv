// Only what XLS can't do: codegen can't name the clock (always clk) or a channel's ports (always _<name>,
// _<name>_vld and _<name>_rdy), so this gives jpeg_input's ports to the module's two channels (a struct is packed
// first field in the MSBs). Both channels are always valid and ready.
module jpeg_input (
   input         clk_i, rst_i, inport_valid_i,
   input  [31:0] inport_data_i,
   input  [3:0]  inport_strb_i,
   input         inport_last_i, dqt_cfg_accept_i, dht_cfg_accept_i, data_accept_i,
   output        inport_accept_o, img_start_o, img_end_o,
   output [15:0] img_width_o, img_height_o,
   output [1:0]  img_mode_o, img_dqt_table_y_o, img_dqt_table_cb_o, img_dqt_table_cr_o,
   output        dqt_cfg_valid_o,
   output [7:0]  dqt_cfg_data_o,
   output        dqt_cfg_last_o, dht_cfg_valid_o,
   output [7:0]  dht_cfg_data_o,
   output        dht_cfg_last_o, data_valid_o,
   output [7:0]  data_data_o,
   output        data_last_o
);
   jpeg_input_xls xls (.clk(clk_i), .rst_i,
      ._inputs({inport_valid_i, inport_data_i, inport_strb_i, inport_last_i, dqt_cfg_accept_i, dht_cfg_accept_i,
                data_accept_i}), ._inputs_vld(1'b1), ._inputs_rdy(),
      ._outputs({inport_accept_o, img_start_o, img_end_o, img_width_o, img_height_o, img_mode_o, img_dqt_table_y_o,
                 img_dqt_table_cb_o, img_dqt_table_cr_o, dqt_cfg_valid_o, dqt_cfg_data_o, dqt_cfg_last_o,
                 dht_cfg_valid_o, dht_cfg_data_o, dht_cfg_last_o, data_valid_o, data_data_o, data_last_o}),
      ._outputs_vld(), ._outputs_rdy(1'b1));
endmodule

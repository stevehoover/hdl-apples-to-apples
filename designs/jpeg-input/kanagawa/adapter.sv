// Only what Kanagawa can't do: name ports (always <method>_<arg>_in and <method>_result_out, a struct first field in
// the LSBs; the clock and reset clk and rst) or call a method every cycle by itself (cycle_valid_in = 1), and its
// reset is followed by a ~20-cycle startup, so rst_i is cycle's argument and rst is tied low (see
// toolchains/kanagawa/README.md).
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
   jpeg_input_kanagawa kanagawa (.clk(clk_i), .rst(1'b0), .cycle_valid_in(1'b1), .cycle_reset_in(rst_i),
      .cycle_inport_valid_in(inport_valid_i), .cycle_inport_data_in(inport_data_i),
      .cycle_inport_strb_in(inport_strb_i), .cycle_inport_last_in(inport_last_i),
      .cycle_dqt_cfg_accept_in(dqt_cfg_accept_i), .cycle_dht_cfg_accept_in(dht_cfg_accept_i),
      .cycle_data_accept_in(data_accept_i),
      .cycle_result_out({data_last_o, data_data_o, data_valid_o, dht_cfg_last_o, dht_cfg_data_o, dht_cfg_valid_o,
                         dqt_cfg_last_o, dqt_cfg_data_o, dqt_cfg_valid_o, img_dqt_table_cr_o, img_dqt_table_cb_o,
                         img_dqt_table_y_o, img_mode_o, img_height_o, img_width_o, img_end_o, img_start_o,
                         inport_accept_o}),
      .stall_rate_in(3'b0), .stall_rate_valid_in(1'b0), .rst_and_startup_done_out(), .stall_rate_supported_out());
endmodule

// Filament adds clock and reset ports named clk and reset (fixed names) to every component, so this wrapper gives the
// Filament top (JpegInput) core_jpeg's names for them; the other ports match by name.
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
   JpegInput filament (.clk(clk_i), .reset(rst_i), .*);
endmodule

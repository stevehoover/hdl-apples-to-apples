// The host framework for a Silice `main` unit replacing core_jpeg's jpeg_input: the module's pins (its ports but
// the clock and reset) and the module itself, instantiating main.
$$pin.inport_valid_i = 1 pin.inport_data_i = 32 pin.inport_strb_i = 4 pin.inport_last_i = 1
$$pin.dqt_cfg_accept_i = 1 pin.dht_cfg_accept_i = 1 pin.data_accept_i = 1
$$pin.inport_accept_o = 1 pin.img_start_o = 1 pin.img_end_o = 1 pin.img_width_o = 16 pin.img_height_o = 16
$$pin.img_mode_o = 2 pin.img_dqt_table_y_o = 2 pin.img_dqt_table_cb_o = 2 pin.img_dqt_table_cr_o = 2
$$pin.dqt_cfg_valid_o = 1 pin.dqt_cfg_data_o = 8 pin.dqt_cfg_last_o = 1
$$pin.dht_cfg_valid_o = 1 pin.dht_cfg_data_o = 8 pin.dht_cfg_last_o = 1
$$pin.data_valid_o = 1 pin.data_data_o = 8 pin.data_last_o = 1
module %TOP_NAME% (%TOP_SIGNATURE% input clk_i, input rst_i);
%WIRE_DECL%
M_main main (.clock(clk_i), .reset(rst_i), %MAIN_GLUE% .in_run(1'b1), .out_done(), .out_clock());
endmodule

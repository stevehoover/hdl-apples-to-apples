// The host framework for jpeg_core.si's `main` unit, replacing core_jpeg's jpeg_core: the module's pins (its ports
// but the clock and reset) and the module itself, instantiating main.
$$pin.inport_valid_i = 1 pin.inport_data_i = 32 pin.inport_strb_i = 4 pin.inport_last_i = 1 pin.outport_accept_i = 1
$$pin.inport_accept_o = 1 pin.outport_valid_o = 1 pin.outport_width_o = 16 pin.outport_height_o = 16
$$pin.outport_pixel_x_o = 16 pin.outport_pixel_y_o = 16
$$pin.outport_pixel_r_o = 8 pin.outport_pixel_g_o = 8 pin.outport_pixel_b_o = 8 pin.idle_o = 1
module %TOP_NAME% (%TOP_SIGNATURE% input clk_i, input rst_i);
%WIRE_DECL%
M_main main (.clock(clk_i), .reset(rst_i), %MAIN_GLUE% .in_run(1'b1), .out_done(), .out_clock());
endmodule

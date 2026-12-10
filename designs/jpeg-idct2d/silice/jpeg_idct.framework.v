// The host framework for jpeg_idct.si's `main` unit, replacing core_jpeg's jpeg_idct: the module's pins (its ports
// but the clock and reset) and the module itself, instantiating main.
$$pin.img_start_i = 1 pin.img_end_i = 1 pin.inport_valid_i = 1 pin.inport_data_i = 16 pin.inport_idx_i = 6
$$pin.inport_eob_i = 1 pin.inport_id_i = 32 pin.outport_accept_i = 1
$$pin.inport_accept_o = 1 pin.outport_valid_o = 1 pin.outport_data_o = 32 pin.outport_idx_o = 6
$$pin.outport_id_o = 32
module %TOP_NAME% (%TOP_SIGNATURE% input clk_i, input rst_i);
%WIRE_DECL%
M_main main (.clock(clk_i), .reset(rst_i), %MAIN_GLUE% .in_run(1'b1), .out_done(), .out_clock());
endmodule

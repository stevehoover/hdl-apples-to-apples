// The host framework making jpeg_idct.si's `main` core_jpeg's jpeg_idct_y: its parameters, and the module (main's
// ports, the pins declared in jpeg_idct.si, under their own names, plus clk_i and rst_i), instantiating main.
$$INPUT_WIDTH, OUT_SHIFT, TRANSPOSED = 32, 15, 1
module %TOP_NAME% (%TOP_SIGNATURE% input clk_i, input rst_i);
%WIRE_DECL%
M_main main (.clock(clk_i), .reset(rst_i), %MAIN_GLUE% .in_run(1'b1), .out_done(), .out_clock());
endmodule

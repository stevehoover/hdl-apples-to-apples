// The host framework (as for a board) making ring.si's `main` unit the testbench's module: main's ports matching the
// pins declared in ring.si, under their own names, plus clk and reset.
module %TOP_NAME% (%TOP_SIGNATURE% input clk, input reset);
%WIRE_DECL%
M_main main (.clock(clk), .reset(reset), %MAIN_GLUE% .in_run(1'b1), .out_done(), .out_clock());
endmodule

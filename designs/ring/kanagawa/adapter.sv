// Only what Kanagawa can't do: name ports (always <method>_<arg>_in and <method>_result_out, a struct first field in
// the LSBs; the clock and reset clk and rst) or call a method every cycle by itself (tick_valid_in = 1), and its
// reset is followed by a ~20-cycle startup, so the spec's reset is tick's argument and rst is tied low (see
// toolchains/kanagawa/README.md).
module ring_dut (input logic clk, reset, input logic [3:0] in_valid, input logic [7:0] in_dest,
                 input logic [63:0] in_data, output logic [3:0] in_ready, output logic [3:0] out_valid,
                 output logic [63:0] out_data);
   ring ring (.clk, .rst(1'b0), .tick_valid_in(1'b1), .tick_reset_in(reset), .tick_in_valid_in(in_valid),
              .tick_in_dest_in(in_dest), .tick_in_data_in(in_data), .tick_result_out({out_data, out_valid, in_ready}),
              .stall_rate_in(3'b0), .stall_rate_valid_in(1'b0), .rst_and_startup_done_out(),
              .stall_rate_supported_out());
endmodule

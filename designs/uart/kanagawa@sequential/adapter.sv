// Only what Kanagawa can't do: name ports (<method>_<arg>_in, a callback's <name>_<arg>_out with <name>_empty_out and
// <name>_rden_in, a struct first field in the LSBs; the clock and reset clk and rst), call a method every cycle by
// itself (cycle_valid_in = 1), or pop a callback's queue only when it isn't empty (popping an empty one corrupts it).
// rst is tied low (see uart.k): the spec's reset is an argument of cycle and transmit.
module uart_dut (
   input  logic        clk, reset,
   input  logic [15:0] divisor,
   input  logic [3:0]  data_bits,
   input  logic [1:0]  parity,
   input  logic        stop_bits,
   input  logic        tx_valid,
   input  logic [8:0]  tx_data,
   output logic        tx_ready,
   output logic        txd,
   input  logic        rxd,
   output logic        rx_valid,
   output logic [8:0]  rx_data,
   output logic        rx_parity_error, rx_framing_error,
   input  logic        rx_ready,
   output logic        rx_overrun
);
   logic rx_empty, overrun_empty;
   uart uart (.clk, .rst(1'b0),
      .transmit_valid_in(tx_valid), .transmit_data_in(tx_data), .transmit_reset_in(reset), .transmit_rdy_out(tx_ready),
      .cycle_valid_in(1'b1), .cycle_reset_in(reset), .cycle_c_in({stop_bits, parity, data_bits, divisor}),
      .cycle_rxd_in(rxd), .cycle_result_out(txd),
      .received_rden_in(rx_ready && !rx_empty), .received_empty_out(rx_empty),
      .received_frame_out({rx_framing_error, rx_parity_error, rx_data}),
      .overrun_rden_in(!overrun_empty), .overrun_empty_out(overrun_empty),
      .stall_rate_in(3'b0), .stall_rate_valid_in(1'b0), .rst_and_startup_done_out(), .stall_rate_supported_out());
   assign rx_valid = !rx_empty;
   assign rx_overrun = !overrun_empty;
endmodule

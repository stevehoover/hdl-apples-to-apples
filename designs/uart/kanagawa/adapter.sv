// Only what Kanagawa can't do: name ports (always <method>_<arg>_in and <method>_result_out, a struct first field in
// the LSBs, optional<T> = {value, is_valid}; the clock and reset clk and rst) or call a method every cycle by itself
// (cycle_valid_in = 1), and its reset is followed by a ~20-cycle startup, so the spec's reset is cycle's argument and
// rst is tied low (see toolchains/kanagawa/README.md).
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
   uart uart (.clk, .rst(1'b0), .cycle_valid_in(1'b1), .cycle_reset_in(reset),
      .cycle_divisor_in(divisor), .cycle_data_bits_in(data_bits), .cycle_parity_in(parity),
      .cycle_stop_bits_in(stop_bits), .cycle_tx_valid_in(tx_valid), .cycle_tx_data_in(tx_data),
      .cycle_rxd_in(rxd), .cycle_rx_ready_in(rx_ready),
      .cycle_result_out({rx_overrun, rx_framing_error, rx_parity_error, rx_data, rx_valid, txd, tx_ready}),
      .stall_rate_in(3'b0), .stall_rate_valid_in(1'b0), .rst_and_startup_done_out(), .stall_rate_supported_out());
endmodule

// Only what XLS can't do: codegen can't name a channel's ports (always _<name>, _<name>_vld and _<name>_rdy) or
// omit its handshake, so this gives uart_dut's ports to the UART's channels (a struct is packed first field in the
// MSBs). The configuration, rxd and outputs are always valid/ready; tx_ready is the tx channel's rdy, and the
// rx_pop channel's rdy and vld are rx_valid and rx_ready.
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
   uart uart (.clk, .reset,
      ._settings({divisor, data_bits, parity, stop_bits}), ._settings_vld(1'b1), ._settings_rdy(),
      ._tx(tx_data), ._tx_vld(tx_valid), ._tx_rdy(tx_ready),
      ._txd(txd), ._txd_vld(), ._txd_rdy(1'b1),
      ._rxd(rxd), ._rxd_vld(1'b1), ._rxd_rdy(),
      ._rx({rx_data, rx_parity_error, rx_framing_error}), ._rx_vld(), ._rx_rdy(1'b1),
      ._rx_pop_vld(rx_ready), ._rx_pop_rdy(rx_valid),
      ._rx_overrun(rx_overrun), ._rx_overrun_vld(), ._rx_overrun_rdy(1'b1));
endmodule

// Only what Kanagawa can't do: name ports (always <method>_<arg>_in, and <callback>_<arg>_out and <callback>_result_in;
// the clock and reset clk and rst) or call a method every cycle by itself (tick_valid_in = 1), and its reset is
// followed by a ~20-cycle startup, so the spec's reset is tick's argument and rst is tied low (see
// toolchains/kanagawa/README.md).
module riscv_dut (
   input  logic        clk, reset,
   output logic [31:0] imem_addr,
   input  logic [31:0] imem_data,
   output logic [31:0] dmem_addr,
   output logic [3:0]  dmem_wstrb,
   output logic [31:0] dmem_wdata,
   input  logic [31:0] dmem_rdata,
   input  logic        dmem_ready
);
   riscv riscv (.clk, .rst(1'b0), .tick_valid_in(1'b1), .tick_reset_in(reset),
      .imem_valid_out(), .imem_addr_out(imem_addr), .imem_result_in(imem_data),
      .dmem_valid_out(), .dmem_addr_out(dmem_addr), .dmem_wstrb_out(dmem_wstrb), .dmem_wdata_out(dmem_wdata),
      .dmem_result_in({dmem_rdata, dmem_ready}),  // optional<uint32>: is_valid in the LSB
      .stall_rate_in(3'b0), .stall_rate_valid_in(1'b0), .rst_and_startup_done_out(), .stall_rate_supported_out());
endmodule

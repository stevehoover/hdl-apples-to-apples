// Only what XLS can't do: codegen can't name a channel's ports (always _<name>, _<name>_vld and _<name>_rdy) or
// omit its handshake, so this gives riscv_dut's ports to the core's channels (a struct is packed first field in the
// MSBs). The memories always accept, and the instruction memory always responds, so those vld and rdy inputs are 1;
// the data memory's response is valid when dmem_ready is 1.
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
   riscv riscv (.clk, .reset,
      ._imem_addr(imem_addr), ._imem_addr_vld(), ._imem_addr_rdy(1'b1),
      ._imem_data(imem_data), ._imem_data_vld(1'b1), ._imem_data_rdy(),
      ._dmem_req({dmem_addr, dmem_wstrb, dmem_wdata}), ._dmem_req_vld(), ._dmem_req_rdy(1'b1),
      ._dmem_rdata(dmem_rdata), ._dmem_rdata_vld(dmem_ready), ._dmem_rdata_rdy());
endmodule

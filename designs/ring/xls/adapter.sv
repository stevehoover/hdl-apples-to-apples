// Only what XLS can't do: codegen can't name a channel's ports (always _<name>, _<name>_vld and _<name>_rdy;
// a channel array's are _<name>__<i>) or omit its handshake, so this gives ring_dut's ports to the ring's
// channels (a struct is packed first field in the MSBs). The spec's outputs have no backpressure: rdy = 1.
module ring_dut (input logic clk, reset, input logic [3:0] in_valid, input logic [7:0] in_dest,
                 input logic [63:0] in_data, output logic [3:0] in_ready, output logic [3:0] out_valid,
                 output logic [63:0] out_data);
   ring ring (.clk, .reset,
      ._ins__0({in_dest[1:0], in_data[15:0]}), ._ins__0_vld(in_valid[0]), ._ins__0_rdy(in_ready[0]),
      ._ins__1({in_dest[3:2], in_data[31:16]}), ._ins__1_vld(in_valid[1]), ._ins__1_rdy(in_ready[1]),
      ._ins__2({in_dest[5:4], in_data[47:32]}), ._ins__2_vld(in_valid[2]), ._ins__2_rdy(in_ready[2]),
      ._ins__3({in_dest[7:6], in_data[63:48]}), ._ins__3_vld(in_valid[3]), ._ins__3_rdy(in_ready[3]),
      ._outs__0(out_data[15:0]), ._outs__0_vld(out_valid[0]), ._outs__0_rdy(1'b1),
      ._outs__1(out_data[31:16]), ._outs__1_vld(out_valid[1]), ._outs__1_rdy(1'b1),
      ._outs__2(out_data[47:32]), ._outs__2_vld(out_valid[2]), ._outs__2_rdy(1'b1),
      ._outs__3(out_data[63:48]), ._outs__3_vld(out_valid[3]), ._outs__3_rdy(1'b1));
endmodule

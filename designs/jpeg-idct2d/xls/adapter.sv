// Only what XLS can't do: codegen can't name the clock (always clk) or a channel's ports (always _<name>, _<name>_vld
// and _<name>_rdy), so this gives jpeg_idct's ports to the top proc's channels (a struct is packed first field in the
// MSBs): the image start drives one channel per proc, and the end of block two (the input buffer's and the id
// FIFO's). The results have no backpressure: rdy = 1.
module jpeg_idct (
   input         clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
   input  [15:0] inport_data_i,
   input  [5:0]  inport_idx_i,
   input         inport_eob_i,
   input  [31:0] inport_id_i,
   input         outport_accept_i,
   output        inport_accept_o, outport_valid_o,
   output [31:0] outport_data_o,
   output [5:0]  outport_idx_o,
   output [31:0] outport_id_o
);
   jpeg_idct_xls xls (.clk(clk_i), .rst_i,
      ._img_start__0_vld(img_start_i), ._img_start__1_vld(img_start_i), ._img_start__2_vld(img_start_i),
      ._img_start__3_vld(img_start_i), ._img_start__4_vld(img_start_i), ._img_start__0_rdy(), ._img_start__1_rdy(),
      ._img_start__2_rdy(), ._img_start__3_rdy(), ._img_start__4_rdy(),
      ._coefs({inport_data_i, inport_idx_i}), ._coefs_vld(inport_valid_i), ._coefs_rdy(inport_accept_o),
      ._eob_vld(inport_eob_i), ._eob_rdy(), ._ids(inport_id_i), ._ids_vld(inport_eob_i), ._ids_rdy(),
      ._outport_accept_vld(outport_accept_i), ._outport_accept_rdy(),
      ._results({outport_data_o, outport_idx_o, outport_id_o}), ._results_vld(outport_valid_o), ._results_rdy(1'b1));
endmodule

// The channels' FIFO, which codegen instantiates (by default, under this name) for the user to provide: these are
// all depth 0 with bypass, a rendezvous of sender and receiver, so wires.
module xls_fifo_wrapper #(parameter Width = 1, Depth = 0, EnableBypass = 1, RegisterPushOutputs = 0,
                          RegisterPopOutputs = 0) (
   input              clk, rst, push_valid, pop_ready,
   input  [Width-1:0] push_data,
   output             push_ready, pop_valid,
   output [Width-1:0] pop_data
);
   if (Depth != 0 || !EnableBypass || RegisterPushOutputs || RegisterPopOutputs) $error("Only depth-0 bypass FIFOs.");
   assign push_ready = pop_ready;
   assign pop_valid = push_valid;
   assign pop_data = push_data;
endmodule

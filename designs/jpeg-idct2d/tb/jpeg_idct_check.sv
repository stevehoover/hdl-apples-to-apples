// Bound to every jpeg_idct instance (the implementation's, in the host and standalone): runs the original subtree
// (ref_jpeg_idct, jpeg_idct_ref.v) on the same inputs and compares the outputs at each falling edge wherever the host
// reads them (../SPEC.md "Equivalence"): inport_accept_o and outport_valid_o always; outport_data_o, outport_idx_o
// and outport_id_o when outport_valid_o is 1. Mismatches are counted in jpeg_idct2d_tb.errors.
module jpeg_idct_check (
   input        clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
   input [15:0] inport_data_i,
   input [5:0]  inport_idx_i,
   input        inport_eob_i,
   input [31:0] inport_id_i,
   input        outport_accept_i,
   input        inport_accept_o, outport_valid_o,
   input [31:0] outport_data_o,
   input [5:0]  outport_idx_o,
   input [31:0] outport_id_o
);
   wire r_accept, r_valid;
   wire [31:0] r_data, r_id;
   wire [5:0] r_idx;
   ref_jpeg_idct golden (
      .clk_i, .rst_i, .img_start_i, .img_end_i, .inport_valid_i, .inport_data_i, .inport_idx_i, .inport_eob_i,
      .inport_id_i, .outport_accept_i, .inport_accept_o(r_accept), .outport_valid_o(r_valid),
      .outport_data_o(r_data), .outport_idx_o(r_idx), .outport_id_o(r_id));

   task automatic check(string name, logic [31:0] got, logic [31:0] want);
      if (got !== want) begin
         jpeg_idct2d_tb.errors++;
         if (jpeg_idct2d_tb.errors <= 10)
            $display("MISMATCH at %0t in %m: %s is %h, the original's %h", $time, name, got, want);
      end
   endtask

   always @(negedge clk_i) if (!rst_i) begin
      check("inport_accept_o", inport_accept_o, r_accept);
      check("outport_valid_o", outport_valid_o, r_valid);
      if (r_valid) begin
         check("outport_data_o", outport_data_o, r_data);
         check("outport_idx_o", outport_idx_o, r_idx);
         check("outport_id_o", outport_id_o, r_id);
      end
   end
endmodule

bind jpeg_idct jpeg_idct_check u_check (.*);

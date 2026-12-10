// Bound to every jpeg_idct_x and jpeg_idct_y instance (the implementation's, in the host and standalone): runs the
// original (jpeg_idct_x_ref, jpeg_idct_y_ref) on the same inputs and compares the outputs at each falling edge:
// outport_valid_o always, outport_data_o and outport_idx_o when it's 1 (../SPEC.md "Equivalence"). Mismatches are
// counted in jpeg_idct_tb.errors.
module jpeg_idct_check #(parameter int W = 16) (
   input          clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
   input [W-1:0]  inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i,
   input [2:0]    inport_idx_i,
   input          outport_valid_o,
   input [31:0]   outport_data_o,
   input [5:0]    outport_idx_o
);
   wire r_valid; wire [31:0] r_data; wire [5:0] r_idx;
   if (W == 16) begin : x
      jpeg_idct_x_ref golden (.clk_i, .rst_i, .img_start_i, .img_end_i, .inport_valid_i, .inport_data0_i,
                              .inport_data1_i, .inport_data2_i, .inport_data3_i, .inport_idx_i,
                              .outport_valid_o(r_valid), .outport_data_o(r_data), .outport_idx_o(r_idx));
   end else begin : y
      jpeg_idct_y_ref golden (.clk_i, .rst_i, .img_start_i, .img_end_i, .inport_valid_i, .inport_data0_i,
                              .inport_data1_i, .inport_data2_i, .inport_data3_i, .inport_idx_i,
                              .outport_valid_o(r_valid), .outport_data_o(r_data), .outport_idx_o(r_idx));
   end
   always @(negedge clk_i) if (!rst_i)
      if (outport_valid_o !== r_valid || r_valid && {outport_data_o, outport_idx_o} !== {r_data, r_idx}) begin
         jpeg_idct_tb.errors++;
         if (jpeg_idct_tb.errors <= 10)
            $display("MISMATCH at %0t in %m: valid %b data %h idx %0d; the original's %b %h %0d", $time,
                     outport_valid_o, outport_data_o, outport_idx_o, r_valid, r_data, r_idx);
      end
endmodule

bind jpeg_idct_x jpeg_idct_check #(.W(16)) u_check (.*);
bind jpeg_idct_y jpeg_idct_check #(.W(32)) u_check (.*);

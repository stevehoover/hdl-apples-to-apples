// Bound to every jpeg_output instance (the implementation's, in the host and standalone): runs the original
// (ref_jpeg_output, jpeg_output_ref.v) on the same inputs and compares the outputs at each falling edge wherever the
// host reads them (../SPEC.md "Equivalence"): inport_accept_o, outport_valid_o and idle_o always; the pixel outputs
// (width, height, coordinates and color) when outport_valid_o is 1. Mismatches are counted in jpeg_output_tb.errors.
module jpeg_output_check (
   input        clk_i, rst_i, img_start_i, img_end_i,
   input [15:0] img_width_i, img_height_i,
   input [1:0]  img_mode_i,
   input        inport_valid_i,
   input [31:0] inport_data_i,
   input [5:0]  inport_idx_i,
   input [31:0] inport_id_i,
   input        outport_accept_i,
   input        inport_accept_o, outport_valid_o,
   input [15:0] outport_width_o, outport_height_o, outport_pixel_x_o, outport_pixel_y_o,
   input [7:0]  outport_pixel_r_o, outport_pixel_g_o, outport_pixel_b_o,
   input        idle_o
);
   wire        r_accept, r_valid, r_idle;
   wire [15:0] r_width, r_height, r_x, r_y;
   wire [7:0]  r_r, r_g, r_b;
   ref_jpeg_output golden (
      .clk_i, .rst_i, .img_start_i, .img_end_i, .img_width_i, .img_height_i, .img_mode_i, .inport_valid_i,
      .inport_data_i, .inport_idx_i, .inport_id_i, .outport_accept_i,
      .inport_accept_o(r_accept), .outport_valid_o(r_valid), .outport_width_o(r_width), .outport_height_o(r_height),
      .outport_pixel_x_o(r_x), .outport_pixel_y_o(r_y), .outport_pixel_r_o(r_r), .outport_pixel_g_o(r_g),
      .outport_pixel_b_o(r_b), .idle_o(r_idle));

   always @(negedge clk_i) if (!rst_i)
      if ({inport_accept_o, outport_valid_o, idle_o} !== {r_accept, r_valid, r_idle} ||
          r_valid && {outport_width_o, outport_height_o, outport_pixel_x_o, outport_pixel_y_o, outport_pixel_r_o,
                      outport_pixel_g_o, outport_pixel_b_o} !== {r_width, r_height, r_x, r_y, r_r, r_g, r_b}) begin
         jpeg_output_tb.errors++;
         if (jpeg_output_tb.errors <= 10)
            $display("MISMATCH at %0t in %m: accept %b valid %b idle %b pixel %0d,%0d of %0dx%0d = %h%h%h; the original's %b %b %b %0d,%0d of %0dx%0d = %h%h%h",
                     $time, inport_accept_o, outport_valid_o, idle_o, outport_pixel_x_o, outport_pixel_y_o,
                     outport_width_o, outport_height_o, outport_pixel_r_o, outport_pixel_g_o, outport_pixel_b_o,
                     r_accept, r_valid, r_idle, r_x, r_y, r_width, r_height, r_r, r_g, r_b);
      end
endmodule

bind jpeg_output jpeg_output_check u_check (.*);

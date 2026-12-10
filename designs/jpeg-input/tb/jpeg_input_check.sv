// Bound to every jpeg_input instance (the implementation's, in the host and standalone): runs the original
// (jpeg_input_ref) on the same inputs and compares the outputs at each falling edge wherever a consumer reads them
// (../SPEC.md "Equivalence"). Mismatches are counted in jpeg_input_tb.errors.
module jpeg_input_check (
   input        clk_i, rst_i, inport_valid_i,
   input [31:0] inport_data_i,
   input [3:0]  inport_strb_i,
   input        inport_last_i, dqt_cfg_accept_i, dht_cfg_accept_i, data_accept_i,
   input        inport_accept_o, img_start_o, img_end_o,
   input [15:0] img_width_o, img_height_o,
   input [1:0]  img_mode_o, img_dqt_table_y_o, img_dqt_table_cb_o, img_dqt_table_cr_o,
   input        dqt_cfg_valid_o,
   input [7:0]  dqt_cfg_data_o,
   input        dqt_cfg_last_o, dht_cfg_valid_o,
   input [7:0]  dht_cfg_data_o,
   input        dht_cfg_last_o, data_valid_o,
   input [7:0]  data_data_o,
   input        data_last_o
);
   wire        r_inport_accept, r_img_start, r_img_end, r_dqt_valid, r_dqt_last, r_dht_valid, r_dht_last, r_data_valid,
               r_data_last;
   wire [15:0] r_width, r_height;
   wire [1:0]  r_mode, r_y, r_cb, r_cr;
   wire [7:0]  r_dqt_data, r_dht_data, r_data_data;
   jpeg_input_ref golden (
      .clk_i, .rst_i, .inport_valid_i, .inport_data_i, .inport_strb_i, .inport_last_i, .dqt_cfg_accept_i,
      .dht_cfg_accept_i, .data_accept_i,
      .inport_accept_o(r_inport_accept), .img_start_o(r_img_start), .img_end_o(r_img_end), .img_width_o(r_width),
      .img_height_o(r_height), .img_mode_o(r_mode), .img_dqt_table_y_o(r_y), .img_dqt_table_cb_o(r_cb),
      .img_dqt_table_cr_o(r_cr), .dqt_cfg_valid_o(r_dqt_valid), .dqt_cfg_data_o(r_dqt_data),
      .dqt_cfg_last_o(r_dqt_last), .dht_cfg_valid_o(r_dht_valid), .dht_cfg_data_o(r_dht_data),
      .dht_cfg_last_o(r_dht_last), .data_valid_o(r_data_valid), .data_data_o(r_data_data), .data_last_o(r_data_last));

   task automatic check(string name, logic [15:0] got, logic [15:0] want);
      if (got !== want) begin
         jpeg_input_tb.errors++;
         if (jpeg_input_tb.errors <= 10)
            $display("MISMATCH at %0t in %m: %s is %h, the original's %h", $time, name, got, want);
      end
   endtask

   always @(negedge clk_i) if (!rst_i) begin
      // Always read by the host.
      check("img_start_o", img_start_o, r_img_start);
      check("img_end_o", img_end_o, r_img_end);
      check("img_width_o", img_width_o, r_width);
      check("img_height_o", img_height_o, r_height);
      check("img_mode_o", img_mode_o, r_mode);
      check("img_dqt_table_y_o", img_dqt_table_y_o, r_y);
      check("img_dqt_table_cb_o", img_dqt_table_cb_o, r_cb);
      check("img_dqt_table_cr_o", img_dqt_table_cr_o, r_cr);
      check("dqt_cfg_valid_o", dqt_cfg_valid_o, r_dqt_valid);
      check("dht_cfg_valid_o", dht_cfg_valid_o, r_dht_valid);
      check("data_valid_o", data_valid_o, r_data_valid);
      check("data_last_o", data_last_o, r_data_last);
      // Read only with their valid.
      if (inport_valid_i) check("inport_accept_o", inport_accept_o, r_inport_accept);
      if (r_dqt_valid) begin
         check("dqt_cfg_data_o", dqt_cfg_data_o, r_dqt_data);
         check("dqt_cfg_last_o", dqt_cfg_last_o, r_dqt_last);
      end
      if (r_dht_valid) begin
         check("dht_cfg_data_o", dht_cfg_data_o, r_dht_data);
         check("dht_cfg_last_o", dht_cfg_last_o, r_dht_last);
      end
      if (r_data_valid) check("data_data_o", data_data_o, r_data_data);
   end
endmodule

bind jpeg_input jpeg_input_check u_check (.*);

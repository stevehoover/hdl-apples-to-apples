// core_jpeg's jpeg_core (../SPEC.md) in SystemVerilog: the whole baseline JPEG decoder, JPEG file bytes in and RGB
// pixels with their coordinates out, as a pipeline of the original's modules:
//
//   jpeg_input      markers and segments: DQT bodies to jpeg_dqt, the frame header's fields to the stages, scan bytes
//   jpeg_bitbuffer  the scan's next 32 bits, from any bit position
//   jpeg_mcu_proc   Huffman decoding of each block's coefficients (with jpeg_dht, the standard tables generated from
//                   T.81 Annex K, and jpeg_mcu_id, each block's kind and position)
//   jpeg_dqt        dequantization, and zig-zag order to row-major
//   jpeg_idct       the 2-D IDCT (block buffers and idct_1d, for rows and for columns)
//   jpeg_output     YCbCr to RGB (4:2:0 chroma upsampled) and the pixel output
//
// Flow control: the bit buffer holds back scan bytes when full; a block's decoding starts only when the IDCT can
// take it; the output stage holds back IDCT blocks when its buffers are full. Reused as a team reuses its own
// modules, with only code-tier markers changed (each file's header says): jpeg_input (jpeg-input), jpeg_idct and
// idct_1d (jpeg-idct2d, jpeg-idct) and jpeg_output (jpeg-output). The entropy decoding is new. Throughout, reset (and
// an image start) clears only control state, and the RAMs are synchronous-read arrays with the original's timing.
// The original's writable Huffman tables (SUPPORT_WRITABLE_DHT) aren't implemented: the host uses the standard ones,
// and DHT segments are accepted and ignored, as there. jpeg_core only connects the stages: its core is stitching.

// BEGIN-COMPONENT
module jpeg_core (
   input  logic        clk_i, rst_i,
   input  logic        inport_valid_i,      // JPEG file bytes, four per word (AXI-Stream).
   input  logic [31:0] inport_data_i,
   input  logic [3:0]  inport_strb_i,
   input  logic        inport_last_i,
   input  logic        outport_accept_i,
   output logic        inport_accept_o,
   output logic        outport_valid_o,     // A pixel.
   output logic [15:0] outport_width_o, outport_height_o, outport_pixel_x_o, outport_pixel_y_o,
   output logic [7:0]  outport_pixel_r_o, outport_pixel_g_o, outport_pixel_b_o,
   output logic        idle_o
);
   // BEGIN-CORE
   // BEGIN-STITCH
   logic        img_start, img_end;
   logic [15:0] img_width, img_height;
   logic [1:0]  img_mode, dqt_table_y, dqt_table_cb, dqt_table_cr;
   logic        dqt_cfg_valid, dqt_cfg_last, scan_valid, scan_accept, scan_last;
   logic [7:0]  dqt_cfg_data, scan_data;
   jpeg_input u_input (
      .clk_i, .rst_i, .inport_valid_i, .inport_data_i, .inport_strb_i, .inport_last_i, .dqt_cfg_accept_i(1'b1),
      .dht_cfg_accept_i(1'b1), .data_accept_i(scan_accept), .inport_accept_o, .img_start_o(img_start),
      .img_end_o(img_end), .img_width_o(img_width), .img_height_o(img_height), .img_mode_o(img_mode),
      .img_dqt_table_y_o(dqt_table_y), .img_dqt_table_cb_o(dqt_table_cb), .img_dqt_table_cr_o(dqt_table_cr),
      .dqt_cfg_valid_o(dqt_cfg_valid), .dqt_cfg_data_o(dqt_cfg_data), .dqt_cfg_last_o(dqt_cfg_last),
      .dht_cfg_valid_o(), .dht_cfg_data_o(), .dht_cfg_last_o(), .data_valid_o(scan_valid), .data_data_o(scan_data),
      .data_last_o(scan_last));

   logic        bits_valid;
   logic [31:0] bits;
   logic [5:0]  bits_pop;
   jpeg_bitbuffer u_bitbuffer (
      .clk_i, .rst_i, .img_start_i(img_start), .inport_valid_i(scan_valid), .inport_data_i(scan_data),
      .inport_last_i(scan_last), .outport_pop_i(bits_pop), .inport_accept_o(scan_accept), .outport_valid_o(bits_valid),
      .outport_data_o(bits));

   logic        lookup_req, lookup_valid;
   logic [1:0]  lookup_table;
   logic [15:0] lookup_input;
   logic [4:0]  lookup_width;
   logic [7:0]  lookup_value;
   jpeg_dht u_dht (
      .clk_i, .rst_i, .lookup_req_i(lookup_req), .lookup_table_i(lookup_table), .lookup_input_i(lookup_input),
      .lookup_valid_o(lookup_valid), .lookup_width_o(lookup_width), .lookup_value_o(lookup_value));

   logic        coeff_valid, coeff_eob, blk_space;
   logic [15:0] coeff_data;
   logic [5:0]  coeff_idx;
   logic [31:0] coeff_id;
   jpeg_mcu_proc u_mcu_proc (
      .clk_i, .rst_i, .img_start_i(img_start), .img_end_i(img_end), .img_width_i(img_width), .img_mode_i(img_mode),
      .inport_valid_i(bits_valid), .inport_data_i(bits), .lookup_valid_i(lookup_valid),
      .lookup_width_i(lookup_width), .lookup_value_i(lookup_value), .outport_blk_space_i(blk_space),
      .inport_pop_o(bits_pop), .lookup_req_o(lookup_req), .lookup_table_o(lookup_table),
      .lookup_input_o(lookup_input), .outport_valid_o(coeff_valid), .outport_data_o(coeff_data),
      .outport_idx_o(coeff_idx), .outport_id_o(coeff_id), .outport_eob_o(coeff_eob));

   logic        dq_valid, dq_eob, idct_accept;
   logic [15:0] dq_data;
   logic [5:0]  dq_idx;
   logic [31:0] dq_id;
   jpeg_dqt u_dqt (
      .clk_i, .rst_i, .img_start_i(img_start), .img_dqt_table_y_i(dqt_table_y), .img_dqt_table_cb_i(dqt_table_cb),
      .img_dqt_table_cr_i(dqt_table_cr), .cfg_valid_i(dqt_cfg_valid), .cfg_data_i(dqt_cfg_data),
      .cfg_last_i(dqt_cfg_last), .inport_valid_i(coeff_valid), .inport_data_i(coeff_data), .inport_idx_i(coeff_idx),
      .inport_id_i(coeff_id), .inport_eob_i(coeff_eob), .outport_accept_i(idct_accept),
      .inport_blk_space_o(blk_space), .outport_valid_o(dq_valid), .outport_data_o(dq_data), .outport_idx_o(dq_idx),
      .outport_id_o(dq_id), .outport_eob_o(dq_eob));

   logic        sample_valid, output_accept;
   logic [31:0] sample_data, sample_id;
   logic [5:0]  sample_idx;
   jpeg_idct u_idct (
      .clk_i, .rst_i, .img_start_i(img_start), .img_end_i(img_end), .inport_valid_i(dq_valid), .inport_data_i(dq_data),
      .inport_idx_i(dq_idx), .inport_eob_i(dq_eob), .inport_id_i(dq_id), .outport_accept_i(output_accept),
      .inport_accept_o(idct_accept), .outport_valid_o(sample_valid), .outport_data_o(sample_data),
      .outport_idx_o(sample_idx), .outport_id_o(sample_id));

   jpeg_output u_output (
      .clk_i, .rst_i, .img_start_i(img_start), .img_end_i(img_end), .img_width_i(img_width),
      .img_height_i(img_height), .img_mode_i(img_mode), .inport_valid_i(sample_valid), .inport_data_i(sample_data),
      .inport_idx_i(sample_idx), .inport_id_i(sample_id), .outport_accept_i, .inport_accept_o(output_accept),
      .outport_valid_o, .outport_width_o, .outport_height_o, .outport_pixel_x_o, .outport_pixel_y_o,
      .outport_pixel_r_o, .outport_pixel_g_o, .outport_pixel_b_o, .idle_o);
   // END-STITCH
   // END-CORE
endmodule
// END-COMPONENT

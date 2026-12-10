// core_jpeg's jpeg_mcu_proc: Huffman decoding of the scan, block by block, from the bit buffer. A block starts when
// the dequantizer has space for it; then for each code: fetch (the bit buffer's next 32 bits), look the code up in its
// table (jpeg_dht, a cycle), and output its coefficient, popping the code and the coefficient's bits. The first code
// is the DC difference from the component's previous DC; the rest are AC coefficients after runs of zeros, to the end
// of the block. jpeg_mcu_id gives each block's id; after the image's last block, end-of-image blocks follow.

// BEGIN-COMPONENT
// BEGIN-CORE
// BEGIN-STITCH
module jpeg_mcu_proc (
   input  logic        clk_i, rst_i,
   input  logic        img_start_i, img_end_i,
   input  logic [15:0] img_width_i,
   input  logic [1:0]  img_mode_i,
   input  logic        inport_valid_i,       // The bit buffer's next 32 bits.
   input  logic [31:0] inport_data_i,
   input  logic        lookup_valid_i,
   input  logic [4:0]  lookup_width_i,
   input  logic [7:0]  lookup_value_i,
   input  logic        outport_blk_space_i,
   output logic [5:0]  inport_pop_o,         // Bits consumed.
   output logic        lookup_req_o,
   output logic [1:0]  lookup_table_o,       // {chrominance, AC}.
   output logic [15:0] lookup_input_o,
   output logic        outport_valid_o,      // A coefficient,
   output logic [15:0] outport_data_o,
   output logic [5:0]  outport_idx_o,        // at its position in zig-zag order,
   output logic [31:0] outport_id_o,         // of this block.
   output logic        outport_eob_o         // The block ends.
);
   // END-STITCH
   typedef enum logic [2:0] {IDLE, FETCH, LOOKUP, OUTPUT, END_BLOCK, END_IMAGE} state_t;
   state_t state;
   logic   start, first;  // A block starts; its first code (the DC's) is next.
   logic [6:0] coeff_idx; // The next coefficient's (64 at the block's end; at most 79).

   // BEGIN-STITCH
   logic end_of_image;
   jpeg_mcu_id u_id (
      .clk_i, .rst_i, .img_start_i, .img_end_i, .img_width_i, .img_mode_i, .start_of_block_i(start),
      .end_of_block_i(state == END_BLOCK), .block_id_o(outport_id_o), .end_of_image_o(end_of_image));
   // END-STITCH
   wire [1:0] kind = outport_id_o[31:30];  // Y, Cb, Cr or end of image.

   // The sequence: a block's codes, or after the image's last block, end-of-image blocks (until the image ends).
   assign start = state == IDLE && outport_blk_space_i && (end_of_image || inport_valid_i);
   always_ff @(posedge clk_i)
      if (rst_i || img_start_i) state <= IDLE;
      else
         unique case (state)
            IDLE:      if (start) state <= end_of_image ? END_IMAGE : FETCH;
            FETCH:     if (coeff_idx >= 63) state <= END_BLOCK;
                       else if (inport_valid_i) state <= LOOKUP;
            LOOKUP:    if (lookup_valid_i) state <= OUTPUT;
            OUTPUT:    state <= FETCH;
            END_BLOCK: state <= IDLE;
            END_IMAGE: if (!img_end_i) state <= IDLE;
            default: ;
         endcase
   always_ff @(posedge clk_i)
      if (rst_i || state == IDLE) first <= 1;
      else if (state == OUTPUT) first <= 0;

   // The lookup: the code's length and symbol (run of zeros [7:4], coefficient size in bits [3:0]), and the 16 bits
   // after the code.
   logic [4:0]  width;
   logic [7:0]  symbol;
   logic [15:0] rest;
   always_ff @(posedge clk_i)
      if (state == LOOKUP && lookup_valid_i) begin
         width <= lookup_width_i;
         symbol <= lookup_value_i;
         rest <= 16'(inport_data_i >> (16 - lookup_width_i));
      end
   wire [3:0] size = symbol[3:0];
   assign lookup_req_o = state == FETCH && inport_valid_i;
   assign lookup_table_o = {kind != 0, !first};
   assign lookup_input_o = inport_data_i[31:16];
   assign inport_pop_o = state == OUTPUT ? 6'(width + size) : 6'd0;

   // The coefficient: its size's bits, sign-extended as T.81 F.2.2.1's EXTEND does (a leading 0 is negative); a DC
   // coefficient's added to its component's previous DC (reset at each image's start).
   function automatic logic [15:0] extend(logic [15:0] v, logic [3:0] n);
      return n != 0 && !v[4'(n - 1)] ? v - (16'd1 << n) + 1 : v;
   endfunction
   logic [15:0] coeff, dc, dc_pred [3];
   wire  [15:0] value = extend(rest >> (16 - size), size) + (coeff_idx == 0 ? dc_pred[kind] : 16'd0);
   always_ff @(posedge clk_i) begin
      if (state == OUTPUT) coeff <= value;
      if (state == OUTPUT && coeff_idx == 0) dc <= value;
      if (img_start_i) dc_pred <= '{default: 0};
      else if (state == END_BLOCK) dc_pred[kind] <= dc;
   end

   // The coefficient index: a step per code after the DC's, plus an AC code's run of zeros (ZRL, F0: 15 and its own
   // step), or to 64 at an end of block (EOB, 00).
   always_ff @(posedge clk_i)
      if (rst_i || img_start_i || state == END_BLOCK) coeff_idx <= 0;
      else if (state == FETCH && !first && inport_valid_i) coeff_idx <= coeff_idx + 1;
      else if (state == OUTPUT && coeff_idx != 0) coeff_idx <= symbol == 8'h00 ? 7'd64 : coeff_idx + symbol[7:4];

   // Output, the cycle after OUTPUT (an EOB code's: not valid), or each cycle of an end-of-image block.
   logic push;
   always_ff @(posedge clk_i) push <= rst_i ? 1'b0 : state == OUTPUT || state == END_IMAGE;
   assign outport_valid_o = push && coeff_idx < 64;
   assign outport_data_o = coeff;
   assign outport_idx_o = coeff_idx[5:0];
   assign outport_eob_o = state == END_BLOCK || state == END_IMAGE && push;
   // END-CORE
endmodule
// END-COMPONENT

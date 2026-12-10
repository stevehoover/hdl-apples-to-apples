// core_jpeg's jpeg_dqt: the quantization tables (DQT segments' bodies, written into a 4 x 64-byte RAM) and a
// two-stage pipeline that dequantizes each coefficient (times its table's entry, read from the RAM in the first
// stage) and moves it from zig-zag order to its row-major position in the block.

// BEGIN-COMPONENT
// BEGIN-CORE
// BEGIN-STITCH
module jpeg_dqt (
   input  logic        clk_i, rst_i,
   input  logic        img_start_i,          // Drops the coefficients in flight.
   input  logic [1:0]  img_dqt_table_y_i, img_dqt_table_cb_i, img_dqt_table_cr_i,
   input  logic        cfg_valid_i,          // A DQT segment's body: per table, its number then 64 entries.
   input  logic [7:0]  cfg_data_i,
   input  logic        cfg_last_i,
   input  logic        inport_valid_i,       // A coefficient.
   input  logic [15:0] inport_data_i,
   input  logic [5:0]  inport_idx_i,         // Its position in zig-zag order.
   input  logic [31:0] inport_id_i,          // Its block's id (kind in [31:30]).
   input  logic        inport_eob_i,         // The block ends (with or without a coefficient).
   input  logic        outport_accept_i,     // The IDCT can take a block.
   output logic        inport_blk_space_o,   // A block may start: the IDCT can take it and no block end is in flight.
   output logic        outport_valid_o,
   output logic [15:0] outport_data_o,
   output logic [5:0]  outport_idx_o,        // Row-major.
   output logic [31:0] outport_id_o,
   output logic        outport_eob_o
);
   // END-STITCH
   // Zig-zag order (T.81 Figure 5): the k-th coefficient's row-major position is ZIGZAG[k]. The scan runs along the
   // anti-diagonals (row + column = d), down-left on odd ones and up-right on even ones.
   function automatic logic [0:63][5:0] zigzag();
      int k = 0;
      for (int d = 0; d < 15; d++)
         for (int i = 0; i < 8; i++)
            if (d - i inside {[0:7]}) zigzag[k++] = d % 2 == 1 ? 6'(i * 8 + d - i) : 6'((d - i) * 8 + i);
   endfunction
   localparam logic [0:63][5:0] ZIGZAG = zigzag();

   // The tables: a segment's bytes are numbered from its first table's number (0xFF), as the original does, so that a
   // second table in the same segment overwrites the first's.
   logic [7:0] dqt [256];
   logic [7:0] cfg_idx;
   logic [1:0] cfg_table;
   wire cfg_write = cfg_valid_i && cfg_idx != 8'hFF;
   always_ff @(posedge clk_i) begin
      if (rst_i) cfg_idx <= 8'hFF;
      else if (cfg_valid_i) cfg_idx <= cfg_last_i ? 8'hFF : cfg_idx + 1;
      if (cfg_valid_i && cfg_idx == 8'hFF) cfg_table <= cfg_data_i[1:0];
      if (cfg_write) dqt[{cfg_table, cfg_idx[5:0]}] <= cfg_data_i;
   end

   // Stage 1: the coefficient, and its table's entry (by its block's kind: Y, Cb or Cr; end-of-image blocks use table
   // 0) read from the RAM.
   wire [1:0] kind = inport_id_i[31:30];
   wire [1:0] table_sel = kind == 0 ? img_dqt_table_y_i : kind == 1 ? img_dqt_table_cb_i :
                          kind == 2 ? img_dqt_table_cr_i : 2'd0;
   logic        valid1;
   logic [15:0] data1;
   logic [5:0]  idx1;
   logic [31:0] id1;
   logic [7:0]  entry1;
   logic [1:0]  eob;  // Per stage.
   always_ff @(posedge clk_i) begin
      if (rst_i) begin
         valid1 <= 0;
         outport_valid_o <= 0;
         eob <= 0;
      end else begin
         valid1 <= inport_valid_i && !img_start_i;
         outport_valid_o <= valid1 && !img_start_i;
         eob <= {eob[0], inport_eob_i};
      end
      if (inport_valid_i) begin
         data1 <= inport_data_i;
         idx1 <= inport_idx_i;
         id1 <= inport_id_i;
         entry1 <= dqt[{table_sel, inport_idx_i}];
      end
      // Stage 2: the dequantized coefficient at its position.
      if (valid1) begin
         outport_data_o <= data1 * entry1;
         outport_idx_o <= ZIGZAG[idx1];
         outport_id_o <= id1;
      end
   end
   assign outport_eob_o = eob[1];
   assign inport_blk_space_o = outport_accept_i && eob == 0;
   // END-CORE
endmodule
// END-COMPONENT

// core_jpeg's 2-D IDCT, jpeg_idct (../../jpeg-idct2d/SPEC.md), in SystemVerilog. Dequantized coefficients arrive one at
// a time, by position in their 8x8 block, and each block's 64 results leave in column-major order with the block's id:
//
//   coefficients -> block_buffer (4 blocks)  -> idct_1d (rows)    -> block_buffer (2 blocks, read by column)
//                -> idct_1d (columns)        -> results, with the block's id from a FIFO of eight
//
// One parameterized block_buffer serves as both the input buffer and the transpose buffer, as the original's two
// near-identical modules (jpeg_idct_ram, jpeg_idct_transpose) do: four banks of synchronous-read memory, so that a
// cycle reads four values of a row (or column) in the order idct_1d takes them. idct_1d is the jpeg-idct design's
// (idct_1d.sv), instantiated for rows and for columns. The id FIFO is inline: a few lines. Reset (and an image
// start) clears only control state: valids, pointers, states and the input buffer's written-coefficient bits.
// The jpeg-idct2d design's (../../jpeg-idct2d/systemverilog/), copied as a team reuses its own modules: only the
// code-tier markers differ, as it's a sub-block of jpeg_core here (its interface is stitching: METRICS.md).

// BEGIN-COMPONENT
// BEGIN-CORE
// BEGIN-STITCH
module jpeg_idct (
   input  logic clk_i, rst_i,
   input  logic img_start_i,         // Empties the IDCT (held for an image's header).
   input  logic img_end_i,           // (Unused, as in the original.)
   input  logic inport_valid_i,      // A coefficient, written only if inport_accept_o.
   input  logic [15:0] inport_data_i,
   input  logic [5:0] inport_idx_i,  // Its position in the block, row-major.
   input  logic inport_eob_i,        // Ends the block (with or without a coefficient), if inport_accept_o.
   input  logic [31:0] inport_id_i,  // The block's id, taken at its end.
   input  logic outport_accept_i,    // The consumer has space for a block: checked before each block's read-out.
   output logic inport_accept_o,
   output logic outport_valid_o,
   output logic [31:0] outport_data_o,
   output logic [5:0] outport_idx_o, // Of the result, row-major (results leave column by column).
   output logic [31:0] outport_id_o
);
   // END-STITCH
   // The pipeline: coefficients to rows to columns.
   // BEGIN-STITCH
   logic row_valid, x_valid, col_valid;
   logic signed [15:0] row_data [4];
   logic signed [31:0] col_data [4];
   logic [31:0] x_data;
   logic [2:0] row_idx, col_idx;
   logic [5:0] x_idx;
   block_buffer #(.W(16), .BLOCKS(4), .SPARSE(1)) u_blocks (
      .clk_i, .rst_i, .flush_i(img_start_i), .in_valid_i(inport_valid_i), .in_data_i(inport_data_i),
      .in_idx_i(inport_idx_i), .in_last_i(inport_eob_i), .in_accept_o(inport_accept_o),
      .out_ready_i(outport_accept_i), .out_valid_o(row_valid), .out_data_o(row_data), .out_idx_o(row_idx));
   idct_1d #(.INPUT_WIDTH(16), .OUT_SHIFT(11)) u_rows (
      .clk_i, .rst_i, .img_start_i, .inport_valid_i(row_valid), .inport_data_i(row_data), .inport_idx_i(row_idx),
      .outport_valid_o(x_valid), .outport_data_o(x_data), .outport_idx_o(x_idx));
   block_buffer #(.W(32), .BLOCKS(2), .TRANSPOSE(1)) u_transpose (  // (Never full: it drains as fast as it fills.)
      .clk_i, .rst_i, .flush_i(img_start_i), .in_valid_i(x_valid), .in_data_i(x_data), .in_idx_i(x_idx),
      .in_last_i(x_valid && x_idx == 63), .in_accept_o(), .out_ready_i(1'b1), .out_valid_o(col_valid),
      .out_data_o(col_data), .out_idx_o(col_idx));
   idct_1d #(.INPUT_WIDTH(32), .OUT_SHIFT(15), .TRANSPOSE(1)) u_cols (
      .clk_i, .rst_i, .img_start_i, .inport_valid_i(col_valid), .inport_data_i(col_data), .inport_idx_i(col_idx),
      .outport_valid_o, .outport_data_o, .outport_idx_o);
   // END-STITCH

   // Block ids, from each block's end of input to its last result: a FIFO of eight (pointers with a wrap bit). Ends
   // of blocks the input buffer doesn't accept are pushed too, as in the original; when it's empty, its output is
   // whatever its read pointer addresses.
   // BEGIN-LIBRARY
   logic [31:0] ids [8];
   logic [3:0] id_wr, id_rd;
   wire ids_full = id_wr == (id_rd ^ 4'b1000), ids_empty = id_wr == id_rd;
   always_ff @(posedge clk_i)
      if (rst_i || img_start_i) begin
         id_wr <= 0;
         id_rd <= 0;
      end else begin
         if (inport_eob_i && !ids_full) begin
            ids[id_wr[2:0]] <= inport_id_i;
            id_wr <= id_wr + 1;
         end
         if (outport_valid_o && outport_idx_o == 63 && !ids_empty) id_rd <= id_rd + 1;
      end
   assign outport_id_o = ids[id_rd[2:0]];
   // END-LIBRARY
   // END-CORE
endmodule

// Blocks of 64 values, written one at a time by row-major position and read four per cycle, a row (or with
// TRANSPOSE, a column) every eight cycles, in the order idct_1d takes them (out_idx_o 0-7): even-numbered values of
// the row at indexes 0, 2, 5 and 7, odd-numbered at 1, 3, 4 and 6. BLOCKS blocks (a power of 2) are written and read
// in turn: a block is complete at in_last_i, and its read-out (two cycles after it's complete and out_ready_i, then
// 64 cycles) frees it. With SPARSE, values not written since the block was last read out read as 0.
// BEGIN-CORE
// BEGIN-STITCH
module block_buffer #(parameter int W = 16, parameter int BLOCKS = 4, parameter bit TRANSPOSE = 0,
                      parameter bit SPARSE = 0) (
   input  logic clk_i, rst_i,
   input  logic flush_i,
   input  logic in_valid_i,                    // A value, written only if in_accept_o.
   input  logic signed [W-1:0] in_data_i,
   input  logic [5:0] in_idx_i,
   input  logic in_last_i,                     // Completes the block being written, if in_accept_o.
   output logic in_accept_o,                   // The block being written isn't complete.
   input  logic out_ready_i,
   output logic out_valid_o,
   output logic signed [W-1:0] out_data_o [4],
   output logic [2:0] out_idx_o
);
   // END-STITCH
   localparam int B = $clog2(BLOCKS);

   // Bank k holds values 2k and 2k+1 of each row (TRANSPOSE: of each column), so that a cycle reads one from each.
   // A value's address in its bank: its block, then its row (column) and which of the pair it is.
   function automatic logic [1:0] bank(logic [5:0] idx); return TRANSPOSE ? idx[5:4] : idx[2:1]; endfunction
   function automatic logic [3:0] offset(logic [5:0] idx); return TRANSPOSE ? idx[3:0] : {idx[5:3], idx[0]}; endfunction
   // The value bank k outputs at read-out position pos (row or column pos[5:3], index pos[2:0]).
   function automatic logic [5:0] value(logic [5:0] pos, logic [1:0] k);
      logic odd = pos[0] ^ pos[2];
      return TRANSPOSE ? {k, odd, pos[5:3]} : {pos[5:3], k, odd};
   endfunction

   // Blocks complete and not yet read out, and the blocks being written and read.
   typedef enum logic [1:0] {IDLE, SETUP, ACTIVE} state_t;
   state_t state;
   logic [BLOCKS-1:0] complete;
   logic [B-1:0] wr_blk, rd_blk;
   logic [5:0] rd_pos;
   wire wr = in_valid_i && in_accept_o;
   wire rd_done = state == ACTIVE && rd_pos == 63;
   assign in_accept_o = !complete[wr_blk];
   always_ff @(posedge clk_i)
      if (rst_i || flush_i) begin
         state <= IDLE;
         complete <= 0;
         wr_blk <= 0;
         rd_blk <= 0;
         rd_pos <= 0;
      end else begin
         if (in_last_i && in_accept_o) begin
            complete[wr_blk] <= 1;
            wr_blk <= wr_blk + 1;
         end
         if (rd_done) begin
            complete[rd_blk] <= 0;
            rd_blk <= rd_blk + 1;
         end
         case (state)
            IDLE: if (complete[rd_blk] && out_ready_i) state <= SETUP;
            SETUP: state <= ACTIVE;
            ACTIVE: begin
               rd_pos <= rd_pos + 1;
               if (rd_pos == 63) state <= IDLE;
            end
            default: ;
         endcase
      end
   assign out_valid_o = state == ACTIVE;
   assign out_idx_o = rd_pos[2:0];

   // The banks, read (while reading a block) a cycle ahead: in SETUP the first position, then each next one.
   logic signed [W-1:0] mem [4][BLOCKS * 16], rd_data [4];
   wire [5:0] rd_next = rd_pos + (state == ACTIVE);
   wire [B+3:0] rd_addr = {rd_blk, offset(value(rd_next, 0))};
   always_ff @(posedge clk_i) begin
      if (wr) mem[bank(in_idx_i)][{wr_blk, offset(in_idx_i)}] <= in_data_i;
      if (state != IDLE) rd_data <= '{mem[0][rd_addr], mem[1][rd_addr], mem[2][rd_addr], mem[3][rd_addr]};
   end

   if (SPARSE) begin : sparse
      // Which values each block has had written since its last read-out, read alongside the banks.
      logic [BLOCKS-1:0][63:0] written;
      logic [3:0] rd_written;
      always_ff @(posedge clk_i)
         if (rst_i || flush_i) written <= 0;
         else begin
            if (rd_done) written[rd_blk] <= 0;
            if (wr) written[wr_blk][in_idx_i] <= 1;
         end
      always_ff @(posedge clk_i)
         if (state != IDLE) foreach (rd_written[k]) rd_written[k] <= written[rd_blk][value(rd_next, 2'(k))];
      always_comb foreach (out_data_o[k]) out_data_o[k] = rd_written[k] ? rd_data[k] : 0;
   end else begin : dense
      assign out_data_o = rd_data;
   end
   // END-CORE
endmodule
// END-COMPONENT

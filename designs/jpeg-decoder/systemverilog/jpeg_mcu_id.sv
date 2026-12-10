// core_jpeg's jpeg_mcu_id: the kind (Y, Cb, Cr) and position of each block, in the scan's order of blocks within
// MCUs (monochrome: Y; 4:4:4: Y Cb Cr; 4:2:0: four Y blocks, a 2x2 square, then Cb and Cr), and the end of the image:
// the block after the last row's last MCU, for which it reports an end-of-image (EOI) block.

// BEGIN-COMPONENT
// BEGIN-CORE
// BEGIN-STITCH
module jpeg_mcu_id (
   input  logic        clk_i, rst_i,
   input  logic        img_start_i, img_end_i,
   input  logic [15:0] img_width_i,
   input  logic [1:0]  img_mode_i,
   input  logic        start_of_block_i, end_of_block_i,
   output logic [31:0] block_id_o,      // {kind, row [13:0], column [15:0]} (in blocks).
   output logic        end_of_image_o
);
   // END-STITCH
   typedef enum logic [1:0] {MONOCHROME, YCBCR_444, YCBCR_420, UNSUPPORTED} mode_t;
   typedef enum logic [1:0] {Y, CB, CR, EOI} kind_t;

   // The block's kind, and in 4:2:0 its index in the MCU (0-3: Y, 4: Cb, 5: Cr).
   kind_t      kind;
   logic [2:0] mcu_idx;
   always_ff @(posedge clk_i)
      if (rst_i || img_start_i) begin
         kind <= Y;
         mcu_idx <= 0;
      end else if (start_of_block_i && end_of_image_o) begin
         kind <= EOI;
         mcu_idx <= 0;
      end else if (img_mode_i == MONOCHROME) kind <= Y;
      else if (img_mode_i == YCBCR_444 && end_of_block_i) kind <= kind == CR ? Y : kind_t'(kind + 1);
      else if (img_mode_i == YCBCR_420 && end_of_block_i) begin
         mcu_idx <= mcu_idx == 5 ? 3'd0 : mcu_idx + 1;
         kind <= mcu_idx == 3 ? CB : mcu_idx == 4 ? CR : Y;
      end

   // The block's position. Monochrome and 4:4:4 step a block at a time (at the end of an MCU's last block); 4:2:0
   // places each Y block in its MCU's 2x2 square as it starts, from y_count (the Y blocks started in the MCU row, four
   // per MCU) and mcu_row (the MCU row's top block row). The image ends at the end of the last block row (in 4:2:0,
   // as the last MCU's Cr block starts).
   logic [15:0] block_x, block_y, y_count, mcu_row;
   wire  [15:0] blocks_x = (img_width_i + 16'd7) >> 3;  // Blocks across.
   wire  [15:0] next_x = block_x + 1, y_next = y_count + 1;
   wire         row_end = next_x == blocks_x, mcu_row_end = y_next == 2 * blocks_x;
   always_ff @(posedge clk_i)
      if (rst_i || img_start_i) begin
         block_x <= 0;
         block_y <= 0;
         y_count <= 0;
         mcu_row <= 0;
         end_of_image_o <= 0;
      end else if (end_of_block_i && (img_mode_i == MONOCHROME || img_mode_i == YCBCR_444 && kind == CR)) begin
         block_x <= row_end ? 16'd0 : next_x;
         if (row_end) block_y <= block_y + 1;
         if (img_end_i && row_end) end_of_image_o <= 1;
      end else if (start_of_block_i && img_mode_i == YCBCR_420 && kind == Y) begin
         block_x <= {y_count[15:2], 1'b0} + 16'(mcu_idx[0]);
         block_y <= mcu_row + 16'(mcu_idx[1]);
         if (mcu_idx < 4) begin
            y_count <= mcu_row_end ? 16'd0 : y_next;
            if (mcu_row_end) mcu_row <= mcu_row + 2;
         end
      end else if (start_of_block_i && img_mode_i == YCBCR_420 && kind == CR && img_end_i && row_end)
         end_of_image_o <= 1;

   assign block_id_o = {kind, block_y[13:0], block_x};
   // END-CORE
endmodule
// END-COMPONENT

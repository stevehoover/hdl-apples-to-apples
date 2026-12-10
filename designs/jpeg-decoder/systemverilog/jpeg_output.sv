// core_jpeg's jpeg_output (../../jpeg-output/SPEC.md) in SystemVerilog: the decoder's output stage. The 2-D IDCT's
// samples (each block's 64 in column order, with the block's id: its kind and position) are written by position into
// three block buffers, Y, Cb and Cr (jpeg_output_buffer: a RAM, a level count and a one-sample output stage), and each
// Y block's id into a FIFO (jpeg_output_fifo). Once a block is buffered in all three (4:2:0: a whole MCU), its pixels
// are read out one per cycle in raster order (in 4:2:0, each chroma sample for a 2x2 of pixels), converted to RGB and
// registered as the output, with their coordinates from the id. The two sub-blocks, and their instantiation, are the
// stitching. Behavior is the original's, quirks included (noted "Original:"); reset clears only control state. The
// jpeg-output design's (../../jpeg-output/systemverilog/), copied as a team reuses its own modules: only the code-tier
// markers differ, as it's a sub-block of jpeg_core here (its interface and its outputs' wiring are stitching:
// METRICS.md "Code tiers").

// BEGIN-COMPONENT
// BEGIN-CORE
// A block buffer: a RAM of BLOCKS 64-sample blocks, each sample written at its position in the block that the write
// count has reached, and read out in order (raster order; for 4:2:0 chroma, an MCU's pixels in turn) through an
// output stage: the RAM's registered read and a skid register, which keeps a sample offered but not taken.
// BEGIN-STITCH
module jpeg_output_buffer #(parameter int BLOCKS = 8, parameter bit CHROMA = 0) (
   input  logic        clk_i, rst_i,
   input  logic        flush_i,       // (An image start.)
   input  logic        upsample_i,    // 4:2:0 chroma read order (and levels in pixels).
   input  logic        push_i,
   input  logic [5:0]  push_idx_i,    // The sample's position in its block.
   input  logic [31:0] push_data_i,
   input  logic        pop_i,
   output logic [31:0] data_o,        // The next sample (or, if there's none, the RAM's last read).
   output logic [31:0] level_o        // Samples written and not yet popped (4:2:0 chroma: pixels, four per sample).
);
// END-STITCH
   localparam int AW = $clog2(BLOCKS * 64);
   logic [31:0]   ram [BLOCKS * 64];
   logic [AW-1:0] wr_ptr, rd_ptr;
   logic [31:0]   rd_data, skid_data;
   logic          rd_valid, skid, valid;

   // The level: 32 bits, as the original's, since after an image's last pixel a 4:2:0 chroma level grows unbounded.
   always_ff @(posedge clk_i)
      if (rst_i || flush_i) level_o <= 0;
      else if (push_i || pop_i && valid) level_o <= level_o + (push_i ? (upsample_i ? 4 : 1) : 0) - (pop_i && valid);

   // A read is taken (the address advances) when there's a sample to read and the output stage is free or being
   // popped. (Original: a chroma buffer reads while its level counts more than one sample, including the one in its
   // output stage; the Y buffer while its write count is ahead of its reads.)
   wire read_ok = CHROMA ? level_o > 1 : wr_ptr != rd_ptr;
   wire advance = read_ok && (!valid || pop_i);

   // 4:2:0 chroma: pixel p of an MCU (in Y block p[7:6], row p[5:3], column p[2:0]) reads row {p[7], p[5:4]} and
   // column {p[6], p[2:1]} of the chroma block in slot `mcu`, which advances every 256 pixels. up_addr holds the
   // next read's position. (Original: a flush doesn't clear it, so an image's first read can use the last's.)
   function automatic logic [5:0] chroma_pos(logic [7:0] p);
      return {p[7], p[5:4], p[6], p[2:1]};
   endfunction
   logic [7:0]    pix;
   logic [AW-7:0] mcu;
   logic [5:0]    up_addr;
   always_ff @(posedge clk_i) begin
      if (rst_i || flush_i) begin
         wr_ptr <= 0;
         rd_ptr <= 0;
         pix <= 0;
         mcu <= 0;
      end else begin
         if (push_i) wr_ptr <= wr_ptr + 1;
         if (advance) begin
            rd_ptr <= rd_ptr + 1;
            pix <= pix + 1;
            if (pix == 255) mcu <= mcu + 1;
         end
      end
      if (rst_i) up_addr <= 0;
      else if (advance) up_addr <= chroma_pos(pix + 1);
   end

   // The RAM: written whenever a sample comes (a flush doesn't stop it), and read every cycle, registered. (Original:
   // the read isn't held, and a pop with no sample shows it.)
   wire [AW-1:0] rd_addr = upsample_i ? {mcu, up_addr} : rd_ptr;
   always_ff @(posedge clk_i) begin
      if (push_i) ram[{wr_ptr[AW-1:6], push_idx_i}] <= push_data_i;
      rd_data <= ram[rd_addr];
   end

   // The output stage: the sample read (if a read was taken), or the skid register's, which takes a read sample that
   // isn't popped and holds it until it is.
   always_ff @(posedge clk_i) begin
      if (rst_i || flush_i) begin
         rd_valid <= 0;
         skid <= 0;
      end else begin
         rd_valid <= advance;
         skid <= valid && !pop_i;
      end
      if (rd_valid && !skid && !pop_i) skid_data <= rd_data;
   end
   assign valid = rd_valid || skid;
   assign data_o = skid ? skid_data : rd_data;
endmodule

// A FIFO of DEPTH values of type T (pushes when full are dropped), its head readable even when empty.
// BEGIN-LIBRARY
module jpeg_output_fifo #(parameter type T = logic, parameter int DEPTH = 8) (
   input  logic clk_i, rst_i, flush_i,
   input  logic push_i,
   input  T     data_i,
   input  logic pop_i,
   output logic valid_o,
   output T     data_o
);
   T mem [DEPTH];
   logic [$clog2(DEPTH)-1:0] wr_ptr, rd_ptr;
   logic [$clog2(DEPTH):0]   count;
   wire push = push_i && count != DEPTH, pop = pop_i && valid_o;
   always_ff @(posedge clk_i)
      if (rst_i || flush_i) begin
         wr_ptr <= 0;
         rd_ptr <= 0;
         count <= 0;
      end else begin
         if (push) begin
            mem[wr_ptr] <= data_i;
            wr_ptr <= wr_ptr + 1;
         end
         if (pop) rd_ptr <= rd_ptr + 1;
         if (push != pop) count <= push ? count + 1 : count - 1;
      end
   assign valid_o = count != 0;
   assign data_o = mem[rd_ptr];
endmodule
// END-LIBRARY

// BEGIN-STITCH
module jpeg_output (
   input  logic        clk_i, rst_i,
   input  logic        img_start_i, img_end_i,
   input  logic [15:0] img_width_i, img_height_i,
   input  logic [1:0]  img_mode_i,
   input  logic        inport_valid_i,
   input  logic [31:0] inport_data_i,
   input  logic [5:0]  inport_idx_i,
   input  logic [31:0] inport_id_i,
   input  logic        outport_accept_i,
   output logic        inport_accept_o,
   output logic        outport_valid_o,
   output logic [15:0] outport_width_o, outport_height_o, outport_pixel_x_o, outport_pixel_y_o,
   output logic [7:0]  outport_pixel_r_o, outport_pixel_g_o, outport_pixel_b_o,
   output logic        idle_o
);
   // END-STITCH
   typedef enum logic [1:0] {MONOCHROME, YCBCR_444, YCBCR_420, UNSUPPORTED} mode_t;
   typedef enum logic [1:0] {Y, CB, CR, EOI} kind_t;  // EOI: the blocks after an image's last.
   typedef struct packed {
      kind_t       kind;
      logic [13:0] y;  // The block's position, in blocks.
      logic [15:0] x;
   } block_id_t;

   // Samples go to their kind's buffer, end-of-image blocks' to all three; each Y block's id, with its first sample,
   // to the FIFO.
   wire block_id_t in_id = inport_id_i;
   wire push_y = inport_valid_i && in_id.kind inside {Y, EOI};
   wire push_cb = inport_valid_i && in_id.kind inside {CB, EOI};
   wire push_cr = inport_valid_i && in_id.kind inside {CR, EOI};
   wire push_id = push_y && inport_idx_i == 0;
   wire upsample = img_mode_i == YCBCR_420;
   logic pop, pop_id;

   // BEGIN-STITCH
   logic [31:0] y_data, cb_data, cr_data, y_level, cb_level, cr_level;
   logic        id_valid;
   block_id_t   id;  // The oldest Y block's: the one being output.
   jpeg_output_buffer #(.BLOCKS(8)) u_y (
      .clk_i, .rst_i, .flush_i(img_start_i), .upsample_i(1'b0), .push_i(push_y), .push_idx_i(inport_idx_i),
      .push_data_i(inport_data_i), .pop_i(pop), .data_o(y_data), .level_o(y_level));
   jpeg_output_buffer #(.BLOCKS(4), .CHROMA(1)) u_cb (
      .clk_i, .rst_i, .flush_i(img_start_i), .upsample_i(upsample), .push_i(push_cb), .push_idx_i(inport_idx_i),
      .push_data_i(inport_data_i), .pop_i(pop), .data_o(cb_data), .level_o(cb_level));
   jpeg_output_buffer #(.BLOCKS(4), .CHROMA(1)) u_cr (
      .clk_i, .rst_i, .flush_i(img_start_i), .upsample_i(upsample), .push_i(push_cr), .push_idx_i(inport_idx_i),
      .push_data_i(inport_data_i), .pop_i(pop), .data_o(cr_data), .level_o(cr_level));
   jpeg_output_fifo #(.T(block_id_t), .DEPTH(8)) u_ids (
      .clk_i, .rst_i, .flush_i(img_start_i), .push_i(push_id), .data_i(in_id), .pop_i(pop_id), .valid_o(id_valid),
      .data_o(id));
   // END-STITCH

   // Blocks are taken while there's room for two more Y blocks and a chroma block's worth of 4:2:0 pixels, and always
   // once idle. (Original: the Cr level stands for both chroma buffers'.)
   assign inport_accept_o = y_level <= 384 && cr_level <= 128 || idle_o;

   // Read-out: a block's 64 pixels (pix), one per cycle that the output register is free, from when it's buffered
   // (4:2:0: its whole MCU, for the first of the MCU's four Y blocks, counted by quad). (Original: an unsupported
   // mode waits as 4:2:0 does.)
   logic       active;
   logic [5:0] pix;
   logic [1:0] quad;
   assign pop = active && (!outport_valid_o || outport_accept_i);
   assign pop_id = pop && pix == 63;
   always_ff @(posedge clk_i)
      if (rst_i || img_start_i) begin
         active <= 0;
         pix <= 0;
         quad <= 0;
      end else if (!active)
         case (img_mode_i)
            MONOCHROME: active <= y_level >= 64;
            YCBCR_444:  active <= y_level >= 64 && cb_level >= 64 && cr_level >= 64;
            default:    active <= quad != 0 || y_level >= 256 && cb_level >= 256 && cr_level >= 256;
         endcase
      else if (pop) begin
         pix <= pix + 1;
         if (pix == 63) begin
            active <= 0;
            if (upsample) quad <= quad + 1;
         end
      end

   // Color conversion (JFIF YCbCr to RGB, coefficients in 1/4096ths; samples are centered on 0), saturated.
   function automatic logic [7:0] saturate(logic signed [31:0] v);
      return v < 0 ? 8'd0 : v > 255 ? 8'd255 : 8'(v);
   endfunction
   wire signed [31:0] luma = 128 + $signed(y_data), cb = cb_data, cr = cr_data;
   logic signed [31:0] r, g, b;
   always_comb
      if (img_mode_i == MONOCHROME) {r, g, b} = {luma, luma, luma};
      else begin
         r = luma + (cr * 5743 >>> 12);                       // 1.402 Cr
         g = luma - (cb * 1410 >>> 12) - (cr * 2925 >>> 12);  // 0.34414 Cb, 0.71414 Cr
         b = luma + (cb * 7258 >>> 12);                       // 1.772 Cb
      end

   // The output pixel, registered as it's popped (at its block's position x 8, plus its column and row), valid
   // unless it's an end-of-image block's.
   always_ff @(posedge clk_i) begin
      if (rst_i) outport_valid_o <= 0;
      else if (!outport_valid_o || outport_accept_i) outport_valid_o <= active && id.kind != EOI;
      if (pop) begin
         outport_pixel_x_o <= {id.x[12:0], pix[2:0]};
         outport_pixel_y_o <= {id.y[12:0], pix[5:3]};
         outport_pixel_r_o <= saturate(r);
         outport_pixel_g_o <= saturate(g);
         outport_pixel_b_o <= saturate(b);
      end
   end

   // Idle from reset, and from when an end-of-image block is the oldest, until the next image.
   always_ff @(posedge clk_i)
      if (rst_i) idle_o <= 1;
      else if (img_start_i) idle_o <= 0;
      else if (id_valid && id.kind == EOI) idle_o <= 1;

   // BEGIN-STITCH
   assign outport_width_o = img_width_i;
   assign outport_height_o = img_height_i;
   // END-STITCH
   // END-CORE
endmodule
// END-COMPONENT

// Testbench for drop-in jpeg_idct implementations (../SPEC.md). Every jpeg_idct instance (the implementation's) is
// compared every cycle with the original subtree by a bound checker (jpeg_idct_check.sv). Two phases:
//   1. In the host: the unmodified core_jpeg decodes the test images (as in ../../jpeg-input), with random input gaps
//      and output back-pressure, and each image's pixels must match the original's (images/list.txt).
//   2. Standalone ("dut"), fed by a model of its producer in the host (jpeg_mcu_proc's block protocol through
//      jpeg_dqt's two register stages; ../SPEC.md "Equivalence"): images of random blocks of sparse coefficients,
//      each image ending in the decoder's stream of end-of-image blocks or abandoned mid-image, image starts of
//      random lengths with blocks in flight, random output back-pressure, and a reset mid-traffic. Its last 15,000
//      cycles are the power workload (+vcd=<file>; +vcdall for all signals).
// Scenario inputs change at falling edges; the producer model, like the host, at rising edges. Ends with "PASS ..."
// or "FAIL ...".
`timescale 1ns/1ps
module jpeg_idct2d_tb;
   logic clk = 0, reset = 1;
   always #5 clk = ~clk;

   // Deterministic pseudo-random numbers (xorshift), independent of the simulator.
   logic [31:0] rng = 32'h1234_5678;
   function automatic int unsigned rand32();
      rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5;
      return rng;
   endfunction
   function automatic int unsigned urand(int unsigned n); return rand32() % n; endfunction

   int errors;  // (Counted by the checkers.)
   int phase;   // 1: the host; 2: standalone.
   int accept_pct;  // Chance per cycle of the output's consumer accepting.

   // ------------------------------------------------------------------------------------------------------------
   // Phase 1: the host, fed a JPEG file as an AXI-Stream (32-bit words, little-endian).
   logic in_valid = 0, in_accept;
   logic [31:0] in_data = 0;
   logic [3:0] in_strb = 0;
   logic out_accept, out_valid;
   logic [15:0] out_w, out_h, out_x, out_y;
   logic [7:0] out_r, out_g, out_b;
   jpeg_core core (
      .clk_i(clk), .rst_i(reset), .inport_valid_i(in_valid), .inport_data_i(in_data), .inport_strb_i(in_strb),
      .inport_last_i(1'b0), .outport_accept_i(out_accept), .inport_accept_o(in_accept), .outport_valid_o(out_valid),
      .outport_width_o(out_w), .outport_height_o(out_h), .outport_pixel_x_o(out_x), .outport_pixel_y_o(out_y),
      .outport_pixel_r_o(out_r), .outport_pixel_g_o(out_g), .outport_pixel_b_o(out_b), .idle_o());
   // Of the current image: pixels received and their checksum. (After an image's last block, the core goes on
   // emitting blocks beyond its bounds until the next image starts; a consumer ignores them.)
   int unsigned pixels, sum;
   always @(posedge clk) if (phase == 1 && out_valid && out_accept && out_x < out_w && out_y < out_h) begin
      pixels++;
      sum = (sum ^ {out_x, out_y}) * 32'h0100_0193 + {out_r, out_g, out_b};
   end
   always @(negedge clk) out_accept <= urand(100) < accept_pct;

   // ------------------------------------------------------------------------------------------------------------
   // Phase 2: standalone.
   logic img_start = 0, img_end, dut_accept, dut_valid;
   logic s2_valid, s2_eob;
   logic [15:0] s2_data;
   logic [5:0] s2_idx, dut_idx;
   logic [31:0] s2_id, dut_data, dut_id;
   jpeg_idct dut (
      .clk_i(clk), .rst_i(reset), .img_start_i(img_start), .img_end_i(img_end), .inport_valid_i(s2_valid),
      .inport_data_i(s2_data), .inport_idx_i(s2_idx), .inport_eob_i(s2_eob), .inport_id_i(s2_id),
      .outport_accept_i(out_accept), .inport_accept_o(dut_accept), .outport_valid_o(dut_valid),
      .outport_data_o(dut_data), .outport_idx_o(dut_idx), .outport_id_o(dut_id));

   // The producer model: what the host's jpeg_mcu_proc emits (a block's coefficients in zig-zag order, at least
   // three cycles apart, starting with the DC; its end of block one cycle after a final coefficient 63, else at
   // least four; a block started only when the IDCT has space, as jpeg_dqt's inport_blk_space_o reports; after an
   // image's last block, an end-of-image block with every cycle's coefficient 0 and end of block, until the next
   // image starts), through jpeg_dqt's register stages (valid cleared by an image start at each; the id captured
   // with each valid coefficient; end of block passed as is). The original reads position and data only when valid.
   localparam logic [5:0] ZIGZAG [64] = '{  // (Natural index of each zig-zag position.)
      0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14,
      21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60,
      61, 54, 47, 55, 62, 63};
   typedef enum logic [1:0] {IDLE, BLOCK, EOB, EOF} pstate_t;
   pstate_t pstate;
   logic m_valid, eoi, done;
   logic [15:0] m_data, s1_data;
   logic [5:0] m_idx, s1_idx;
   logic [31:0] m_id, s1_id;
   logic s1_valid, s1_eob;
   wire m_eob = pstate == EOB || pstate == EOF && m_valid;
   wire blk_space = dut_accept && !(s1_eob || s2_eob);
   int blocks_left, next_blocks, wait_n, pos, step, start_pct, run_pct;
   always @(posedge clk) begin
      // jpeg_dqt.
      s1_valid <= !reset && m_valid && !img_start;
      s1_eob <= !reset && m_eob;
      s1_idx <= m_idx;
      s1_data <= m_data;
      if (m_valid) s1_id <= m_id;
      s2_valid <= !reset && s1_valid && !img_start;
      s2_eob <= !reset && s1_eob;
      s2_idx <= s1_idx;
      s2_data <= s1_data;
      s2_id <= s1_id;
      // jpeg_mcu_proc. (Between coefficients, the position and data change, as the host's do.)
      m_valid <= 0;
      m_idx <= 6'(urand(64));
      m_data <= 16'(rand32());
      if (reset || img_start) begin
         pstate <= IDLE;
         blocks_left <= reset ? 0 : next_blocks;
         eoi <= 0;
         img_end <= reset;
      end else case (pstate)
         IDLE:
            if (blk_space && blocks_left != 0 && urand(100) < start_pct) begin
               pstate <= BLOCK;
               blocks_left <= blocks_left - 1;
               if (blocks_left == 1) img_end <= 1;  // (The end of image parsed.)
               m_id <= {2'(urand(3)), 30'(rand32())};
               wait_n <= 2 + (urand(2) ? 0 : urand(6));
               pos <= 0;
               done <= 0;
            end else if (blk_space && eoi) begin
               pstate <= EOF;
               m_id <= {2'd3, 30'(rand32())};
            end
         BLOCK:
            if (wait_n != 0) wait_n <= wait_n - 1;
            else if (done) pstate <= EOB;
            else begin
               m_valid <= 1;
               m_idx <= ZIGZAG[pos];
               m_data <= urand(4) == 0 ? 16'(rand32()) : 16'($signed(urand(256)) - 128);
               // The next position (after a run of zeros), or the end of the block.
               if (pos == 63 || urand(100) >= run_pct) begin
                  done <= 1;
                  wait_n <= pos == 63 ? 0 : 3 + (urand(2) ? 0 : urand(4));
               end else begin
                  step = 1 + (urand(4) == 0 ? urand(16) : 0);
                  pos <= pos + step > 63 ? 63 : pos + step;
                  wait_n <= 2 + (urand(2) ? 0 : urand(6));
               end
            end
         EOB: begin
            pstate <= IDLE;
            if (blocks_left == 0) eoi <= 1;
         end
         EOF: begin
            m_valid <= 1;
            m_idx <= 0;
            m_data <= m_data;
         end
      endcase
   end

   // ------------------------------------------------------------------------------------------------------------
   logic [7:0] bytes [$];
   int fd, c, w, b, nwords, stuck, n, cycles, blocks;
   logic [31:0] word;
   logic [3:0] strb;
   string tbdir, name, line, vcd;
   task automatic load(string file);
      bytes.delete();
      fd = $fopen({tbdir, "/images/", file}, "rb");
      if (fd == 0) $fatal(1, "Can't read %s/images/%s", tbdir, file);
      while ((c = $fgetc(fd)) != -1) bytes.push_back(c[7:0]);
      $fclose(fd);
   endtask
   task automatic send();  // bytes, holding each word until it's accepted. (Images end at their EOI marker.)
      nwords = (bytes.size() + 3) / 4;
      for (w = 0; w < nwords; w++) begin
         while (urand(100) < 20) @(negedge clk);
         word = 0; strb = 0;
         for (b = 0; b < 4; b++) if (4 * w + b < bytes.size()) begin word[8 * b +: 8] = bytes[4 * w + b]; strb[b] = 1; end
         in_valid = 1; in_data = word; in_strb = strb;
         #1 for (stuck = 0; !in_accept; stuck++) begin  // (Accepted at the next rising edge.)
            if (stuck == 100000) begin $display("FAIL input not accepted for 100000 cycles"); $finish; end
            @(negedge clk); #1;
         end
         @(negedge clk);
         in_valid = 0; in_data = 0; in_strb = 0;
      end
   endtask
   task automatic do_reset();
      @(negedge clk) reset = 1;
      repeat (3) @(negedge clk);
      reset = 0;
   endtask

   // Phase 2's images: an image start (usually long, as a frame header is; sometimes two to eleven cycles), then
   // the image's blocks and some of its end-of-image blocks, or (one in five) a part of its blocks. Each image has
   // its own rates: of starting a block when there's space, of continuing a block, and of accepting outputs.
   int k, len;
   initial forever begin : scenario
      @(negedge clk);
      if (phase == 2 && !reset) begin
         next_blocks = 1 + urand(30);
         start_pct = urand(2) ? 100 : 5 + urand(60);
         run_pct = urand(4) == 0 ? 97 : 40 + urand(50);
         accept_pct = urand(3) == 0 ? 100 : 10 + urand(80);
         len = urand(4) == 0 ? 2 + urand(10) : 12 + urand(60);
         img_start = 1;
         for (k = 0; k < len && !reset; k++) @(negedge clk);
         img_start = 0;
         if (urand(5) == 0) for (k = urand(3000); k > 0 && !reset; k--) @(negedge clk);
         else begin
            while (!eoi && !reset) @(negedge clk);
            for (k = urand(4) == 0 ? urand(1500) : urand(100); k > 0 && !reset; k--) @(negedge clk);
         end
      end
   end
   always @(posedge clk) if (phase == 2 && dut_valid && dut_idx == 63) blocks++;

   // Images: list.txt lines "<file> <pixels> <checksum>"; pixels 0 for those the core can't decode (progressive).
   string files [$];
   int unsigned want_pixels [$], want_sum [$];
   int unsigned np, ns, images, total_pixels;
   initial begin
      if (!$value$plusargs("tbdir=%s", tbdir)) tbdir = "tb";
      fd = $fopen({tbdir, "/images/list.txt"}, "r");
      if (fd == 0) $fatal(1, "Can't read %s/images/list.txt", tbdir);
      while ($fgets(line, fd)) if ($sscanf(line, "%s %d %d", name, np, ns) == 3) begin
         files.push_back(name); want_pixels.push_back(np); want_sum.push_back(ns);
      end
      $fclose(fd);

      phase = 1; accept_pct = 70;
      do_reset();
      foreach (files[i]) if (want_pixels[i] != 0) begin
         load(files[i]);
         pixels = 0; sum = 0;
         send();
         for (n = 0; n < 100000 && !(out_w != 0 && pixels == out_w * out_h); n++) @(negedge clk);
         repeat (100) @(negedge clk);
         if (pixels != want_pixels[i] || sum != want_sum[i]) begin
            errors++;
            $display("IMAGE %s: %0d pixels, checksum %0d; the original's %0d, %0d", files[i], pixels, sum,
                     want_pixels[i], want_sum[i]);
         end
         images++; total_pixels += pixels;
      end

      do_reset();
      phase = 2;
      blocks = 0;
      for (cycles = 0; cycles < 50000; cycles++) begin
         if (cycles == 25000) do_reset();  // (A reset mid-traffic.)
         if (cycles == 35000 && $value$plusargs("vcd=%s", vcd)) begin  // (The last 15,000 cycles: the power workload.)
            $dumpfile(vcd);
            if ($test$plusargs("vcdall")) $dumpvars(0, dut); else $dumpvars(1, dut);
         end
         @(negedge clk);
      end
      phase = 3; repeat (20) @(negedge clk);
      if (errors == 0)
         $display("PASS images=%0d pixels=%0d blocks=%0d cycles=%0d", images, total_pixels, blocks, cycles);
      else $display("FAIL %0d mismatches", errors);
      $finish;
   end
endmodule

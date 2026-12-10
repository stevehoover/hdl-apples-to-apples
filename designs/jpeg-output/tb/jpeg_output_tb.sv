// Testbench for drop-in jpeg_output implementations (../SPEC.md). Every jpeg_output instance (the implementation's)
// is compared every cycle with the original by a bound checker (jpeg_output_check.sv). Two phases:
//   1. In the host: the unmodified core_jpeg decodes the test images, one after another, with random input gaps and
//      output back-pressure, and each image's pixels must match the original's (images/list.txt).
//   2. Standalone ("dut"), fed by the host's own producer of its inputs, an instance of core_jpeg's jpeg_idct
//      ("idct", the 2-D IDCT, whose block reads wait for inport_accept_o), which the testbench drives as the host's
//      jpeg_mcu_proc and jpeg_dqt do: blocks of random coefficients with ids whose kinds follow the image's
//      mode (Y; Y Cb Cr; Y Y Y Y Cb Cr), each image ending with the end-of-image blocks jpeg_mcu_proc emits until
//      the next image; and the image parameters as jpeg_input presents them (img_start held through the header,
//      the frame fields reset and then set within it; img_end from the image's end to the next). Images come
//      back to back (the next starting while the last is still draining) or after idle time, in all four modes, and
//      some truncated (the next starting mid-image), with a 1-4-cycle header (a stream's SOS right after its SOI), or
//      with a frame-header marker in their data (fields reset mid-image). The consumer accepts pixels at random
//      rates, with occasional long stalls, some at an image's end. A reset mid-traffic, and of a decoder that's stuck
//      (with an unsupported mode). The last 10,000 cycles (steady decoding, no stalls) are the power workload
//      (+vcd=<file>; +vcdall for all signals).
// Inputs change at falling edges. +record prints images/list.txt's content instead of checking it; +seed=<n> reseeds
// the random numbers (for validating the testbench).
// Ends with "PASS ..." or "FAIL ...".
`timescale 1ns/1ps
module jpeg_output_tb;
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
   int phase;

   // ------------------------------------------------------------------------------------------------------------
   // Phase 1: the host, fed a JPEG file as an AXI-Stream (32-bit words, little-endian; data 0 when not valid).
   logic in_valid = 0;
   logic [31:0] in_data = 0;
   logic [3:0] in_strb = 0;
   logic in_accept, out_accept = 0, out_valid;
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
   always @(negedge clk) if (phase == 1) out_accept <= urand(100) < 70;

   // ------------------------------------------------------------------------------------------------------------
   // Phase 2: standalone.
   typedef enum logic [1:0] {Y, CB, CR, EOF} kind_t;               // Block kinds, inport_id_i[31:30].
   typedef enum logic [1:0] {MONO, YCBCR_444, YCBCR_420, UNSUPPORTED} mode_t;
   // Image parameters (as from jpeg_input; its reset values).
   logic img_start = 0, img_end = 1;
   logic [15:0] img_w = 0, img_h = 0;
   mode_t img_mode = UNSUPPORTED;
   // Coefficients into the IDCT (as from jpeg_dqt: positions within the block, dequantized values).
   logic c_valid = 0, c_eob = 0;
   logic [15:0] c_data = 0;
   logic [5:0] c_idx = 0;
   logic [31:0] c_id = 0;
   wire idct_accept;  // (A block buffer is free.)
   // The module's inputs, from the IDCT, and its outputs.
   wire s_valid, s_accept;
   wire [31:0] s_data, s_id;
   wire [5:0] s_idx;
   logic px_accept = 0;
   wire px_valid, idle;
   wire [15:0] px_w, px_h, px_x, px_y;
   wire [7:0] px_r, px_g, px_b;
   jpeg_idct idct (
      .clk_i(clk), .rst_i(reset), .img_start_i(img_start), .img_end_i(img_end), .inport_valid_i(c_valid),
      .inport_data_i(c_data), .inport_idx_i(c_idx), .inport_eob_i(c_eob), .inport_id_i(c_id),
      .outport_accept_i(s_accept), .inport_accept_o(idct_accept), .outport_valid_o(s_valid), .outport_data_o(s_data),
      .outport_idx_o(s_idx), .outport_id_o(s_id));
   jpeg_output dut (
      .clk_i(clk), .rst_i(reset), .img_start_i(img_start), .img_end_i(img_end), .img_width_i(img_w),
      .img_height_i(img_h), .img_mode_i(img_mode), .inport_valid_i(s_valid), .inport_data_i(s_data),
      .inport_idx_i(s_idx), .inport_id_i(s_id), .outport_accept_i(px_accept), .inport_accept_o(s_accept),
      .outport_valid_o(px_valid), .outport_width_o(px_w), .outport_height_o(px_h), .outport_pixel_x_o(px_x),
      .outport_pixel_y_o(px_y), .outport_pixel_r_o(px_r), .outport_pixel_g_o(px_g), .outport_pixel_b_o(px_b),
      .idle_o(idle));
   int unsigned px_pixels;
   always @(posedge clk) if (phase == 2 && px_valid && px_accept) px_pixels++;

   // The stimulus, one cycle at a time (step(), at falling edges). (Module scope: Verilator loses an initial block's
   // local variables across its timing controls.)
   // Per segment: the chance per cycle of the consumer accepting a pixel, and per 10,000 of a stall starting; per
   // image of each oddity; of a block with up to 64 coefficients (else up to 6); the most MCUs per image, and cycles
   // before the next image once one is done (mostly less than a seventh of it).
   int px_pct, stall_pm, odd_pct, dense_pct, max_mcus, max_idle;
   int stall_left, reset_left, stuck_n, p2_resets;
   // The image: header cycles left; cycles until SOF0 resets the frame fields, and until they're set (-1: not
   // pending); MCUs left; the MCUs left at which the stream is cut (truncation) or its data has an FF C0; cycles
   // until the next image (-1: not yet scheduled).
   int hdr_left, sof_in, set_in, mcus_left, cut_at, glitch_at, next_in, p2_images;
   mode_t new_mode;
   logic [15:0] new_w, new_h;
   // jpeg_mcu_proc: its state, a wait, coefficients left in the block, the block's index in its MCU; the MCU's
   // position (in MCUs), the last Y block's (in blocks); the block's kind.
   enum {IDLE, BLOCK, EOB, END, CUT} st;
   int wait_n, ncoef, blk;
   logic [15:0] mcu_x, mcu_y, blk_x, blk_y;
   kind_t kind;

   task automatic new_fields();
      new_mode = mode_t'(urand(300) < odd_pct ? UNSUPPORTED : urand(3));
      new_w = 1 + urand(400); new_h = 1 + urand(300);
   endtask
   task automatic new_image();  // At a stream's SOI.
      img_start = 1; img_end = 0;
      hdr_left = urand(100) < odd_pct ? 1 + urand(4) : 40 + urand(200);
      sof_in = hdr_left >= 40 ? urand(hdr_left - 20) : -1;  // (A short header has no frame header: fields stay.)
      set_in = sof_in < 0 ? -1 : sof_in + 15 + urand(4);
      new_fields();
      mcus_left = 1 + urand(new_mode == MONO ? 4 * max_mcus : max_mcus);  // (Monochrome MCUs: one block.)
      cut_at = urand(100) < odd_pct ? urand(mcus_left) : -1;
      glitch_at = urand(100) < odd_pct ? 1 + urand(mcus_left) : -1;
      next_in = -1;
      blk = 0; mcu_x = 0; mcu_y = 0; blk_x = 0; blk_y = 0;
      p2_images++;
   endtask
   task automatic model_reset();  // The host's state after a reset.
      img_start = 0; img_end = 1; img_mode = UNSUPPORTED; img_w = 0; img_h = 0;
      c_valid = 0; c_eob = 0; c_data = 0; c_idx = 0; c_id = 0;
      st = IDLE; wait_n = 0; hdr_left = 0; sof_in = -1; set_in = -1; mcus_left = -1; next_in = 5 + urand(20);
      stall_left = 0; stuck_n = 0;
   endtask
   function automatic logic [15:0] coef(logic dc);  // A dequantized coefficient (16 bits, wrapping).
      if (urand(8) == 0) return 16'(rand32());
      return dc ? 16'($signed(urand(2048)) - 1024) : 16'(($signed(urand(64)) - 32) * $signed(1 + urand(20)));
   endfunction

   task automatic step();
      // The consumer.
      if (stall_left > 0) begin stall_left--; px_accept = 0; end
      else if (urand(10000) < stall_pm) begin stall_left = 50 + urand(1500); px_accept = 0; end
      else px_accept = urand(100) < px_pct;

      // The image parameters.
      if (hdr_left > 0 && --hdr_left == 0) img_start = 0;  // (SOS.)
      if (next_in == 0) new_image();
      else if (next_in > 0) next_in--;
      if (sof_in >= 0 && sof_in-- == 0) begin img_mode = UNSUPPORTED; img_w = 0; img_h = 0; end
      if (set_in >= 0 && set_in-- == 0) begin img_mode = new_mode; img_w = new_w; img_h = new_h; end

      // A decoder that can't go on (with an unsupported mode, the original stops taking blocks) is reset.
      if (st == IDLE && mcus_left > 0 && !img_start && !idct_accept) begin
         if (++stuck_n == 2500) begin reset_left = 3; p2_resets++; end
      end else stuck_n = 0;

      // jpeg_mcu_proc (through jpeg_dqt): a block starts when the IDCT has a free buffer; its coefficients come at
      // least 3 cycles apart (fetch, Huffman lookup, output) and its end (eob) after them. Once the image's MCUs are
      // done, an end-of-image block every cycle (a write and an eob, with an EOF id) until the next image.
      c_valid = 0; c_eob = 0;
      if (img_start) st = IDLE;  // (jpeg_mcu_proc idles, and jpeg_dqt drops coefficients, through the header.)
      else if (wait_n > 0) wait_n--;
      else case (st)
         IDLE: if (idct_accept && mcus_left >= 0) begin  // (mcus_left -1: no image since reset.)
            if (mcus_left == 0) begin
               st = END; wait_n = 2;
               kind = EOF; c_data = coef(0);
               if (next_in < 0) next_in = urand(urand(4) == 0 ? max_idle : max_idle / 7);
               img_end = 1;
               if (urand(100) < odd_pct) stall_left = 1000 + urand(2000);  // (The consumer pausing at the end.)
            end else begin  // The block's kind and position (as jpeg_mcu_id's), from the mode as it is now.
               blk %= img_mode == YCBCR_444 ? 3 : img_mode == YCBCR_420 ? 6 : 1;
               kind = img_mode == YCBCR_444 ? kind_t'(blk) : img_mode == YCBCR_420 && blk >= 4 ? kind_t'(blk - 3) : Y;
               if (kind == Y) begin
                  blk_x = img_mode == YCBCR_420 ? 2 * mcu_x + blk[0] : mcu_x;
                  blk_y = img_mode == YCBCR_420 ? 2 * mcu_y + blk[1] : mcu_y;
               end
               ncoef = 1 + urand(urand(100) < dense_pct ? 64 : 6);
               st = BLOCK; wait_n = 5;
               c_idx = 0;  // (The DC coefficient first.)
            end
         end
         BLOCK: begin
            c_valid = 1; c_data = coef(c_idx == 0); c_id = {kind, blk_y[13:0], blk_x};
            if (--ncoef == 0) st = EOB;
            wait_n = 2 + (urand(4) == 0 ? urand(12) : 0);
            if (mcus_left == cut_at && urand(4) == 0) begin  // The stream ends here; the next image comes later.
               st = CUT;
               next_in = urand(max_idle);
            end
            c_idx = 6'(urand(64));
         end
         EOB: begin
            c_eob = 1;
            st = IDLE; wait_n = 2;
            if (++blk == (img_mode == YCBCR_444 ? 3 : img_mode == YCBCR_420 ? 6 : 1)) begin
               blk = 0;
               mcus_left--;
               mcu_x++;
               if (mcu_x * (img_mode == YCBCR_420 ? 16 : 8) >= img_w) begin mcu_x = 0; mcu_y++; end
               if (mcus_left == glitch_at) begin  // An FF C0 in the data: SOF0 resets the fields, then sets them.
                  sof_in = 0; set_in = 15 + urand(4); new_fields();
               end
            end
         end
         END: begin c_valid = 1; c_idx = 0; c_eob = 1; c_id = {EOF, blk_y[13:0], blk_x}; end
         CUT: ;
      endcase
   endtask

   // ------------------------------------------------------------------------------------------------------------
   logic [7:0] bytes [$];
   int fd, c, w, b, nwords, stuck;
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

   // Images: list.txt lines "<file> <pixels> <checksum>"; pixels 0 for those the core can't decode (progressive).
   string files [$];
   int unsigned want_pixels [$], want_sum [$];
   int unsigned np, ns, images, total_pixels, n, cycles;
   localparam int RANDOM = 50000, POWER = 10000;  // Phase 2's cycles.
   initial begin
      if (!$value$plusargs("tbdir=%s", tbdir)) tbdir = "tb";
      void'($value$plusargs("seed=%d", rng));  // (For validating the testbench.)
      fd = $fopen({tbdir, "/images/list.txt"}, "r");
      if (fd == 0) $fatal(1, "Can't read %s/images/list.txt", tbdir);
      while ($fgets(line, fd)) if ($sscanf(line, "%s %d %d", name, np, ns) == 3) begin
         files.push_back(name); want_pixels.push_back(np); want_sum.push_back(ns);
      end
      $fclose(fd);

      phase = 1;
      do_reset();
      foreach (files[i]) if (want_pixels[i] != 0) begin
         load(files[i]);
         pixels = 0; sum = 0;
         send();
         for (n = 0; n < 100000 && !(out_w != 0 && pixels == out_w * out_h); n++) @(negedge clk);
         repeat (100) @(negedge clk);
         if ($test$plusargs("record")) $display("%s %0d %0d", files[i], pixels, sum);
         else if (pixels != want_pixels[i] || sum != want_sum[i]) begin
            errors++;
            $display("IMAGE %s: %0d pixels, checksum %0d; the original's %0d, %0d", files[i], pixels, sum,
                     want_pixels[i], want_sum[i]);
         end
         images++; total_pixels += pixels;
      end
      if ($test$plusargs("record")) $finish;

      // Phase 2: RANDOM cycles of random traffic (the consumer's rate changing every 1,000 cycles; a reset a third of
      // the way, with a block arriving), then
      // the power workload: POWER cycles of steady decoding.
      phase = 2;
      model_reset();
      do_reset();
      stall_pm = 2; odd_pct = 35; dense_pct = 25; max_mcus = 6; max_idle = 2000;
      for (cycles = 0; cycles < RANDOM + POWER; cycles++) begin
         if (cycles < RANDOM && cycles % 1000 == 0) px_pct = urand(3) == 0 ? 100 : 20 + urand(80);
         if (cycles >= RANDOM / 3 && p2_resets == 0 && s_valid) begin reset_left = 3; p2_resets++; end  // (Mid-traffic.)
         reset = reset_left > 0;
         if (cycles == RANDOM) begin
            px_pct = 90; stall_pm = 0; stall_left = 0; odd_pct = 0; dense_pct = 5; max_mcus = 24; max_idle = 140;
            if ($value$plusargs("vcd=%s", vcd)) begin
               $dumpfile(vcd);
               if ($test$plusargs("vcdall")) $dumpvars(0, dut); else $dumpvars(1, dut);
            end
         end
         if (reset) begin reset_left--; model_reset(); end else step();
         @(negedge clk);
      end
      if (errors == 0)
         $display("PASS images=%0d pixels=%0d p2_images=%0d p2_pixels=%0d p2_resets=%0d cycles=%0d", images, total_pixels,
                  p2_images, px_pixels, p2_resets, cycles);
      else $display("FAIL %0d mismatches", errors);
      $finish;
   end
endmodule

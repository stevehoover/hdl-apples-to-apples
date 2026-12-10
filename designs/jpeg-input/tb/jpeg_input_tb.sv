// Testbench for drop-in jpeg_input implementations (../SPEC.md). Every jpeg_input instance (the implementation's)
// is compared every cycle with the original by a bound checker (jpeg_input_check.sv). Two phases:
//   1. In the host: the unmodified core_jpeg decodes the test images, one after another, with random input gaps and
//      output back-pressure, and each image's pixels must match the original's (images/list.txt).
//   2. Standalone ("dut"): the images, images with FF C0 in their frame header, truncated images and random bytes,
//      with random input gaps and random back-pressure on each output stream. The power workload (+vcd=<file>; +vcdall for all signals).
// Inputs change at falling edges. +record prints images/list.txt's content instead of checking it.
// Ends with "PASS ..." or "FAIL ...".
`timescale 1ns/1ps
module jpeg_input_tb;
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

   // The input stream (AXI-Stream: 32-bit words of 4 bytes, little-endian, strobes for a final partial word), to
   // the host in phase 1 and the standalone instance in phase 2. Data is 0 when not valid.
   int phase;
   logic in_valid = 0, in_last = 0;
   logic [31:0] in_data = 0;
   logic [3:0] in_strb = 0;
   logic core_accept, dut_accept;
   wire in_accept = phase == 1 ? core_accept : dut_accept;

   // ------------------------------------------------------------------------------------------------------------
   // Phase 1: the host.
   logic out_accept;
   logic out_valid;
   logic [15:0] out_w, out_h, out_x, out_y;
   logic [7:0] out_r, out_g, out_b;
   jpeg_core core (
      .clk_i(clk), .rst_i(reset), .inport_valid_i(in_valid && phase == 1), .inport_data_i(in_data),
      .inport_strb_i(in_strb), .inport_last_i(in_last), .outport_accept_i(out_accept),
      .inport_accept_o(core_accept), .outport_valid_o(out_valid), .outport_width_o(out_w), .outport_height_o(out_h),
      .outport_pixel_x_o(out_x), .outport_pixel_y_o(out_y), .outport_pixel_r_o(out_r), .outport_pixel_g_o(out_g),
      .outport_pixel_b_o(out_b), .idle_o());
   // Of the current image: pixels received and their checksum. (After an image's last block, the core goes on
   // emitting blocks beyond its bounds until the next image starts; a consumer ignores them.)
   int unsigned pixels, sum;
   always @(posedge clk) if (phase == 1 && out_valid && out_accept && out_x < out_w && out_y < out_h) begin
      if ($test$plusargs("pixels")) $display("pixel %0d %0d %0d %0d %0d", out_x, out_y, out_r, out_g, out_b);
      pixels++;
      sum = (sum ^ {out_x, out_y}) * 32'h0100_0193 + {out_r, out_g, out_b};
   end

   // ------------------------------------------------------------------------------------------------------------
   // Phase 2: standalone, with random back-pressure on each output stream.
   logic dqt_accept, dht_accept, data_accept;
   wire dqt_valid, dqt_last, dht_valid, dht_last, data_valid, data_last, img_start, img_end;
   wire [7:0] dqt_data, dht_data, data_data;
   wire [15:0] img_width, img_height;
   wire [1:0] img_mode, img_y, img_cb, img_cr;
   jpeg_input dut (
      .clk_i(clk), .rst_i(reset), .inport_valid_i(in_valid && phase == 2), .inport_data_i(in_data),
      .inport_strb_i(in_strb), .inport_last_i(in_last), .dqt_cfg_accept_i(dqt_accept),
      .dht_cfg_accept_i(dht_accept), .data_accept_i(data_accept), .inport_accept_o(dut_accept),
      .img_start_o(img_start), .img_end_o(img_end), .img_width_o(img_width), .img_height_o(img_height),
      .img_mode_o(img_mode), .img_dqt_table_y_o(img_y), .img_dqt_table_cb_o(img_cb), .img_dqt_table_cr_o(img_cr),
      .dqt_cfg_valid_o(dqt_valid), .dqt_cfg_data_o(dqt_data), .dqt_cfg_last_o(dqt_last),
      .dht_cfg_valid_o(dht_valid), .dht_cfg_data_o(dht_data), .dht_cfg_last_o(dht_last),
      .data_valid_o(data_valid), .data_data_o(data_data), .data_last_o(data_last));
   int accept_pct, gap_pct;  // Chance per cycle of each output stream accepting / of a gap before an input word.
   always @(negedge clk) begin
      dqt_accept <= urand(100) < accept_pct;
      dht_accept <= urand(100) < accept_pct;
      data_accept <= urand(100) < accept_pct;
      out_accept <= urand(100) < accept_pct;
   end

   // ------------------------------------------------------------------------------------------------------------
   // Streams. (Module scope: Verilator loses an initial block's local variables across its timing controls.)
   logic [7:0] bytes [$];
   int fd, c, w, b, nwords, streams, cycles, stuck;
   logic [31:0] word;
   logic [3:0] strb;
   string tbdir, name, line;
   task automatic load(string file);
      bytes.delete();
      fd = $fopen({tbdir, "/images/", file}, "rb");
      if (fd == 0) $fatal(1, "Can't read %s/images/%s", tbdir, file);
      while ((c = $fgetc(fd)) != -1) bytes.push_back(c[7:0]);
      $fclose(fd);
   endtask
   task automatic send(logic last);  // bytes, holding each word until it's accepted, with last on the final one if
      // asked. (The original takes a word with last to end at its first byte: images end at their EOI marker instead.)
      nwords = (bytes.size() + 3) / 4;
      for (w = 0; w < nwords; w++) begin
         while (urand(100) < gap_pct) @(negedge clk);
         word = 0; strb = 0;
         for (b = 0; b < 4; b++) if (4 * w + b < bytes.size()) begin word[8 * b +: 8] = bytes[4 * w + b]; strb[b] = 1; end
         in_valid = 1; in_data = word; in_strb = strb; in_last = last && w == nwords - 1;
         #1 for (stuck = 0; !in_accept; stuck++) begin  // (Accepted at the next rising edge.)
            if (stuck == 100000) begin $display("FAIL input not accepted for 100000 cycles"); $finish; end
            @(negedge clk); #1;
         end
         @(negedge clk);
         in_valid = 0; in_data = 0; in_strb = 0; in_last = 0;
      end
      streams++;
   endtask
   task automatic do_reset();
      @(negedge clk) reset = 1;
      repeat (3) @(negedge clk);
      reset = 0;
   endtask

   // Images: list.txt lines "<file> <pixels> <checksum>"; pixels 0 for those the core can't decode (progressive).
   string files [$];
   int unsigned want_pixels [$], want_sum [$];
   int unsigned np, ns, images, total_pixels, i, j, n;
   string vcd;
   initial begin
      if (!$value$plusargs("tbdir=%s", tbdir)) tbdir = "tb";
      fd = $fopen({tbdir, "/images/list.txt"}, "r");
      if (fd == 0) $fatal(1, "Can't read %s/images/list.txt", tbdir);
      while ($fgets(line, fd)) if ($sscanf(line, "%s %d %d", name, np, ns) == 3) begin
         files.push_back(name); want_pixels.push_back(np); want_sum.push_back(ns);
      end
      $fclose(fd);

      // Phase 1.
      phase = 1; accept_pct = 70; gap_pct = 20;
      void'($value$plusargs("accept=%d", accept_pct)); void'($value$plusargs("gap=%d", gap_pct));
      do_reset();
      foreach (files[i]) if (want_pixels[i] != 0) begin
         load(files[i]);
         pixels = 0; sum = 0;
         send(0);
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

      // Phase 2: each image at three back-pressure rates, then truncated, then random bytes (with markers).
      phase = 2;
      if ($value$plusargs("vcd=%s", vcd)) begin
         $dumpfile(vcd);
         if ($test$plusargs("vcdall")) $dumpvars(0, dut); else $dumpvars(1, dut);
      end
      do_reset();
      cycles = 0;
      fork forever @(negedge clk) cycles++; join_none
      for (j = 0; j < 3; j++) begin
         accept_pct = j == 0 ? 100 : j == 1 ? 60 : 15;
         gap_pct = j == 0 ? 0 : j == 1 ? 20 : 60;
         foreach (files[i]) begin load(files[i]); send(0); end
      end
      accept_pct = 50; gap_pct = 30;
      // Each image with an FF C0 inside its SOF0 segment's body (at the precision byte, then in the height), which
      // the original treats as a new SOF0 marker while still counting the segment's bytes.
      foreach (files[i]) for (j = 0; j < 2; j++) begin
         load(files[i]);
         for (n = 0; n + 1 < bytes.size() && !(bytes[n] == 8'hFF && bytes[n + 1] == 8'hC0); n++);
         if (n + 7 < bytes.size()) begin bytes[n + 4 + j] = 8'hFF; bytes[n + 5 + j] = 8'hC0; send(0); end
      end
      foreach (files[i]) begin
         load(files[i]);
         n = 1 + urand(bytes.size() - 1);  // (Ends with "last" mid-segment.)
         while (bytes.size() > n) void'(bytes.pop_back());
         send(1);
      end
      for (j = 0; j < 40; j++) begin
         if (j % 10 == 0) do_reset();
         bytes.delete();
         n = 16 + urand(400);
         for (i = 0; i < n; i++) begin
            c = urand(100);
            bytes.push_back(c < 30 ? 8'hFF : c < 50 ? {4'hC + 2'(urand(4)), 4'(urand(16))} : 8'(rand32()));
         end
         send(urand(2));
      end
      repeat (5) @(negedge clk);
      if ($test$plusargs("record")) $finish;
      if (errors == 0)
         $display("PASS images=%0d pixels=%0d streams=%0d cycles=%0d", images, total_pixels, streams, cycles);
      else $display("FAIL %0d mismatches", errors);
      $finish;
   end
endmodule

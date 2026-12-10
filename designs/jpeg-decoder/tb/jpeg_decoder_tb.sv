// Testbench for drop-in jpeg_core implementations (../SPEC.md). The implementation ("dut") and the original decoder
// (renamed, jpeg_core_ref.v: "golden") run side by side on the same inputs, and their outputs are compared every
// cycle. Three phases:
//   1. The test images, one after another, with random input gaps and output back-pressure; each image's pixels must
//      also match the original's recorded decode (images/list.txt).
//   2. Malformed streams, each followed by a reset: the images with FF C0 inside their frame headers, truncated
//      images (ending with "last"), the progressive image (which the decoder can't decode), and random bytes rich in
//      markers. A stream the decoder stops accepting (as the original may) is abandoned.
//   3. The power workload (+vcd=<file>; +vcdall for all signals): the images again, at full rate (no input gaps or
//      back-pressure), so the decoder is as busy as it can be.
// Inputs change at falling edges. Ends with "PASS ..." or "FAIL ...".
`timescale 1ns/1ps
module jpeg_decoder_tb;
   logic clk = 0, reset = 1;
   always #5 clk = ~clk;

   // Deterministic pseudo-random numbers (xorshift), independent of the simulator.
   logic [31:0] rng = 32'h1234_5678;
   function automatic int unsigned rand32();
      rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5;
      return rng;
   endfunction
   function automatic int unsigned urand(int unsigned n); return rand32() % n; endfunction

   // The input stream (AXI-Stream: 32-bit words of 4 bytes, little-endian, strobes for a final partial word; data 0
   // when not valid) and the output back-pressure, shared by both decoders.
   logic in_valid = 0, in_last = 0, out_accept = 0;
   logic [31:0] in_data = 0;
   logic [3:0] in_strb = 0;
   int accept_pct, gap_pct;  // Chance per cycle of accepting an output / of a gap before an input word.
   always @(negedge clk) out_accept <= urand(100) < accept_pct;

   // The two decoders.
   logic d_in_accept, d_out_valid, d_idle, g_in_accept, g_out_valid, g_idle;
   logic [15:0] d_w, d_h, d_x, d_y, g_w, g_h, g_x, g_y;
   logic [7:0] d_r, d_g, d_b, g_r, g_g, g_b;
   jpeg_core dut (
      .clk_i(clk), .rst_i(reset), .inport_valid_i(in_valid), .inport_data_i(in_data), .inport_strb_i(in_strb),
      .inport_last_i(in_last), .outport_accept_i(out_accept), .inport_accept_o(d_in_accept),
      .outport_valid_o(d_out_valid), .outport_width_o(d_w), .outport_height_o(d_h), .outport_pixel_x_o(d_x),
      .outport_pixel_y_o(d_y), .outport_pixel_r_o(d_r), .outport_pixel_g_o(d_g), .outport_pixel_b_o(d_b),
      .idle_o(d_idle));
   ref_jpeg_core golden (
      .clk_i(clk), .rst_i(reset), .inport_valid_i(in_valid), .inport_data_i(in_data), .inport_strb_i(in_strb),
      .inport_last_i(in_last), .outport_accept_i(out_accept), .inport_accept_o(g_in_accept),
      .outport_valid_o(g_out_valid), .outport_width_o(g_w), .outport_height_o(g_h), .outport_pixel_x_o(g_x),
      .outport_pixel_y_o(g_y), .outport_pixel_r_o(g_r), .outport_pixel_g_o(g_g), .outport_pixel_b_o(g_b),
      .idle_o(g_idle));

   // Equivalence, at every cycle's end after reset: outport_valid_o and idle_o always; inport_accept_o when
   // inport_valid_i is 1; the pixel outputs when outport_valid_o is 1.
   int errors;
   longint unsigned cyc;
   always @(posedge clk) begin
      cyc++;
      if (!reset && (d_out_valid !== g_out_valid || d_idle !== g_idle || in_valid && d_in_accept !== g_in_accept ||
                     g_out_valid && {d_w, d_h, d_x, d_y, d_r, d_g, d_b} !== {g_w, g_h, g_x, g_y, g_r, g_g, g_b})) begin
         errors++;
         if (errors <= 10)
            $display("MISMATCH at cycle %0d: valid %b idle %b accept %b pixel %0d,%0d of %0dx%0d = %h%h%h; the original's %b %b %b %0d,%0d of %0dx%0d = %h%h%h",
                     cyc, d_out_valid, d_idle, d_in_accept, d_x, d_y, d_w, d_h, d_r, d_g, d_b,
                     g_out_valid, g_idle, g_in_accept, g_x, g_y, g_w, g_h, g_r, g_g, g_b);
      end
   end

   // Of the current image: pixels received and their checksum. (After an image's last block, the decoder goes on
   // emitting blocks beyond its bounds until the next image starts; a consumer ignores them.)
   int unsigned pixels, sum;
   always @(posedge clk) if (d_out_valid && out_accept && d_x < d_w && d_y < d_h) begin
      pixels++;
      sum = (sum ^ {d_x, d_y}) * 32'h0100_0193 + {d_r, d_g, d_b};
   end

   // ------------------------------------------------------------------------------------------------------------
   // Streams. (Module scope: Verilator loses an initial block's local variables across its timing controls.)
   logic [7:0] bytes [$];
   int fd, c, w, b, nwords, streams, abandoned, stuck;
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
   // Send bytes, holding each word until it's accepted, with last on the final one if asked (the decoder takes a
   // word with last to end at its first byte: images end at their EOI marker instead). A stream not accepted for
   // 5,000 cycles is abandoned (stuck = 1).
   task automatic send(logic last);
      nwords = (bytes.size() + 3) / 4;
      stuck = 0;
      for (w = 0; w < nwords && !stuck; w++) begin
         while (urand(100) < gap_pct) @(negedge clk);
         word = 0; strb = 0;
         for (b = 0; b < 4; b++) if (4 * w + b < bytes.size()) begin word[8 * b +: 8] = bytes[4 * w + b]; strb[b] = 1; end
         in_valid = 1; in_data = word; in_strb = strb; in_last = last && w == nwords - 1;
         #1 for (c = 0; !g_in_accept && !stuck; c++) begin  // (Accepted at the next rising edge.)
            if (c == 5000) stuck = 1;
            else begin @(negedge clk); #1; end
         end
         @(negedge clk);
         in_valid = 0; in_data = 0; in_strb = 0; in_last = 0;
      end
      streams++;
      abandoned += stuck;
   endtask
   task automatic do_reset();
      @(negedge clk) reset = 1;
      repeat (3) @(negedge clk);
      reset = 0;
   endtask
   // Wait for an image's pixels (or 100,000 cycles), then 100 more cycles.
   task automatic finish_image();
      for (c = 0; c < 100000 && !(d_w != 0 && pixels == d_w * d_h); c++) @(negedge clk);
      repeat (100) @(negedge clk);
   endtask

   // Images: list.txt lines "<file> <pixels> <checksum>"; pixels 0 for those the decoder can't decode (progressive).
   string files [$];
   int unsigned want_pixels [$], want_sum [$];
   int unsigned np, ns, images, total_pixels, i, j, n;
   initial begin
      if (!$value$plusargs("tbdir=%s", tbdir)) tbdir = "tb";
      fd = $fopen({tbdir, "/images/list.txt"}, "r");
      if (fd == 0) $fatal(1, "Can't read %s/images/list.txt", tbdir);
      while ($fgets(line, fd)) if ($sscanf(line, "%s %d %d", name, np, ns) == 3) begin
         files.push_back(name); want_pixels.push_back(np); want_sum.push_back(ns);
      end
      $fclose(fd);

      // Phase 1: the images.
      accept_pct = 70; gap_pct = 20;
      do_reset();
      foreach (files[i]) if (want_pixels[i] != 0) begin
         load(files[i]);
         pixels = 0; sum = 0;
         send(0);
         finish_image();
         if (pixels != want_pixels[i] || sum != want_sum[i]) begin
            errors++;
            $display("IMAGE %s: %0d pixels, checksum %0d; the original's %0d, %0d", files[i], pixels, sum,
                     want_pixels[i], want_sum[i]);
         end
         images++; total_pixels += pixels;
      end

      // Phase 2: malformed streams, each followed by a reset.
      accept_pct = 50; gap_pct = 30;
      foreach (files[i]) for (j = 0; j < 2; j++) begin  // FF C0 inside the frame header (precision, height).
         load(files[i]);
         for (n = 0; n + 1 < bytes.size() && !(bytes[n] == 8'hFF && bytes[n + 1] == 8'hC0); n++);
         if (n + 7 < bytes.size()) begin
            bytes[n + 4 + j] = 8'hFF; bytes[n + 5 + j] = 8'hC0;
            send(0); repeat (2000) @(negedge clk); do_reset();
         end
      end
      foreach (files[i]) begin  // Truncated, ending with last mid-segment (and the progressive image whole).
         load(files[i]);
         if (want_pixels[i] != 0) begin
            n = 1 + urand(bytes.size() - 1);
            while (bytes.size() > n) void'(bytes.pop_back());
         end
         send(1); repeat (2000) @(negedge clk); do_reset();
      end
      for (j = 0; j < 20; j++) begin  // Random bytes, rich in markers.
         bytes.delete();
         n = 16 + urand(400);
         for (i = 0; i < n; i++) begin
            c = urand(100);
            bytes.push_back(c < 30 ? 8'hFF : c < 50 ? {4'hC + 2'(urand(4)), 4'(urand(16))} : 8'(rand32()));
         end
         send(urand(2)); repeat (500) @(negedge clk); do_reset();
      end

      // Phase 3: the power workload, the images at full rate.
      if ($value$plusargs("vcd=%s", vcd)) begin
         $dumpfile(vcd);
         if ($test$plusargs("vcdall")) $dumpvars(0, dut); else $dumpvars(1, dut);
      end
      accept_pct = 100; gap_pct = 0;
      foreach (files[i]) if (want_pixels[i] != 0) begin
         load(files[i]); pixels = 0; send(0); finish_image();
      end

      if (errors == 0)
         $display("PASS images=%0d pixels=%0d streams=%0d abandoned=%0d cycles=%0d", images, total_pixels, streams,
                  abandoned, cyc);
      else $display("FAIL %0d mismatches", errors);
      $finish;
   end
endmodule

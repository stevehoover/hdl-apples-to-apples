// Testbench for drop-in jpeg_idct_x and jpeg_idct_y implementations (../SPEC.md). Every instance of either (the
// implementation's) is compared every cycle with the original by a bound checker (jpeg_idct_check.sv). Two phases:
//   1. In the host: the unmodified core_jpeg decodes the test images (as in ../../jpeg-input), with random input gaps
//      and output back-pressure, and each image's pixels must match the original's (images/list.txt).
//   2. Standalone ("dut", ../jpeg_idct_pair.sv: both modules): rows of coefficients (eight consecutive cycles,
//      inport_idx_i 0-7) with random gaps between them, during which, as from the host, the index is 0 and the data
//      arbitrary; occasional image starts; and a reset, which abandons rows in flight (rows start again at index 0).
//      Coefficients range widely enough that the original's 32-bit arithmetic wraps. Its last 10,000 cycles are the
//      power workload (+vcd=<file>; +vcdall for all signals).
// Inputs change at falling edges. Ends with "PASS ..." or "FAIL ...".
`timescale 1ns/1ps
module jpeg_idct_tb;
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
   always @(posedge clk) if (out_valid && out_accept && out_x < out_w && out_y < out_h) begin
      pixels++;
      sum = (sum ^ {out_x, out_y}) * 32'h0100_0193 + {out_r, out_g, out_b};
   end
   always @(negedge clk) out_accept <= urand(100) < 70;

   // ------------------------------------------------------------------------------------------------------------
   // Phase 2: both modules standalone, each fed its own rows.
   logic x_start = 0, x_valid = 0, y_start = 0, y_valid = 0;
   logic [15:0] x_d [4];
   logic [31:0] y_d [4];
   logic [2:0] x_idx = 0, y_idx = 0;
   wire x_ovalid, y_ovalid;
   wire [31:0] x_odata, y_odata;
   wire [5:0] x_oidx, y_oidx;
   jpeg_idct_pair dut (
      .clk_i(clk), .rst_i(reset),
      .x_img_start_i(x_start), .x_img_end_i(1'b0), .x_inport_valid_i(x_valid), .x_inport_data0_i(x_d[0]),
      .x_inport_data1_i(x_d[1]), .x_inport_data2_i(x_d[2]), .x_inport_data3_i(x_d[3]), .x_inport_idx_i(x_idx),
      .x_outport_valid_o(x_ovalid), .x_outport_data_o(x_odata), .x_outport_idx_o(x_oidx),
      .y_img_start_i(y_start), .y_img_end_i(1'b0), .y_inport_valid_i(y_valid), .y_inport_data0_i(y_d[0]),
      .y_inport_data1_i(y_d[1]), .y_inport_data2_i(y_d[2]), .y_inport_data3_i(y_d[3]), .y_inport_idx_i(y_idx),
      .y_outport_valid_o(y_ovalid), .y_outport_data_o(y_odata), .y_outport_idx_o(y_oidx));
   // Coefficients: x's are any 16-bit value (often small); y's are in the range of x's outputs (|v| < 2^17).
   function automatic logic [15:0] x_coef(); return urand(2) ? 16'(rand32()) : 16'($signed(urand(512)) - 256); endfunction
   function automatic logic [31:0] y_coef(); return 32'($signed(urand(1 << 18)) - (1 << 17)); endfunction
   int x_rows, y_rows, cycles, n, gap;  // (Module scope: Verilator loses an initial block's local variables.)
   initial forever begin : x_feed  // Rows, gaps and image starts, for as long as phase 2 runs.
      @(negedge clk);
      if (!reset && phase == 2) begin
         gap = urand(4) == 0 ? urand(20) : 0;
         repeat (gap) begin x_valid = 0; x_idx = 0; foreach (x_d[i]) x_d[i] = rand32(); @(negedge clk); end
         if (urand(200) == 0) begin  // An image start, with no row in flight.
            x_valid = 0; x_idx = 0; repeat (12) @(negedge clk);
            x_start = 1; repeat (1 + urand(4)) @(negedge clk); x_start = 0;
         end
         for (int k = 0; k < 8 && !reset; k++) begin  // (A reset abandons the row, as in the host.)
            x_valid = 1; x_idx = k; foreach (x_d[i]) x_d[i] = x_coef();
            if (k < 7) @(negedge clk);
         end
         if (reset) begin x_valid = 0; x_idx = 0; end
         else x_rows++;
      end else begin x_valid = 0; x_idx = 0; end
   end
   initial forever begin : y_feed
      @(negedge clk);
      if (!reset && phase == 2) begin
         repeat (urand(4) == 0 ? urand(20) : 0) begin y_valid = 0; y_idx = 0; foreach (y_d[i]) y_d[i] = rand32(); @(negedge clk); end
         if (urand(200) == 0) begin
            y_valid = 0; y_idx = 0; repeat (12) @(negedge clk);
            y_start = 1; repeat (1 + urand(4)) @(negedge clk); y_start = 0;
         end
         for (int k = 0; k < 8 && !reset; k++) begin  // (A reset abandons the row, as in the host.)
            y_valid = 1; y_idx = k; foreach (y_d[i]) y_d[i] = y_coef();
            if (k < 7) @(negedge clk);
         end
         if (reset) begin y_valid = 0; y_idx = 0; end
         else y_rows++;
      end else begin y_valid = 0; y_idx = 0; end
   end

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
   int unsigned np, ns, images, total_pixels;
   initial begin
      if (!$value$plusargs("tbdir=%s", tbdir)) tbdir = "tb";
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
         if (pixels != want_pixels[i] || sum != want_sum[i]) begin
            errors++;
            $display("IMAGE %s: %0d pixels, checksum %0d; the original's %0d, %0d", files[i], pixels, sum,
                     want_pixels[i], want_sum[i]);
         end
         images++; total_pixels += pixels;
      end

      phase = 2;
      do_reset();
      x_rows = 0; y_rows = 0;
      for (cycles = 0; cycles < 40000; cycles++) begin
         if (cycles == 20000) do_reset();  // (A reset mid-traffic.)
         if (cycles == 30000 && $value$plusargs("vcd=%s", vcd)) begin  // (The last 10,000 cycles: the power workload.)
            $dumpfile(vcd);
            if ($test$plusargs("vcdall")) $dumpvars(0, dut); else $dumpvars(1, dut);
         end
         @(negedge clk);
      end
      phase = 3; repeat (20) @(negedge clk);
      if (errors == 0)
         $display("PASS images=%0d pixels=%0d x_rows=%0d y_rows=%0d cycles=%0d", images, total_pixels, x_rows, y_rows,
                  cycles);
      else $display("FAIL %0d mismatches", errors);
      $finish;
   end
endmodule

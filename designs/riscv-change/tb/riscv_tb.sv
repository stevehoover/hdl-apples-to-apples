// Self-checking testbench for the riscv-change design (../SPEC.md; step 5): the riscv design's testbench
// (../../riscv/tb/riscv_tb.sv) with data-memory wait states. Runs each program in programs/list.txt from reset, with
// the instruction and data memories (16 KiB each, loaded with the same image) modeled here, until the program
// stores its result to TOHOST (a store completes in a cycle with dmem_ready). Checks the result and, where list.txt
// gives one, the cycle count. Ends with "PASS ..." or "FAIL ...". +tbdir=<dir> locates programs/; +vcd=<file> dumps
// the DUT's ports (with +vcdall, all its signals) while the last program (the benchmark, the power workload) runs.
`timescale 1ns/1ps
module riscv_tb;
   localparam logic [31:0] TOHOST = 32'hFFFF_FFF0;
   localparam int WORDS = 4096, TIMEOUT = 100000;
   logic clk = 0, reset = 1;
   always #5 clk = ~clk;

   logic [31:0] imem_addr, imem_data, dmem_addr, dmem_wdata, dmem_rdata;
   logic [3:0] dmem_wstrb;
   logic dmem_ready;
   riscv_dut dut (.*);

   // dmem_ready: a pseudo-random sequence restarted by each program's reset (so cycle counts are exact), ready in
   // about 3/4 of cycles and otherwise not ready for runs of 1-3 cycles.
   logic [15:0] lfsr;
   logic [1:0] waits;  // Not-ready cycles left.
   assign dmem_ready = waits == 0;
   always @(posedge clk)
      if (reset) begin
         lfsr <= 16'hACE1;
         waits <= 0;
      end else begin
         lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
         if (waits != 0) waits <= waits - 1;
         else if (lfsr[3:0] < 3) waits <= lfsr[5:4] == 3 ? 1 : lfsr[5:4] + 1;  // (P = 3/16; 1, 2, 3 or 1 cycles.)
      end

   logic [31:0] imem [WORDS], dmem [WORDS];
   assign imem_data = imem[imem_addr[13:2]];
   assign dmem_rdata = dmem_ready ? dmem[dmem_addr[13:2]] : 'x;
   always @(posedge clk)
      if (!reset && dmem_ready && dmem_addr[31:14] == 0)
         for (int b = 0; b < 4; b++)
            if (dmem_wstrb[b]) dmem[dmem_addr[13:2]][8*b +: 8] <= dmem_wdata[8*b +: 8];

   string dir, name, vcd;
   int fd, expected, cycles, failures = 0, programs = 0;
   logic [31:0] result;
   logic done;
   initial begin
      if (!$value$plusargs("tbdir=%s", dir)) dir = "designs/riscv-change/tb";
      fd = $fopen({dir, "/programs/list.txt"}, "r");
      if (fd == 0) begin $display("FAIL: can't open %s/programs/list.txt", dir); $finish; end
      while ($fscanf(fd, "%s %d", name, expected) == 2) begin
         reset = 1;
         foreach (imem[i]) begin imem[i] = 0; dmem[i] = 0; end
         $readmemh({dir, "/programs/", name, ".hex"}, imem);
         $readmemh({dir, "/programs/", name, ".hex"}, dmem);
         if (name == "bench" && $value$plusargs("vcd=%s", vcd)) begin
            $dumpfile(vcd);
            if ($test$plusargs("vcdall")) $dumpvars(0, dut); else $dumpvars(1, dut);
         end
         repeat (5) @(posedge clk);  // (The spec's minimum.)
         reset <= 0;
         // Cycle n (from 1) is the nth cycle after reset; sample the DUT's outputs mid-cycle.
         done = 0;
         for (cycles = 0; !done && cycles < TIMEOUT; ) begin
            @(negedge clk);
            cycles++;
            done = dmem_ready && dmem_wstrb != 0 && dmem_addr == TOHOST;
         end
         result = done ? dmem_wdata : 'x;
         programs++;
         if (result !== 1) begin
            failures++;
            if (!done) $display("program %s FAIL: timeout", name);
            else $display("program %s FAIL: result %0d (test %0d failed)", name, result, result >> 1);
         end else if (expected != 0 && cycles != expected) begin
            failures++;
            $display("program %s FAIL: cycles=%0d, expected %0d", name, cycles, expected);
         end else $display("program %s PASS cycles=%0d", name, cycles);
         @(posedge clk);
      end
      if (failures == 0) $display("PASS programs=%0d bench_cycles=%0d", programs, cycles);
      else $display("FAIL %0d of %0d programs", failures, programs);
      $finish;
   end
endmodule

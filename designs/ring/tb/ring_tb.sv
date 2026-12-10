// Self-checking testbench for the ring (designs/ring/SPEC.md), shared by all implementations (via module ring_dut).
// Random valid/ready traffic at increasing loads, checked cycle-by-cycle against a behavioral reference model.
// Ends with "PASS ..." or "FAIL ...". +vcd=<file> dumps the DUT's ports (with +vcdall, all its
// signals: for gate-level power analysis).
`timescale 1ns/1ps
module ring_tb;
   localparam int N = 4, DW = 2, W = 16, CYCLES_PER_LOAD = 1000;
   localparam int LOADS[4] = '{10, 30, 60, 100};  // Percent of cycles each producer offers a new packet.

   logic clk = 0, reset = 1;
   logic [N-1:0] in_valid = '0, in_ready, out_valid;
   logic [N*DW-1:0] in_dest = '0;
   logic [N*W-1:0] in_data = '0, out_data;
   ring_dut dut (.*);
   always #5 clk = ~clk;
   initial begin
      string vcd;
      if ($value$plusargs("vcd=%s", vcd)) begin
         $dumpfile(vcd);
         if ($test$plusargs("vcdall")) $dumpvars(0, dut); else $dumpvars(1, dut);
      end
   end

   // Reference model state: the ring register written by each stop.
   logic [N-1:0] m_valid;
   logic [DW-1:0] m_dest[N];
   logic [W-1:0] m_data[N];

   // The model's view of stop i this cycle.
   function automatic void stop(input int i, output logic up, valid, exit, output logic [DW-1:0] dest,
                                output logic [W-1:0] data);
      int u = (i + N - 1) % N;
      up = m_valid[u];
      valid = up || in_valid[i];
      dest = up ? m_dest[u] : in_dest[i*DW +: DW];
      data = up ? m_data[u] : in_data[i*W +: W];
      exit = valid && dest == DW'(i);
   endfunction

   // Inputs change just after each rising edge; outputs are checked mid-cycle, before the next edge consumes them.
   int cyc = 0, errors = 0, accepted = 0, delivered = 0;
   logic [N-1:0] take;  // Producers hold a packet until it is accepted (or on reset).
   always @(negedge clk) begin
      logic up, valid, exit;
      logic [DW-1:0] dest;
      logic [W-1:0] data;
      for (int i = 0; i < N; i++) begin
         stop(i, up, valid, exit, dest, data);
         take[i] = reset || ! in_valid[i] || ! up;
         if (! reset) begin
            if (in_ready[i] !== ! up || out_valid[i] !== exit || (exit && out_data[i*W +: W] !== data)) begin
               errors++;
               if (errors <= 10)
                  $display("Mismatch: cycle %0d, stop %0d: in_ready=%b out_valid=%b out_data=%h; expected %b %b %h",
                           cyc, i, in_ready[i], out_valid[i], out_data[i*W +: W], ! up, exit, data);
            end
            accepted += int'(in_valid[i] && ! up);
            delivered += int'(exit);
         end
      end
   end

   // Advance the model, and drive new inputs. Offering stops after 4 loads; the last 4N cycles drain the ring.
   always @(posedge clk) begin
      logic up, valid, exit;
      logic [DW-1:0] dest;
      logic [W-1:0] data;
      for (int i = 0; i < N; i++) begin
         stop(i, up, valid, exit, dest, data);
         m_valid[i] <= ! reset && valid && ! exit;
         m_dest[i] <= dest;
         m_data[i] <= data;
         if (take[i]) begin
            in_valid[i] <= cyc >= 4 && cyc < 4 * CYCLES_PER_LOAD &&
                           $urandom_range(99) < LOADS[(cyc / CYCLES_PER_LOAD) % 4];
            in_dest[i*DW +: DW] <= DW'($urandom);
            in_data[i*W +: W] <= W'($urandom);
         end
      end
      cyc++;
      reset <= cyc < 4;
      if (cyc == 4 * CYCLES_PER_LOAD + 4 * N) begin
         if (accepted != delivered) errors++;
         $display("%s: %0d cycles, %0d packets accepted, %0d delivered, %0d errors",
                  errors == 0 ? "PASS" : "FAIL", cyc, accepted, delivered, errors);
         $finish;
      end
   end
endmodule

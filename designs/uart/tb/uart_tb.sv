// Self-checking testbench for the UART (../SPEC.md): a behavioral model runs in lockstep with the DUT, and every
// output is compared every cycle. Phases (each from reset) cover configurations, host traffic with back-pressure,
// a skewed and glitchy serial line with injected errors, and loopback. Ends with "PASS ..." or "FAIL ...".
// +vcd=<file> dumps the DUT's ports (with +vcdall, all its signals) during the last phase (the power workload).
`timescale 1ns/1ps
module uart_tb;
   logic clk = 0, reset = 1;
   always #5 clk = ~clk;

   logic [15:0] divisor;
   logic [3:0] data_bits;
   logic [1:0] parity;
   logic stop_bits, tx_valid, tx_ready, txd, rxd, rx_valid, rx_parity_error, rx_framing_error, rx_ready, rx_overrun;
   logic [8:0] tx_data, rx_data;
   logic line_rxd, loopback;
   assign rxd = loopback ? txd : line_rxd;
   uart_dut dut (.*);

   // Deterministic pseudo-random numbers (xorshift), independent of the simulator.
   logic [31:0] rng = 32'h1234_5678;
   function automatic int unsigned rand32();
      rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5;
      return rng;
   endfunction
   function automatic int unsigned urand(int unsigned n); return rand32() % n; endfunction

   // ------------------------------------------------------------------------------------------------------------
   // Model (the spec, executably). State updates at clock edges, like the DUT's; outputs are functions of state.
   int presc;
   logic m_tick;
   assign m_tick = presc == divisor - 1;
   function automatic logic par_bit(logic [8:0] d);  // The transmitted parity bit for data d.
      logic x = 0;
      for (int i = 0; i < 9; i++) if (i < data_bits) x ^= d[i];
      return parity == 2 ? !x : x;
   endfunction
   // Transmitter.
   logic [8:0] txq [8]; int tx_head, tx_count;
   logic m_txd, tx_busy; int tx_sub, tx_idx, tx_nbits; logic tx_frame [13];
   // Receiver.
   logic s1, s2;
   logic [10:0] rxq [8]; int rx_head, rx_count;  // {framing_error, parity_error, data}
   logic rx_busy; int rx_sub, rx_idx; logic [2:0] rx_samples; logic [8:0] rx_d; logic rx_perr, m_overrun;
   // Statistics.
   int sent, received, overruns, parity_errors, framing_errors, false_starts;

   logic m_tx_ready, m_rx_valid;
   assign m_tx_ready = tx_count < 8;
   assign m_rx_valid = rx_count > 0;

   task automatic tx_start();  // Take the oldest entry and build its frame.
      logic [8:0] d = txq[tx_head];
      tx_head = (tx_head + 1) % 8; tx_count--;
      tx_nbits = 0;
      tx_frame[tx_nbits++] = 0;
      for (int i = 0; i < data_bits; i++) tx_frame[tx_nbits++] = d[i];
      if (parity != 0) tx_frame[tx_nbits++] = par_bit(d);
      tx_frame[tx_nbits++] = 1;
      if (stop_bits) tx_frame[tx_nbits++] = 1;
      tx_busy = 1; tx_idx = 0; tx_sub = 0; m_txd = 0;
      sent++;
   endtask

   always @(posedge clk) begin
      // Inputs sampled at this edge (as the DUT's flip-flops sample them).
      logic do_push, do_pop, tick, line, v;
      int start_tx_count, start_rx_count;
      if (reset) begin
         presc = 0; tx_head = 0; tx_count = 0; tx_busy = 0; m_txd = 1; rx_head = 0; rx_count = 0; rx_busy = 0;
         s1 = 1; s2 = 1; m_overrun = 0;
      end else begin
         tick = presc == divisor - 1;
         line = s2;
         start_tx_count = tx_count; start_rx_count = rx_count;
         do_push = tx_valid && start_tx_count < 8;
         do_pop = rx_ready && start_rx_count > 0;
         m_overrun = 0;
         // Transmitter, on ticks, using the FIFO as of the start of the cycle.
         if (tick) begin
            if (!tx_busy) begin
               if (start_tx_count > 0) tx_start();
            end else if (tx_sub == 15) begin
               if (tx_idx + 1 == tx_nbits) begin
                  if (start_tx_count > 0) tx_start(); else begin tx_busy = 0; m_txd = 1; end
               end else begin
                  tx_idx++; tx_sub = 0; m_txd = tx_frame[tx_idx];
               end
            end else tx_sub++;
         end
         // Receiver, on ticks.
         if (tick) begin
            if (!rx_busy) begin
               if (!line) begin rx_busy = 1; rx_sub = 0; rx_idx = 0; rx_d = 0; rx_perr = 0; end
            end else begin
               if (rx_sub == 15) begin rx_sub = 0; rx_idx++; end else rx_sub++;
               if (rx_sub >= 7 && rx_sub <= 9) rx_samples[rx_sub - 7] = line;
               if (rx_sub == 9) begin
                  v = (rx_samples[0] + rx_samples[1] + rx_samples[2]) >= 2;
                  if (rx_idx == 0) begin
                     if (v) begin rx_busy = 0; false_starts++; end  // A glitch, not a start bit.
                  end else if (rx_idx <= data_bits) begin
                     rx_d[rx_idx - 1] = v;
                  end else if (parity != 0 && rx_idx == data_bits + 1) begin
                     rx_perr = v != par_bit(rx_d);
                  end else begin  // The first stop bit: the frame is complete.
                     rx_busy = 0;
                     if (start_rx_count < 8) begin
                        rxq[(rx_head + start_rx_count) % 8] = {!v, rx_perr, rx_d};
                        rx_count++;
                        received++;
                        parity_errors += rx_perr;
                        framing_errors += !v;
                     end else begin
                        m_overrun = 1;
                        overruns++;
                     end
                  end
               end
            end
         end
         // FIFO writes and reads at the end of the cycle.
         if (do_push) begin txq[(tx_head + tx_count) % 8] = tx_data; tx_count++; end
         if (do_pop) begin rx_head = (rx_head + 1) % 8; rx_count--; end
         presc = tick ? 0 : presc + 1;
         s2 = s1; s1 = rxd;
      end
   end

   // ------------------------------------------------------------------------------------------------------------
   // Checking: compare at the falling edge, after the rising edge's updates.
   int errors, cycles;
   always @(negedge clk) if (!reset) begin
      cycles++;
      if (txd !== m_txd || tx_ready !== m_tx_ready || rx_valid !== m_rx_valid || rx_overrun !== m_overrun ||
          (m_rx_valid && {rx_framing_error, rx_parity_error, rx_data} !== rxq[rx_head])) begin
         errors++;
         if (errors <= 10)
            $display("MISMATCH at %0t: txd %b/%b tx_ready %b/%b rx_valid %b/%b rx_overrun %b/%b rx %h/%h", $time,
                     txd, m_txd, tx_ready, m_tx_ready, rx_valid, m_rx_valid, rx_overrun, m_overrun,
                     {rx_framing_error, rx_parity_error, rx_data}, m_rx_valid ? rxq[rx_head] : 11'h0);
      end
   end

   // ------------------------------------------------------------------------------------------------------------
   // Stimulus: host side (at rising edges, as nonblocking updates).
   int tx_rate, rx_rate;  // Chance per cycle of offering a byte (percent) / accepting one (per mille).
   always @(posedge clk) begin
      tx_valid <= urand(100) < tx_rate;
      tx_data <= rand32() & 9'h1ff;
      rx_ready <= urand(1000) < rx_rate;
   end

   // The serial line: frames at a skewed bit period, with idle gaps, glitches and injected errors.
   int skew_ppt;   // Bit-period skew, parts per thousand (may be negative).
   logic line_on;
   // (Module scope: Verilator loses an initial block's local variables across its timing controls.)
   int unsigned bit_cycles; int line_r; logic [8:0] line_d; logic line_p;
   task automatic line_hold(logic v, int unsigned n);
      line_rxd <= v;
      repeat (n) @(posedge clk);
   endtask
   initial begin
      line_rxd = 1;
      forever begin
         @(posedge clk);
         if (line_on) begin
            bit_cycles = 16 * divisor * (1000 + skew_ppt) / 1000;
            line_r = urand(100);
            if (line_r < 10) line_hold(0, 1 + urand(5 * divisor));     // A glitch on the idle line.
            else if (line_r < 30) line_hold(1, urand(40 * divisor));   // An idle gap.
            else begin                                                  // A frame.
               line_d = rand32();
               line_p = par_bit(line_d);
               if (urand(100) < 8) line_p = !line_p;                    // A parity error.
               line_hold(0, bit_cycles);
               for (int i = 0; i < data_bits; i++) line_hold(line_d[i], bit_cycles);
               if (parity != 0) line_hold(line_p, bit_cycles);
               line_hold(urand(100) < 6 ? 0 : 1, bit_cycles);      // The stop bit (sometimes a framing error).
               if (stop_bits) line_hold(1, bit_cycles);
            end
            line_rxd <= 1;
         end
      end
   end

   // Phases: configuration, host traffic rates, line skew, loopback and length (cycles).
   localparam int NPH = 8;
   localparam int DIV [NPH] = '{1, 3, 2, 1, 2, 4, 1, 2};
   localparam int DB [NPH] = '{8, 7, 5, 9, 8, 6, 8, 8};
   localparam int PAR [NPH] = '{0, 1, 2, 0, 1, 2, 2, 0};
   localparam int SB [NPH] = '{0, 0, 1, 1, 1, 0, 0, 0};
   localparam int SKEW [NPH] = '{0, 25, -25, 30, -30, 10, 0, 0};
   localparam int TXR [NPH] = '{30, 60, 5, 90, 20, 50, 70, 30};
   localparam int RXR [NPH] = '{900, 2, 600, 300, 1000, 1, 800, 400};
   localparam int LB [NPH] = '{0, 0, 0, 0, 0, 0, 1, 0};
   localparam int LEN [NPH] = '{40000, 40000, 40000, 40000, 40000, 30000, 30000, 30000};
   string vcd;
   int ph;
   initial begin
      tx_rate = 0; rx_rate = 0; loopback = 0; line_on = 0; skew_ppt = 0;
      divisor = 1; data_bits = 8; parity = 0; stop_bits = 0;
      for (ph = 0; ph < NPH; ph++) begin
         @(negedge clk);  // (Change inputs between clock edges.)
         reset = 1; line_on = 0;
         divisor = DIV[ph]; data_bits = DB[ph]; parity = PAR[ph]; stop_bits = SB[ph];
         skew_ppt = SKEW[ph]; tx_rate = TXR[ph]; rx_rate = RXR[ph]; loopback = LB[ph];
         if (ph == NPH - 1 && $value$plusargs("vcd=%s", vcd)) begin
            $dumpfile(vcd);
            if ($test$plusargs("vcdall")) $dumpvars(0, dut); else $dumpvars(1, dut);
         end
         repeat (3) @(negedge clk);
         reset = 0;
         line_on = !LB[ph];
         repeat (LEN[ph]) @(posedge clk);
      end
      if (errors == 0)
         $display("PASS sent=%0d received=%0d overruns=%0d parity_errors=%0d framing_errors=%0d false_starts=%0d cycles=%0d",
                  sent, received, overruns, parity_errors, framing_errors, false_starts, cycles);
      else $display("FAIL %0d mismatches", errors);
      $finish;
   end
endmodule

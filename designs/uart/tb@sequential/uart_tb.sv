// Timing-tolerant testbench for the UART's @sequential variants (../SPEC.md "Variants"): the same configurations and
// traffic as ../tb/uart_tb.sv, checked by transactions instead of cycle for cycle. Transmit: a decoder on txd checks
// that each accepted byte is sent, in order, as a correct frame whose bits hold steady through the middle half of
// each nominal bit period (16 ticks) from its start edge. Receive: entries must match the driven frames in order,
// except frames dropped while the FIFO is full, each signaled by a pulse of rx_overrun; an entry must stay put while
// rx_valid waits for rx_ready. A framing error's low stop bit is a break, after which a receiver may decode one
// more frame from the line (implementation-defined, as in real UARTs): one extra entry is tolerated after each.
// Inputs change at falling edges; outputs are checked at rising edges. Also reported, in tenths of a cycle: the mean
// idle between back-to-back frames (tx_gap_x10) and the mean latency from a frame's stop-bit middle to its entry
// (rx_latency_x10, when the FIFO was empty).
// +vcd=<file> dumps the DUT's ports (+vcdall: all its signals) during the last phase (the power workload).
// Ends with "PASS ..." or "FAIL ...".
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
   function automatic logic par_bit(logic [8:0] d);  // The parity bit for data d.
      logic x = 0;
      for (int i = 0; i < 9; i++) if (i < data_bits) x ^= d[i];
      return parity == 2 ? !x : x;
   endfunction
   function automatic logic [8:0] mask(logic [8:0] d); return d & ((9'd1 << data_bits) - 1); endfunction

   int errors, cycles, sent, received, overruns, parity_errors, framing_errors, glitches;
   task automatic fail(string msg);
      errors++;
      if (errors <= 10) $display("ERROR at %0t: %s", $time, msg);
   endtask

   // ------------------------------------------------------------------------------------------------------------
   // Checking, at rising edges (the values the DUT's flip-flops see).
   logic [8:0] txq [$];          // Accepted bytes, not yet seen on txd.
   logic [10:0] rxq [$];         // Driven frames {framing_error, parity_error, data}, not yet received.
   int drops;                    // rx_overrun pulses not yet matched to frames missing from rxq.
   int breaks, artifacts;        // Framing errors in this phase (each may add one entry, or an overrun); such entries.
   logic artifact_ok;            // The last frame matched was a framing error.
   // Promptness (reported, not checked): idle cycles between a frame's nominal end and the next frame's start, when
   // a byte was already waiting (back to back); and cycles from a received frame's stop-bit middle to its entry
   // appearing, when the FIFO was empty.
   int rxt [$];                  // rxq's frames' stop-bit middles (cycles).
   int prev_end, gap_sum, gaps, lat_sum, lats;
   logic next_waiting, prev_valid;
   logic prev_overrun, held;     // (held: rx_valid without rx_ready last cycle.)
   logic [10:0] held_entry;
   // The txd decoder.
   int t0, nbits, k, T; logic dec_busy, v; logic [12:0] frame;
   always @(posedge clk) if (reset) begin
      txq.delete(); rxq.delete(); drops = 0; prev_overrun = 0; held = 0; dec_busy = 0; breaks = 0; artifact_ok = 0;
      rxt.delete(); next_waiting = 0; prev_valid = 0;
   end else begin
      cycles++;
      // Transmit side: accepted bytes, and the frames on txd.
      if (tx_valid && tx_ready) begin txq.push_back(mask(tx_data)); sent++; end
      T = 16 * divisor;
      nbits = 2 + data_bits + (parity != 0) + stop_bits;
      if (!dec_busy) begin
         if (txd === 1'b0) begin
            if (txq.size() == 0) fail("txd: a frame starts with no byte to send");
            else if (loopback) begin  // (What the receiver should hear.)
               rxq.push_back({2'b00, txq[0]}); rxt.push_back(cycles + (1 + data_bits + (parity != 0)) * T + T / 2);
            end
            if (next_waiting) begin gap_sum += cycles - prev_end; gaps++; end
            dec_busy = 1; t0 = cycles;
         end else if (txd !== 1'b1) fail("txd: not 0 or 1");
      end else begin
         k = (cycles - t0) / T;  // The nominal bit, and its middle half.
         if ((cycles - t0) % T == T / 4) frame[k] = txd;
         else if ((cycles - t0) % T > T / 4 && (cycles - t0) % T <= 3 * T / 4 && txd !== frame[k])
            fail($sformatf("txd: bit %0d of a frame changes within its middle half", k));
         if (k == nbits - 1 && (cycles - t0) % T == 3 * T / 4) begin  // End of the last stop bit's middle half.
            dec_busy = 0;
            if (frame[0] !== 0) fail("txd: no start bit");
            for (int i = 0; i < stop_bits + 1; i++) if (frame[nbits - 1 - i] !== 1) fail("txd: a stop bit is 0");
            v = 0;
            for (int i = 0; i < 9; i++) if (i < data_bits) v ^= frame[1 + i];
            if (parity != 0 && frame[1 + data_bits] !== (parity == 2 ? !v : v)) fail("txd: wrong parity bit");
            if (txq.size() > 0) begin
               if (mask(frame[9:1]) !== txq[0]) fail($sformatf("txd: sent %h, expected %h", mask(frame[9:1]), txq[0]));
               void'(txq.pop_front());
            end
            prev_end = t0 + nbits * T; next_waiting = txq.size() > 0;
         end
      end
      // Receive side: overrun pulses, entries in order (skipping dropped frames), and entries held while waiting.
      if (rx_overrun && !prev_overrun) begin drops++; overruns++; end
      prev_overrun = rx_overrun;
      if (held && (!rx_valid || {rx_framing_error, rx_parity_error, rx_data} !== held_entry))
         fail("rx: entry changed or withdrawn before rx_ready");
      held = rx_valid && !rx_ready;
      if (rx_valid && !prev_valid && rxq.size() > 0 && rxq[0] === {rx_framing_error, rx_parity_error, rx_data}) begin
         lat_sum += cycles - rxt[0]; lats++;
      end
      prev_valid = rx_valid;
      held_entry = {rx_framing_error, rx_parity_error, rx_data};
      if (rx_valid && rx_ready && artifact_ok && (rxq.size() == 0 || rxq[0] !== {rx_framing_error, rx_parity_error, rx_data}))
      begin
         artifact_ok = 0; artifacts++;  // (A frame decoded from the break after a framing error.)
      end else if (rx_valid && rx_ready) begin
         while (rxq.size() > 0 && drops > 0 && rxq[0] !== {rx_framing_error, rx_parity_error, rx_data}) begin
            void'(rxq.pop_front()); void'(rxt.pop_front()); drops--;  // (A frame dropped by an overrun.)
         end
         if (rxq.size() == 0) fail("rx: an entry with no frame driven");
         else if (rxq[0] !== {rx_framing_error, rx_parity_error, rx_data})
            fail($sformatf("rx: received %h, expected %h", {rx_framing_error, rx_parity_error, rx_data}, rxq[0]));
         else begin
            received++; parity_errors += rx_parity_error; framing_errors += rx_framing_error;
            artifact_ok = rx_framing_error;
            void'(rxq.pop_front()); void'(rxt.pop_front());
         end
      end
   end

   // ------------------------------------------------------------------------------------------------------------
   // Stimulus: host side (at falling edges).
   int tx_rate, rx_rate;  // Chance per cycle of offering a byte (percent) / accepting one (per mille).
   always @(negedge clk) begin
      tx_valid = urand(100) < tx_rate;
      tx_data = rand32() & 9'h1ff;
      rx_ready = urand(1000) < rx_rate;
   end

   // The serial line: frames at a skewed bit period, with idle gaps, glitches and injected errors. Unlike the
   // cycle-exact testbench, the line idles for a bit time after a glitch and longer than a frame after a framing
   // error, so that what follows doesn't depend on a receiver's exact sampling.
   int skew_ppt;
   logic line_on, line_idle = 1;
   int unsigned bit_cycles; int line_r; logic [8:0] line_d; logic line_p, line_ferr;
   task automatic line_hold(logic v, int unsigned n);
      line_rxd = v;
      repeat (n) @(negedge clk);
   endtask
   initial begin
      line_rxd = 1;
      forever begin
         @(negedge clk);
         line_idle = !line_on;
         if (line_on) begin
            bit_cycles = 16 * divisor * (1000 + skew_ppt) / 1000;
            line_r = urand(100);
            if (line_r < 10) begin                                     // A glitch on the idle line.
               line_hold(0, 1 + urand(5 * divisor)); line_hold(1, bit_cycles); glitches++;
            end else if (line_r < 30) line_hold(1, urand(40 * divisor));  // An idle gap.
            else begin                                                  // A frame.
               line_d = rand32();
               line_p = par_bit(line_d);
               if (urand(100) < 8) line_p = !line_p;                    // A parity error.
               line_ferr = urand(100) < 6;                              // A framing error.
               line_hold(0, bit_cycles);
               for (int i = 0; i < data_bits; i++) line_hold(line_d[i], bit_cycles);
               if (parity != 0) line_hold(line_p, bit_cycles);
               rxq.push_back({line_ferr, parity != 0 && line_p != par_bit(line_d), mask(line_d)});
               rxt.push_back(cycles + bit_cycles / 2);
               if (line_ferr) begin
                  line_hold(0, bit_cycles); line_hold(1, 15 * bit_cycles); breaks++;  // (Longer than a frame.)
               end else begin
                  line_hold(1, bit_cycles);
                  if (stop_bits) line_hold(1, bit_cycles);
               end
            end
            line_rxd = 1;
         end
      end
   end

   // Phases, as in the cycle-exact testbench; each ends by draining (no new traffic, rx_ready held) before the next
   // phase's reset.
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
   int ph, n;
   initial begin
      tx_rate = 0; rx_rate = 0; loopback = 0; line_on = 0; skew_ppt = 0;
      divisor = 1; data_bits = 8; parity = 0; stop_bits = 0;
      for (ph = 0; ph < NPH; ph++) begin
         @(negedge clk);
         reset = 1;
         divisor = DIV[ph]; data_bits = DB[ph]; parity = PAR[ph]; stop_bits = SB[ph];
         skew_ppt = SKEW[ph]; tx_rate = TXR[ph]; rx_rate = RXR[ph]; loopback = LB[ph];
         if (ph == NPH - 1 && $value$plusargs("vcd=%s", vcd)) begin
            $dumpfile(vcd);
            if ($test$plusargs("vcdall")) $dumpvars(0, dut); else $dumpvars(1, dut);
         end
         repeat (3) @(negedge clk);
         reset = 0;
         line_on = !LB[ph];
         repeat (LEN[ph]) @(negedge clk);
         // Drain: in loopback, rx frames come from txd (expected as they're sent); otherwise from the line driver.
         tx_rate = 0; line_on = 0; rx_rate = 1000;
         for (n = 0; n < 200000 && !(line_idle && !dec_busy && txq.size() == 0 && rxq.size() <= drops); n++)
            @(negedge clk);
         if (txq.size() > 0) fail($sformatf("phase %0d: %0d accepted bytes never sent", ph, txq.size()));
         // (Overruns beyond the frames missing can only be of frames decoded from breaks.)
         if (rxq.size() > drops || drops - rxq.size() > breaks)
            fail($sformatf("phase %0d: %0d driven frames missing, %0d overruns", ph, rxq.size(), drops));
      end
      if (errors == 0)
         $display("PASS sent=%0d received=%0d overruns=%0d parity_errors=%0d framing_errors=%0d glitches=%0d break_frames=%0d tx_gap_x10=%0d rx_latency_x10=%0d cycles=%0d",
                  sent, received, overruns, parity_errors, framing_errors, glitches, artifacts,
                  gaps ? 10 * gap_sum / gaps : 0, lats ? 10 * lat_sum / lats : 0, cycles);
      else $display("FAIL %0d errors", errors);
      $finish;
   end
endmodule

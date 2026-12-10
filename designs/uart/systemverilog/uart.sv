// The UART (../SPEC.md) in SystemVerilog: a transmit and a receive state machine sharing a baud-tick prescaler,
// each with its own FIFO.
// BEGIN-COMPONENT
module uart_dut (
   input  logic        clk, reset,
   input  logic [15:0] divisor,
   input  logic [3:0]  data_bits,
   input  logic [1:0]  parity,
   input  logic        stop_bits,
   input  logic        tx_valid,
   input  logic [8:0]  tx_data,
   output logic        tx_ready,
   output logic        txd,
   input  logic        rxd,
   output logic        rx_valid,
   output logic [8:0]  rx_data,
   output logic        rx_parity_error, rx_framing_error,
   input  logic        rx_ready,
   output logic        rx_overrun
);
   // BEGIN-CORE
   typedef enum logic [1:0] {PARITY_NONE, PARITY_EVEN, PARITY_ODD} parity_t;
   typedef struct packed {logic framing_error, parity_error; logic [8:0] data;} rx_entry_t;

   parity_t mode;
   assign mode = parity_t'(parity);

   // The parity bit for data d (its bits above data_bits are ignored).
   function automatic logic parity_bit(logic [8:0] d);
      return ^(d & ~(9'h1ff << data_bits)) ^ (mode == PARITY_ODD);
   endfunction

   // Baud prescaler: a tick every divisor cycles; a bit lasts 16 ticks.
   logic [15:0] presc;
   logic tick;
   assign tick = presc == divisor - 1;
   always_ff @(posedge clk) presc <= reset || tick ? '0 : presc + 1;

   // ---- Transmitter ----
   typedef enum logic [2:0] {TX_IDLE, TX_START, TX_DATA, TX_PARITY, TX_STOP} tx_state_t;
   tx_state_t tx_state;
   logic [3:0] tx_sub, tx_bit;  // Tick within the bit; data or stop bit index.
   logic [8:0] tx_shift;
   logic tx_par, tx_full, tx_empty, tx_load;
   logic [8:0] tx_head;

   fifo #(.W(9)) tx_fifo (.clk, .reset, .push(tx_valid && !tx_full), .push_data(tx_data), .full(tx_full),
                          .pop(tx_load), .head(tx_head), .empty(tx_empty));
   assign tx_ready = !tx_full;

   // Start a frame from idle, or back to back at the end of the last stop bit.
   assign tx_load = tick && !tx_empty &&
                    (tx_state == TX_IDLE || tx_state == TX_STOP && tx_sub == 15 && tx_bit == 4'(stop_bits));

   always_ff @(posedge clk) begin
      if (reset) begin
         tx_state <= TX_IDLE;
         txd <= 1;
      end else if (tx_load) begin
         tx_state <= TX_START;
         tx_sub <= 0;
         tx_shift <= tx_head;
         tx_par <= parity_bit(tx_head);
         txd <= 0;
      end else if (tick && tx_state != TX_IDLE) begin
         tx_sub <= tx_sub + 1;
         if (tx_sub == 15) begin
            unique case (tx_state)
               TX_START: begin
                  tx_state <= TX_DATA;
                  tx_bit <= 0;
                  txd <= tx_shift[0];
               end
               TX_DATA:
                  if (tx_bit == data_bits - 1) begin
                     tx_state <= mode == PARITY_NONE ? TX_STOP : TX_PARITY;
                     tx_bit <= 0;
                     txd <= mode == PARITY_NONE ? 1'b1 : tx_par;
                  end else begin
                     tx_bit <= tx_bit + 1;
                     tx_shift <= tx_shift >> 1;
                     txd <= tx_shift[1];
                  end
               TX_PARITY: begin
                  tx_state <= TX_STOP;
                  txd <= 1;
               end
               TX_STOP:
                  if (tx_bit == 4'(stop_bits)) tx_state <= TX_IDLE;
                  else tx_bit <= tx_bit + 1;
               default: ;
            endcase
         end
      end
   end

   // ---- Receiver ----
   typedef enum logic [2:0] {RX_IDLE, RX_START, RX_DATA, RX_PARITY, RX_STOP} rx_state_t;
   rx_state_t rx_state;
   logic [1:0] sync;           // The rxd synchronizer.
   logic line;
   logic [3:0] rx_sub, rx_bit;  // Sample index of the current tick; data bit index.
   logic [1:0] rx_samples;      // Samples 7 and 8.
   logic [8:0] rx_d;
   logic rx_perr, rx_full, rx_empty, rx_done, vote;
   rx_entry_t rx_head;

   assign line = sync[1];
   assign vote = rx_samples[0] && rx_samples[1] || line && (rx_samples[0] || rx_samples[1]);
   assign rx_done = tick && rx_state == RX_STOP && rx_sub == 9;

   always_ff @(posedge clk) begin
      sync <= reset ? '1 : {sync[0], rxd};
      rx_overrun <= !reset && rx_done && rx_full;
   end

   always_ff @(posedge clk) begin
      if (reset) rx_state <= RX_IDLE;
      else if (tick) begin
         if (rx_state == RX_IDLE) begin
            if (!line) begin  // Sample 0 of the start bit.
               rx_state <= RX_START;
               rx_sub <= 1;
               rx_d <= 0;
               rx_perr <= 0;
            end
         end else begin
            rx_sub <= rx_sub + 1;
            if (rx_sub inside {7, 8}) rx_samples <= {line, rx_samples[1]};
            unique case (rx_state)
               RX_START:
                  if (rx_sub == 9 && vote) rx_state <= RX_IDLE;  // A glitch, not a start bit.
                  else if (rx_sub == 15) begin
                     rx_state <= RX_DATA;
                     rx_bit <= 0;
                  end
               RX_DATA: begin
                  if (rx_sub == 9) rx_d[rx_bit] <= vote;
                  if (rx_sub == 15) begin
                     if (rx_bit == data_bits - 1)
                        rx_state <= mode == PARITY_NONE ? RX_STOP : RX_PARITY;
                     else rx_bit <= rx_bit + 1;
                  end
               end
               RX_PARITY: begin
                  if (rx_sub == 9) rx_perr <= vote != parity_bit(rx_d);
                  if (rx_sub == 15) rx_state <= RX_STOP;
               end
               RX_STOP: if (rx_sub == 9) rx_state <= RX_IDLE;  // Ignore any second stop bit.
               default: ;
            endcase
         end
      end
   end

   fifo #(.W($bits(rx_entry_t))) rx_fifo (.clk, .reset, .push(rx_done && !rx_full),
                                          .push_data(rx_entry_t'{!vote, rx_perr, rx_d}), .full(rx_full),
                                          .pop(rx_ready && !rx_empty), .head(rx_head), .empty(rx_empty));
   assign rx_valid = !rx_empty;
   // END-CORE
   assign {rx_framing_error, rx_parity_error, rx_data} = rx_head;
endmodule

// A synchronous FIFO: an entry pushed in a cycle is at the head from the next cycle; full and empty reflect the
// start of the cycle. The user must not push when full or pop when empty.
module fifo #(parameter int W = 8, DEPTH = 8, localparam int AW = $clog2(DEPTH)) (
   input  logic clk, reset,
   input  logic push,
   input  logic [W-1:0] push_data,
   output logic full,
   input  logic pop,
   output logic [W-1:0] head,
   output logic empty
);
   // BEGIN-CORE
   logic [W-1:0] mem [DEPTH];
   logic [AW:0] wr, rd;  // With a wrap bit, to tell full from empty.
   assign empty = wr == rd;
   assign full = wr == {!rd[AW], rd[AW-1:0]};
   assign head = mem[rd[AW-1:0]];
   always_ff @(posedge clk) begin
      if (reset) begin
         wr <= 0;
         rd <= 0;
      end else begin
         if (push) wr <= wr + 1;
         if (pop) rd <= rd + 1;
      end
      if (push) mem[wr[AW-1:0]] <= push_data;
   end
   // END-CORE
endmodule
// END-COMPONENT

\m5_TLV_version 1d --clkAlways: tl-x.org
\m5
   // The UART (../SPEC.md) in TL-Verilog: one |uart pipeline stage holding a prescaler, a transmitter and a
   // receiver, each sequenced by state signals ($Capitalized) updated under a when-condition (on ticks).
   // (--clkAlways: when-conditions don't gate clocks here.)
   // BEGIN-COMPONENT
   use(m5-1.0)
// BEGIN-CORE
\TLV fifo(/_fifo, #_width, $_push, $_pop, $_in, $_reset)
   // An 8-entry FIFO of #_width-bit $data. (The flow library's FIFOs bypass when empty and accept when full if
   // popping, so they don't fit the spec.) Write and read pointers have a wrap bit, to tell full from empty.
   /_fifo
      $ready = $Wr != {! $Rd[3], $Rd[2:0]};
      $valid = $Wr != $Rd;
      $push = $_push && $ready;
      $pop = $_pop && $valid;
      $Wr[3:0] <= $_reset ? 4'd0 : $push ? $Wr + 1 : $Wr;
      $Rd[3:0] <= $_reset ? 4'd0 : $pop ? $Rd + 1 : $Rd;
      /entry[7:0]
         $write = /_fifo$push && /_fifo$Wr[2:0] == #entry;
         ?$write
            $Data[#_width-1:0] <= $_in;
      $data[#_width-1:0] = /entry[$Rd[2:0]]$Data;
// END-CORE
\TLV uart($_reset, $_divisor, $_data_bits, $_parity, $_stop_bits, $_tx_valid, $_tx_data, $_rxd, $_rx_ready)
   // |uart@1: /tx/fifo takes $_tx_data when $_tx_valid and $ready, and /tx$Txd is the line out; frames
   // received on $_rxd go to /rx/fifo, whose $data ({framing error, parity error, data}) leaves when $valid and
   // $_rx_ready; /rx$Overrun pulses for a frame lost to a full FIFO.
   // BEGIN-CORE
   \SV_plus
      typedef enum logic [2:0] {IDLE, START, DATA, PARITY, STOP} tx_state_t;
   |uart
      @1
         $reset = $_reset;
         $tick = $Prescale == $_divisor - 16'd1;
         $Prescale[15:0] <= $reset || $tick ? 16'd0 : $Prescale + 1;
         $odd = $_parity == 2'd2;

         /tx
            m5+fifo(/fifo, 9, $_tx_valid, /tx$load, $_tx_data, |uart$reset)
            // A frame: $State's bit (data bit or stop bit $Bit) for 16 ticks ($Sub) each, the data shifting out of
            // $Shift, with the parity computed at the load.
            $busy = $State != IDLE;
            $bit_end = $busy && $Sub == 4'd15;
            $last_data = $State == DATA && $Bit == $_data_bits - 4'd1;
            $last_stop = $State == STOP && $Bit == {3'd0, $_stop_bits};
            // From idle, or back to back at the end of the last stop bit.
            $load = |uart$tick && /fifo$valid && (! $busy || $last_stop && $bit_end);
            $step = |uart$tick || |uart$reset;  // (Reset idles $State and $Txd.)
            ?$step
               $State[2:0] <= |uart$reset ? IDLE :
                              $load ? START :
                              ! $bit_end ? $State :
                              $State == START ? DATA :
                              $last_data ? ($_parity == 2'd0 ? STOP : PARITY) :
                              $State == PARITY ? STOP :
                              $last_stop ? IDLE :
                                           $State;
               $Sub[3:0] <= $load ? 4'd0 : $busy ? $Sub + 1 : $Sub;
               $Bit[3:0] <= ! $bit_end ? $Bit :
                            $State == START || $last_data ? 4'd0 :
                            $State == DATA || $State == STOP && ! $last_stop ? $Bit + 1 :
                                                                               $Bit;
               $Shift[8:0] <= $load ? /fifo$data : $bit_end && $State == DATA && ! $last_data ? $Shift >> 1 : $Shift;
               $Par <= $load ? ^(/fifo$data & ~(9'h1ff << $_data_bits)) ^ |uart$odd : $Par;
               $Txd <= |uart$reset ? 1'b1 :
                       $load ? 1'b0 :
                       ! $bit_end ? $Txd :
                       $State == START ? $Shift[0] :
                       $last_data ? $_parity == 2'd0 || $Par :
                       $State == DATA ? $Shift[1] :
                       $State == PARITY ? 1'b1 :
                                          $Txd;

         /rx
            $tick = |uart$tick;
            $rxd = |uart$reset || $_rxd;
            $line = >>2$rxd;  // Synchronized.
            // $Pos: the last sample's position in the frame, bit $Pos[7:4] (0: start), sample $Pos[3:0].
            $pos[7:0] = $Pos + 1;
            $bit[3:0] = $pos[7:4];
            $start = $tick && ! $Busy && ! $line;
            $decide = $tick && $Busy && $pos[3:0] == 4'd9;
            $vote = $Votes[1] && $Votes[0] || $Votes[1] && $line || $Votes[0] && $line;  // Samples 7, 8 and 9.
            $is_parity = $_parity != 2'd0 && $bit == $_data_bits + 1;
            $glitch = $decide && $bit == 4'd0 && $vote;
            $done = $decide && $bit > $_data_bits && ! $is_parity;  // At the first stop bit.
            $Busy <= ! |uart$reset && ($start || $Busy && ! $glitch && ! $done);
            ?$tick
               $Pos[7:0] <= $start ? 8'd0 : $Busy ? $pos : $Pos;
               $Votes[1:0] <= $Busy && ($pos[3:0] == 4'd7 || $pos[3:0] == 4'd8) ? {$Votes[0], $line} : $Votes;
               $Data[8:0] <= $start ? 9'd0 :
                             $decide && $bit != 4'd0 && $bit <= $_data_bits ? $Data | {8'd0, $vote} << ($bit - 1) :
                                                                              $Data;
               $Perr <= $start ? 1'b0 :
                        $decide && $is_parity ? $vote != (^$Data ^ |uart$odd) :
                                                $Perr;
            $frame[10:0] = {! $vote, $Perr, $Data};
            m5+fifo(/fifo, 11, /rx$done, $_rx_ready, /rx$frame, |uart$reset)
            $overrun = $done && ! /fifo$ready;
            $Overrun <= $overrun;
   // END-CORE
// END-COMPONENT
\SV
   module uart_dut (input logic clk, reset, input logic [15:0] divisor, input logic [3:0] data_bits,
                    input logic [1:0] parity, input logic stop_bits, input logic tx_valid, input logic [8:0] tx_data,
                    output logic tx_ready, output logic txd, input logic rxd, output logic rx_valid,
                    output logic [8:0] rx_data, output logic rx_parity_error, rx_framing_error, input logic rx_ready,
                    output logic rx_overrun);
\TLV
   m5+uart(*reset, *divisor, *data_bits, *parity, *stop_bits, *tx_valid, *tx_data, *rxd, *rx_ready)
   |uart
      @1
         *tx_ready = /tx/fifo$ready;
         *txd = /tx$Txd;
         *rx_valid = /rx/fifo$valid;
         *rx_data = /rx/fifo$data[8:0];
         *rx_parity_error = /rx/fifo$data[9];
         *rx_framing_error = /rx/fifo$data[10];
         *rx_overrun = /rx$Overrun;
\SV
   endmodule

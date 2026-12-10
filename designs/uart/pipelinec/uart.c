// The UART (../SPEC.md) in PipelineC, written clock by clock: function uart's body is one cycle, its static locals
// are registers and other locals are wires, and each direction is an enum state machine (the style of PipelineC's
// own include/uart/uart_mac.h). The derived-FSM style (__clk() in a thread-like function) isn't used: its cycle
// timing comes from the compiler's state grouping and the FSM's call handshake, while this design's timing is the
// spec's, per tick, around FIFOs shared with the per-cycle host side. Function uart is called each cycle by the
// module uart_dut, a MAIN whose ports are DECL_INPUT/DECL_OUTPUT globals, its clock named by CLK_MHZ (PipelineC
// otherwise names it for its rate, clk_100p0); pipelinec.args names the top entity.
// BEGIN-COMPONENT
#include "uintN_t.h"
#include "compiler.h"
#include "stream/stream.h"

typedef struct uart_config_t {
  uint16_t divisor;
  uint4_t data_bits;
  uint2_t parity;  // 0 none, 1 even, 2 odd.
  uint1_t stop_bits;
} uart_config_t;

// BEGIN-CORE
typedef struct rx_frame_t {
  uint9_t data;
  uint1_t parity_error;
  uint1_t framing_error;
} rx_frame_t;
DECL_STREAM_TYPE(uint9_t)
DECL_STREAM_TYPE(rx_frame_t)

// An 8-entry FIFO with valid/ready handshakes. Its outputs are its state at the start of the cycle: an entry
// written in a cycle can't leave in it, and in_ready ignores an entry leaving. (The library's FIFO_FWFT registers
// its output, so an entry appears two cycles after it's written, and holds 9 entries, not 8.)
#define DECL_FIFO(name, data_t)\
typedef struct PPCAT(name,_t){\
  stream(data_t) stream_out;\
  uint1_t in_ready;\
}PPCAT(name,_t);\
PPCAT(name,_t) name(uint1_t reset, stream(data_t) stream_in, uint1_t out_ready){\
  static data_t mem[8];\
  static uint4_t wr;  /* Pointers with a wrap bit, to tell full from empty. */\
  static uint4_t rd;\
  PPCAT(name,_t) o;\
  o.stream_out.data = mem[(uint3_t)rd];\
  o.stream_out.valid = wr != rd;\
  o.in_ready = wr != (rd ^ 8);\
  uint1_t push = stream_in.valid & o.in_ready;\
  uint1_t pop = out_ready & o.stream_out.valid;\
  if(push){\
    mem[(uint3_t)wr] = stream_in.data;\
    wr += 1;\
  }\
  if(pop){\
    rd += 1;\
  }\
  if(reset){\
    wr = 0;\
    rd = 0;\
  }\
  return o;\
}
DECL_FIFO(tx_fifo, uint9_t)
DECL_FIFO(rx_fifo, rx_frame_t)

typedef enum tx_state_t { TX_IDLE, TX_START, TX_DATA, TX_PARITY, TX_STOP } tx_state_t;
typedef enum rx_state_t { RX_IDLE, RX_START, RX_DATA, RX_PARITY, RX_STOP } rx_state_t;
// END-CORE

typedef struct uart_out_t {
  uint1_t tx_ready;
  uint1_t txd;
  stream(rx_frame_t) rx;
  uint1_t rx_overrun;
} uart_out_t;

uart_out_t uart(uint1_t reset, uart_config_t cfg, stream(uint9_t) tx, uint1_t rxd, uint1_t rx_ready) {
  uart_out_t o;
  // BEGIN-CORE
  static uint16_t prescaler;
  // Transmitter.
  static tx_state_t tx_state;
  static uint4_t tx_tick;   // Ticks into the bit.
  static uint4_t tx_bit;    // Data bits, then stop bits, sent.
  static uint9_t tx_shift;  // The data bits not yet sent, LSB first.
  static uint1_t tx_par;    // XOR of the data bits sent.
  static uint1_t txd = 1;
  // Receiver.
  static uint1_t rxd_meta = 1;
  static uint1_t rxd_sync = 1;
  static rx_state_t rx_state;
  static uint4_t rx_tick;     // The sample of the bit.
  static uint2_t rx_samples;  // Samples 7 and 8.
  static uint4_t rx_bit;
  static uint9_t rx_word;
  static uint1_t rx_par;      // XOR of the data bits received.
  static uint1_t rx_perr;
  static uint1_t rx_overrun;
  // END-CORE
  o.txd = txd;
  o.rx_overrun = rx_overrun;
  // BEGIN-CORE

  // Baud prescaler: a tick every divisor cycles; a bit is 16 ticks.
  uint1_t tick = prescaler == cfg.divisor - 1;
  prescaler = tick ? 0 : prescaler + 1;
  uint1_t odd = cfg.parity == 2;

  // Transmitter.
  uint1_t tx_take;  // Take the next frame from the FIFO, if any (decided below).
  #pragma FEEDBACK tx_take
  tx_fifo_t txq = tx_fifo(reset, tx, tx_take);
  uint1_t bit_end = tick & (tx_tick == 15);
  tx_take = 0;
  if (tick & (tx_state != TX_IDLE)) {
    tx_tick += 1;
  }
  if (tx_state == TX_IDLE) {
    tx_take = tick;
  } else if (bit_end) {
    if (tx_state == TX_START) {
      tx_state = TX_DATA;
      txd = tx_shift(0);
    } else if (tx_state == TX_DATA) {
      tx_par ^= txd;
      tx_shift >>= 1;
      if (tx_bit == cfg.data_bits - 1) {
        tx_bit = 0;
        if (cfg.parity != 0) {
          tx_state = TX_PARITY;
          txd = tx_par ^ odd;
        } else {
          tx_state = TX_STOP;
          txd = 1;
        }
      } else {
        tx_bit += 1;
        txd = tx_shift(0);
      }
    } else if (tx_state == TX_PARITY) {
      tx_state = TX_STOP;
      txd = 1;
    } else if (tx_bit == cfg.stop_bits) {  // The end of the frame: the next one follows back to back, if any.
      tx_take = 1;
      tx_state = TX_IDLE;
    } else {
      tx_bit += 1;
    }
  }
  if (tx_take & txq.stream_out.valid) {
    tx_state = TX_START;
    tx_shift = txq.stream_out.data;
    tx_tick = 0;
    tx_bit = 0;
    tx_par = 0;
    txd = 0;
  }

  // Receiver: rxd through a two-flop synchronizer, then 16 samples per bit, each bit the majority of samples 7-9.
  uint1_t rx_line = rxd_sync;
  rxd_sync = rxd_meta;
  rxd_meta = rxd;
  stream(rx_frame_t) frame;
  frame.valid = 0;
  if (tick) {
    if (rx_state == RX_IDLE) {
      if (!rx_line) {
        rx_state = RX_START;
        rx_tick = 0;
      }
    } else {
      rx_tick += 1;
      if (rx_tick == 9) {
        uint1_t a = rx_samples(1);
        uint1_t b = rx_samples(0);
        uint1_t v = (a & b) | (a & rx_line) | (b & rx_line);
        if (rx_state == RX_START) {
          if (v) {
            rx_state = RX_IDLE;  // A glitch, not a start bit.
          } else {
            rx_state = RX_DATA;
            rx_bit = 0;
            rx_word = 0;
            rx_par = 0;
            rx_perr = 0;
          }
        } else if (rx_state == RX_DATA) {
          rx_word |= (uint9_t)v << rx_bit;
          rx_par ^= v;
          if (rx_bit == cfg.data_bits - 1) {
            if (cfg.parity != 0) {
              rx_state = RX_PARITY;
            } else {
              rx_state = RX_STOP;
            }
          }
          rx_bit += 1;
        } else if (rx_state == RX_PARITY) {
          rx_perr = v != (rx_par ^ odd);
          rx_state = RX_STOP;
        } else {  // The first stop bit completes the frame.
          frame.valid = 1;
          frame.data.data = rx_word;
          frame.data.parity_error = rx_perr;
          frame.data.framing_error = !v;
          rx_state = RX_IDLE;
        }
      }
      if ((rx_tick == 7) | (rx_tick == 8)) {
        rx_samples = uint1_uint1(rx_samples(0), rx_line);
      }
    }
  }
  rx_fifo_t rxq = rx_fifo(reset, frame, rx_ready);
  rx_overrun = frame.valid & !rxq.in_ready;

  if (reset) {
    prescaler = 0;
    tx_state = TX_IDLE;
    txd = 1;
    rxd_meta = 1;
    rxd_sync = 1;
    rx_state = RX_IDLE;
    rx_overrun = 0;
  }
  // END-CORE
  o.tx_ready = txq.in_ready;
  o.rx = rxq.stream_out;
  return o;
}
// END-COMPONENT

DECL_INPUT(uint1_t, clk)
CLK_MHZ(clk, 100.0)
DECL_INPUT(uint1_t, reset)
DECL_INPUT(uint16_t, divisor)
DECL_INPUT(uint4_t, data_bits)
DECL_INPUT(uint2_t, parity)
DECL_INPUT(uint1_t, stop_bits)
DECL_INPUT(uint1_t, tx_valid)
DECL_INPUT(uint9_t, tx_data)
DECL_OUTPUT(uint1_t, tx_ready)
DECL_OUTPUT(uint1_t, txd)
DECL_INPUT(uint1_t, rxd)
DECL_OUTPUT(uint1_t, rx_valid)
DECL_OUTPUT(uint9_t, rx_data)
DECL_OUTPUT(uint1_t, rx_parity_error)
DECL_OUTPUT(uint1_t, rx_framing_error)
DECL_INPUT(uint1_t, rx_ready)
DECL_OUTPUT(uint1_t, rx_overrun)

#pragma MAIN_MHZ uart_dut 100.0
void uart_dut() {
  uart_config_t cfg = {.divisor = divisor, .data_bits = data_bits, .parity = parity, .stop_bits = stop_bits};
  stream(uint9_t) tx = {.data = tx_data, .valid = tx_valid};
  uart_out_t o = uart(reset, cfg, tx, rxd, rx_ready);
  tx_ready = o.tx_ready;
  txd = o.txd;
  rx_valid = o.rx.valid;
  rx_data = o.rx.data.data;
  rx_parity_error = o.rx.data.parity_error;
  rx_framing_error = o.rx.data.framing_error;
  rx_overrun = o.rx_overrun;
}

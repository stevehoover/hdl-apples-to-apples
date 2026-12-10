// The UART (../SPEC.md, variant @sequential) in PipelineC's derived-FSM style: each direction is a thread, a C
// function handling one frame with loops that wait with __clk(), which PipelineC compiles into a state machine
// (uart_tx_FSM, uart_rx_FSM) that a MAIN of its own restarts after each frame. As in PipelineC's
// include/uart/uart_fsm_style*.c, the threads talk to the rest of the design through global wires. Function uart,
// called each cycle by the module uart_dut (a MAIN with the spec's ports), keeps what acts every cycle: the FIFOs (as
// in ../pipelinec: the library's has no reset), the rxd synchronizer and a timebase (the prescaler and a 4-bit count
// of ticks). The threads' control flow takes cycles of its own (entering and leaving loops and calls), so rather than
// count ticks they wait for the tick at which the timebase reads a given count, 16 ticks after the last one that read
// it (as uart_fsm_style_w_global_counter.c waits on a free-running counter). Derived FSMs have no reset, so one_hot.h
// adds one to their state registers, and the threads' waits watch for it, abandoning the frame. uart_dut's clock is
// named by CLK_MHZ; pipelinec.args names the top entity.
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

// An 8-entry FIFO with valid/ready handshakes. Its outputs are its state at the start of the cycle.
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

// Wires between function uart and the threads.
uint1_t uart_reset;
uart_config_t uart_cfg;
uint1_t tick;
uint4_t ticks;           // Ticks, mod 16.
stream(uint9_t) tx_next; // The transmit FIFO's oldest entry.
uint1_t tx_take;         // (Pulse.)
uint1_t tx_line;
uint1_t rx_line;         // rxd, synchronized.
stream(rx_frame_t) rx_frame;  // (Valid: a pulse.)

// Waits for the tick at which `ticks` reads `at`. Returns 0 if reset came first, or (at once) if `ok` is 0.
uint1_t wait_tick(uint4_t at, uint1_t ok) {
  __clk();
  while (ok & !(tick & (ticks == at)) & !uart_reset) {
    __clk();
  }
  return ok & !uart_reset;
}

uint1_t xor9(uint9_t x) {
  uint1_t r = 0;
  uint4_t i;
  for (i = 0; i < 9; i += 1) {
    r ^= x >> i;
  }
  return r;
}

void uart_tx() {
  tx_line = 1;
  tx_take = 0;
  while (!(tick & tx_next.valid)) {  // Idle, until a tick finds a byte.
    __clk();
  }
  uint4_t at = ticks;
  uint9_t data = tx_next.data & ((uint9_t)0x1ff >> (9 - uart_cfg.data_bits));
  uint1_t p = xor9(data) ^ (uart_cfg.parity == 2);
  uint13_t tail = uart_cfg.parity == 0 ? 0x1fff : 0x1ffe | p;  // The parity bit, if any, then stop bits.
  uint13_t frame = tail << (uart_cfg.data_bits + 1) | (uint13_t)data << 1;  // The bits, from the start bit (0).
  uint4_t n = uart_cfg.data_bits + (uart_cfg.parity != 0) + uart_cfg.stop_bits + 2;
  tx_take = 1;
  __clk();
  tx_take = 0;
  uint1_t ok = 1;
  while (ok & (n != 0)) {
    tx_line = frame(0);
    frame >>= 1;
    n -= 1;
    ok = wait_tick(at, ok);  // The bit's 16 ticks.
  }
}
#include "uart_tx_FSM.h"

void uart_rx() {
  rx_frame.valid = 0;
  while (!(tick & !rx_line)) {  // Idle, until a tick finds the line low: sample 0 of a start bit.
    __clk();
  }
  uint4_t at = ticks + 9;
  uint4_t n = uart_cfg.data_bits + (uart_cfg.parity != 0) + 2;
  uint12_t bits = 0;  // The frame's bits so far, from the top.
  uint4_t i = 0;
  uint1_t ok = 1;
  while (ok & (i != n)) {  // Each bit: the majority of the line at its samples 7, 8 and 9 (the tick at `at`).
    ok = wait_tick(at - 2, ok);
    uint1_t a = rx_line;
    ok = wait_tick(at - 1, ok);
    uint1_t b = rx_line;
    ok = wait_tick(at, ok);
    uint1_t v = (a & b) | (rx_line & (a | b));
    ok &= !((i == 0) & v);  // (A start bit of 1: a glitch.)
    bits = bits >> 1 | (uint12_t)v << 11;
    i += 1;
  }
  bits >>= 12 - n;  // (From the start bit.)
  uint9_t data = (bits >> 1) & ((uint9_t)0x1ff >> (9 - uart_cfg.data_bits));
  rx_frame.data.data = data;
  uint1_t p = bits >> (uart_cfg.data_bits + 1);
  rx_frame.data.parity_error = (uart_cfg.parity != 0) & (p ^ xor9(data) ^ (uart_cfg.parity == 2));
  rx_frame.data.framing_error = !(bits >> (n - 1));
  rx_frame.valid = ok;
  __clk();
  rx_frame.valid = 0;
}
#include "uart_rx_FSM.h"

#pragma MAIN uart_tx_main
void uart_tx_main() {
  uart_tx_INPUT_t i = {.input_valid = 1, .output_ready = 1};
  uart_tx_FSM(i);
}
#pragma MAIN uart_rx_main
void uart_rx_main() {
  uart_rx_INPUT_t i = {.input_valid = 1, .output_ready = 1};
  uart_rx_FSM(i);
}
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
  static uint4_t count;
  static uint1_t rxd_meta = 1;
  static uint1_t rxd_sync = 1;
  static uint1_t txd = 1;
  static uint1_t rx_overrun;
  // END-CORE
  o.txd = txd;
  o.rx_overrun = rx_overrun;
  uart_reset = reset;
  uart_cfg = cfg;
  // BEGIN-CORE
  rx_line = rxd_sync;
  tick = prescaler == cfg.divisor - 1;
  ticks = count;
  prescaler = tick ? 0 : prescaler + 1;
  count += tick;
  rxd_sync = rxd_meta;
  rxd_meta = rxd;
  tx_fifo_t txq = tx_fifo(reset, tx, tx_take);
  tx_next = txq.stream_out;
  txd = tx_line;
  rx_fifo_t rxq = rx_fifo(reset, rx_frame, rx_ready);
  rx_overrun = rx_frame.valid & !rxq.in_ready;
  if (reset) {
    prescaler = 0;
    count = 0;
    txd = 1;
    rxd_meta = 1;
    rxd_sync = 1;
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

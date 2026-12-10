# UART: specification

A full-duplex UART with transmit and receive FIFOs, runtime-configurable framing (5-9 data bits, none/even/odd
parity, 1 or 2 stop bits) and baud rate, and a receiver that oversamples 16x with majority voting and reports
framing, parity and overrun errors: the classic serial peripheral, and a design of state machines and sequential
control, where the RISC-V core and the ring were pipelines and replicated structure. Every output is specified
cycle for cycle, and the testbench checks it against a model while driving the receiver with skewed, glitchy and
erroneous serial traffic.

## Configuration

`divisor` (16 bits), `data_bits` (4 bits, 5-9), `parity` (2 bits: 0 none, 1 even, 2 odd) and `stop_bits` (1 bit: 0
for one, 1 for two) are inputs, like a 16550's line-control and divisor registers. They change only while `reset`
is asserted; behavior is unspecified for other values (`divisor` 0, `data_bits` outside 5-9, `parity` 3).

## Timing

A prescaler counts cycles from 0 to `divisor - 1` and wraps; a **tick** is a cycle in which it is at `divisor - 1`.
Reset clears it, so the first tick is the `divisor`th cycle after reset. Both directions advance only on ticks; a
bit lasts 16 ticks.

## Transmitter

- **FIFO**: 8 entries. `tx_ready` is 1 when the FIFO isn't full (whether or not an entry leaves this cycle); an
  entry is written at the end of a cycle with `tx_valid && tx_ready`. Only the low `data_bits` bits of `tx_data`
  are sent.
- **Frame**: a start bit (0), the data bits, least significant first, a parity bit if enabled (even: the data bits'
  XOR; odd: its complement), and the stop bits (1).
- **Sequencing** (on ticks only):
  - Idle (`txd` = 1): if the FIFO isn't empty, take the oldest entry and start a frame: `txd` is 0 from the next
    cycle.
  - In a frame, each bit is driven for 16 ticks: from the cycle after the tick that starts it, through the tick
    that ends it. At the tick that ends the last stop bit, if the FIFO isn't empty, take the next entry and start
    its frame immediately (back to back); else return to idle.
- `txd` is a register output, 1 during and after reset.

## Receiver

- **Synchronizer**: `rxd` passes through two flip-flops (reset to 1); the receiver sees their output, `rxd` delayed
  by two cycles.
- **Sampling** (on ticks only):
  - Idle: a tick at which the synchronized line is 0 starts a frame, as sample 0 of the start bit.
  - Each later tick is the next sample (0-15) of the current bit. The bit's value is the majority of its samples
    7, 8 and 9, decided at sample 9.
  - **Start bit**: if it's 1, the start was a glitch: return to idle (the next tick may detect a new start).
  - Data bits are assembled least significant first, then the parity bit if enabled, then the first stop bit.
    After sample 15 of a bit, the next tick is sample 0 of the next bit.
  - **First stop bit**: at its sample 9, the frame is complete; the receiver returns to idle at once (ignoring any
    second stop bit) and the frame enters the FIFO.
- **FIFO**: 8 entries of `{data, parity_error, framing_error}`: `data` in the low `data_bits` bits (higher bits
  0), `parity_error` if parity is enabled and the received parity bit doesn't match the data (as the transmitter
  would have computed it), `framing_error` if the stop bit was 0. A completed frame is written at the end of its
  completing tick, unless the FIFO is full: then it's discarded and `rx_overrun` is 1 for one cycle, the next
  cycle.
- **Outputs**: `rx_valid` is 1 when the FIFO isn't empty, with the oldest entry on `rx_data`, `rx_parity_error` and
  `rx_framing_error` (don't-care when `rx_valid` is 0); it's removed at the end of a cycle with
  `rx_valid && rx_ready`.

Decisions use the FIFOs' state at the start of the cycle: an entry written in a cycle can't leave in that cycle,
and "full" and "empty" ignore entries leaving or arriving in the same cycle.

Reset (synchronous, active high, held for at least 2 cycles) empties both FIFOs and returns both directions to
idle.

## Interface

```systemverilog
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
```

Implementations deliver this module; their native component may use the language's natural interface (streams
or records for the FIFO ports, a configuration record), as for the other designs.

## Testbench

`tb/uart_tb.sv` runs a behavioral model in lockstep with the DUT and compares every output every cycle (`txd`,
`tx_ready`, `rx_valid`, `rx_overrun`, and `rx_data` and the error flags when `rx_valid`). It runs a sequence of
configurations, resetting between them, with:

- random host traffic: bursts of transmit requests (often filling the FIFO) and receive-side back-pressure (often
  letting the receive FIFO overflow);
- the receiver driven by a serial line model: random frames at a bit period skewed up to about 3% from nominal,
  random idle gaps, short glitches on the idle line (rejected as false starts), and injected parity and framing
  errors;
- a loopback phase (`txd` to `rxd`).

The last phase is the power workload. The testbench reports `PASS` with the frames transmitted and received and
counts of the receiver's error cases (overruns, parity and framing errors, rejected glitches). Its model is an
executable form of this spec; a SystemVerilog implementation written to validate the testbench passed it, and three
deliberately broken versions of that implementation (a single sample instead of the majority vote, an idle gap
between back-to-back frames, a combinational overrun flag) each failed it.

## Implementation guidance

- Write the design as a fluent user of the language would. This design favors state machines and sequential
  control: languages with FSM constructs, sequential or "algorithm" styles, or standard FIFOs should use them.
- Mark the core (`BEGIN-CORE`/`END-CORE`) and the component (`BEGIN-COMPONENT`/`END-COMPONENT`), following
  `../../METRICS.md` ("Code tiers", "Core regions").

## Variants

As for the ring (`../ring/SPEC.md` "Variants"), plus:

- **`@low-power`**: as defined there; the UART is idle most of the time, so most of its state can be gated.
- **`@sequential`**: where a language offers a sequential style besides RTL (FSM-generating sequential code,
  "algorithms", threads, scheduled processes), the UART written in that style, to compare the two in the same
  language. Such styles choose their own cycle timing, which the cycle-exact testbench rejected for every one in
  the base implementations, so this variant meets the spec only up to timing and is checked by its own testbench,
  `tb@sequential/uart_tb.sv` (the flow uses a variant's `tb@<variant>/` when there is one):
  - **Still required**: the configuration, framing, FIFO interfaces (valid/ready; an entry stays on `rx_*` until
    taken) and error flags as above; each accepted byte sent, in order, as a frame whose every bit holds steady
    through the middle half of its nominal 16-tick period, measured from the frame's start edge; each frame on
    `rxd` received, in order, decoded as above (the line's skew of up to 3% and glitches of up to 5 ticks are
    within what sampling near each bit's middle tolerates), except frames that find the receive FIFO full, which
    are dropped with a pulse of `rx_overrun` each.
  - **Not checked**: the cycle on which a frame starts, entries move or flags are raised; FIFO capacity; the
    majority vote (any sampling that meets the above).
  - **Line conditions**: the line idles for a bit time after each glitch, and a framing error's stop bit is low
    throughout and followed by an idle longer than a frame. That low stop bit is a break, after which a receiver
    may decode one more frame from the line; the testbench tolerates one such entry after each framing error.

  The same traffic as the base testbench, scored by transaction; it reports the frames sent and received, overruns,
  error counts, glitches and break frames, and promptness (not checked): the mean idle between back-to-back frames
  and the mean latency from a received frame's stop-bit middle to its entry appearing, in tenths of a cycle. All 21 base implementations pass it; four broken versions of the
  SystemVerilog one fail it (a 15-tick bit, inverted parity, a frame dropped without `rx_overrun`, one stop bit
  where two are configured) and two looser ones pass (frames starting a tick late, `rx_overrun` a cycle late).
  Power is from its last phase, the same loopback traffic as the base testbench's, so comparable but not identical.

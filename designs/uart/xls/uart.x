// The UART (../SPEC.md) in DSLX (XLS): one proc whose state is the prescaler, the transmitter's and receiver's state
// machines (pure step functions over their state structs, their phases an enum) and the two FIFOs.
// codegen.flags schedules it as one stage without I/O flops, so each activation is one cycle. The host's transmit
// channel is received while the FIFO isn't full (its rdy is tx_ready); the receive side is a pop-request channel
// received while the FIFO isn't empty (its rdy is rx_valid, its vld rx_ready), with the head sent every cycle.
//
// The FIFOs are state, not XLS channel FIFOs: a channel with `#[channel(depth=8, bypass=false,
// register_push_outputs=true)]` has the spec's timing, but only between procs, and the forwarding proc's receive of
// the host channel drives its rdy from the activation (`vld & push_ready`, or `push_ready | !vld` when
// non-blocking), not the FIFO's fullness; and a sender can't see that a FIFO is full without blocking, which the
// receiver needs to drop a frame and flag an overrun. Likewise the receive FIFO's output isn't a channel with
// backpressure: a blocked send would stall the whole proc (DSLX has no non-blocking send).
// BEGIN-COMPONENT
#![feature(explicit_state_access)]
#![feature(generics)]

// BEGIN-CORE
enum Parity : u2 { NONE = 0, EVEN = 1, ODD = 2 }

// END-CORE
struct Config { divisor: u16, data_bits: u4, parity: Parity, stop_bits: u1 }

// BEGIN-CORE
struct RxFrame { data: u9, parity_error: bool, framing_error: bool }

// A FIFO of 8 entries. Its pointers have a wrap bit, to tell full from empty.
const DEPTH = u32:8;

struct Fifo<T: type> { items: T[DEPTH], wr: u4, rd: u4 }

fn full<T: type>(f: Fifo<T>) -> bool { f.wr == !f.rd[3:4] ++ f.rd[0:3] }

fn empty<T: type>(f: Fifo<T>) -> bool { f.wr == f.rd }

fn oldest<T: type>(f: Fifo<T>) -> T { f.items[f.rd[0:3]] }

// The FIFO at the end of a cycle with the given push and pop (decided from its state at the start).
fn fifo_next<T: type>(f: Fifo<T>, push: bool, item: T, pop: bool) -> Fifo<T> {
    Fifo {
        items: if push { update(f.items, f.wr[0:3], item) } else { f.items },
        wr: if push { f.wr + u4:1 } else { f.wr },
        rd: if pop { f.rd + u4:1 } else { f.rd },
    }
}

// The parity bit for d (its bits above data_bits are ignored).
fn parity_bit(c: Config, d: u9) -> u1 {
    xor_reduce(d & !(all_ones!<u9>() << c.data_bits)) ^ (c.parity == Parity::ODD) as u1
}

enum Phase : u3 { IDLE = 0, START = 1, DATA = 2, PARITY = 3, STOP = 4 }

// The transmitter: `sub` counts ticks within the bit, `bit` the data or stop bit, and `shift` holds the data
// from the current data bit up.
struct Tx { phase: Phase, sub: u4, bit: u4, shift: u9, parity: u1, txd: u1 }

// One tick: the new state, and whether it takes the oldest entry from the FIFO (starting a frame from idle, or back
// to back at the end of the last stop bit).
fn transmit(c: Config, s: Tx, next: u9, available: bool) -> (Tx, bool) {
    let bit_done = s.sub == u4:15;
    if available && (s.phase == Phase::IDLE || s.phase == Phase::STOP && bit_done && s.bit == c.stop_bits as u4) {
        (Tx { phase: Phase::START, sub: u4:0, shift: next, parity: parity_bit(c, next), txd: u1:0, ..s }, true)
    } else if s.phase == Phase::IDLE {
        (s, false)
    } else if !bit_done {
        (Tx { sub: s.sub + u4:1, ..s }, false)
    } else {
        let s = Tx { sub: u4:0, ..s };
        let s = match s.phase {
            Phase::START => Tx { phase: Phase::DATA, bit: u4:0, txd: s.shift[0:1], ..s },
            Phase::DATA => if s.bit != c.data_bits - u4:1 {
                Tx { bit: s.bit + u4:1, shift: s.shift >> 1, txd: s.shift[1:2], ..s }
            } else if c.parity == Parity::NONE {
                Tx { phase: Phase::STOP, bit: u4:0, txd: u1:1, ..s }
            } else {
                Tx { phase: Phase::PARITY, bit: u4:0, txd: s.parity, ..s }
            },
            Phase::PARITY => Tx { phase: Phase::STOP, txd: u1:1, ..s },
            _ => if s.bit == c.stop_bits as u4 { Tx { phase: Phase::IDLE, ..s } }
                 else { Tx { bit: s.bit + u4:1, ..s } },
        };
        (s, false)
    }
}

// The receiver: the phase is the bit whose sample 9 comes next; `sub` counts samples (wrapping after 15), and
// `last` holds samples 7 and 8.
struct Rx { phase: Phase, sub: u4, bit: u4, last: u2, data: u9, parity_error: bool }

// One tick: the new state, and the frame completed at this tick, if any.
fn receive(c: Config, s: Rx, line: u1) -> (Rx, bool, RxFrame) {
    let sub = s.sub + u4:1;
    let v = (s.last[0:1] & s.last[1:2]) | (s.last[0:1] & line) | (s.last[1:2] & line);  // samples 7, 8 and 9
    let sampled = Rx { sub, last: if sub == u4:7 || sub == u4:8 { s.last[0:1] ++ line } else { s.last }, ..s };
    let none = zero!<RxFrame>();
    if s.phase == Phase::IDLE {
        if line == u1:0 { (Rx { phase: Phase::START, sub: u4:0, ..s }, false, none) } else { (s, false, none) }
    } else if sub != u4:9 {
        (sampled, false, none)
    } else {
        match s.phase {
            Phase::START => if v == u1:1 {
                (Rx { phase: Phase::IDLE, ..sampled }, false, none)  // A glitch, not a start bit.
            } else {
                (Rx { phase: Phase::DATA, bit: u4:0, data: u9:0, parity_error: false, ..sampled }, false, none)
            },
            Phase::DATA => {
                let phase = if s.bit + u4:1 < c.data_bits {
                    Phase::DATA
                } else if c.parity == Parity::NONE {
                    Phase::STOP
                } else {
                    Phase::PARITY
                };
                (Rx { phase, bit: s.bit + u4:1, data: bit_slice_update(s.data, s.bit, v), ..sampled }, false, none)
            },
            Phase::PARITY =>
                (Rx { phase: Phase::STOP, parity_error: v != parity_bit(c, s.data), ..sampled }, false, none),
            _ => (Rx { phase: Phase::IDLE, ..sampled }, true,  // The first stop bit: the frame is complete.
                  RxFrame { data: s.data, parity_error: s.parity_error, framing_error: v == u1:0 }),
        }
    }
}

// END-CORE
pub proc uart {
    settings: chan<Config> in,
    tx: chan<u9> in,
    txd: chan<u1> out,
    rxd: chan<u1> in,
    rx: chan<RxFrame> out,
    rx_pop: chan<()> in,
    rx_overrun: chan<bool> out,
    // BEGIN-CORE
    prescaler: u16,
    tx_fifo: Fifo<u9>,
    tx_state: Tx,
    sync: u2,  // The rxd synchronizer, its output in bit 1.
    rx_state: Rx,
    rx_fifo: Fifo<RxFrame>,
    overrun: bool,
    // END-CORE
}

impl uart {
    fn new(settings: chan<Config> in, tx: chan<u9> in, txd: chan<u1> out, rxd: chan<u1> in, rx: chan<RxFrame> out,
           rx_pop: chan<()> in, rx_overrun: chan<bool> out) -> Self {
        // BEGIN-CORE
        Self {
            settings, tx, txd, rxd, rx, rx_pop, rx_overrun,
            prescaler: u16:0,
            tx_fifo: zero!<Fifo<u9>>(),
            tx_state: Tx { phase: Phase::IDLE, sub: u4:0, bit: u4:0, shift: u9:0, parity: u1:0, txd: u1:1 },
            sync: u2:0b11,
            rx_state: Rx { phase: Phase::IDLE, sub: u4:0, bit: u4:0, last: u2:0, data: u9:0, parity_error: false },
            rx_fifo: zero!<Fifo<RxFrame>>(),
            overrun: false,
        }
        // END-CORE
    }

    // BEGIN-CORE
    fn next(self) {
        let (prescaler, tx_fifo, tx_state, sync, rx_state, rx_fifo) = (
            read(self.prescaler), read(self.tx_fifo), read(self.tx_state), read(self.sync), read(self.rx_state),
            read(self.rx_fifo),
        );
        // END-CORE
        send(join(), self.txd, tx_state.txd);
        send(join(), self.rx_overrun, read(self.overrun));
        let (_, c) = recv(join(), self.settings);
        let (_, rxd) = recv(join(), self.rxd);
        // BEGIN-CORE
        send(join(), self.rx, oldest(rx_fifo));
        let (_, tx_data, push) = recv_if_non_blocking(join(), self.tx, !full(tx_fifo), u9:0);
        let (_, _, pop) = recv_if_non_blocking(join(), self.rx_pop, !empty(rx_fifo), ());

        let tick = prescaler == c.divisor - u16:1;
        let (tx_state, take) =
            if tick { transmit(c, tx_state, oldest(tx_fifo), !empty(tx_fifo)) } else { (tx_state, false) };
        let (rx_state, done, frame) =
            if tick { receive(c, rx_state, sync[1:2]) } else { (rx_state, false, zero!<RxFrame>()) };

        write(self.prescaler, if tick { u16:0 } else { prescaler + u16:1 });
        write(self.tx_fifo, fifo_next(tx_fifo, push, tx_data, take));
        write(self.tx_state, tx_state);
        write(self.sync, sync[0:1] ++ rxd);
        write(self.rx_state, rx_state);
        write(self.rx_fifo, fifo_next(rx_fifo, done && !full(rx_fifo), frame, pop));
        write(self.overrun, done && full(rx_fifo));
    }
    // END-CORE
}
// END-COMPONENT

// The UART (../SPEC.md "Variants", @sequential) in DSLX (XLS), as XLS intends procs: a network of procs joined by
// blocking channels, the FIFOs channel FIFOs, each proc scheduled by the compiler for a target clock (codegen.flags).
// The transmitter (an activation per bit) and receiver (an activation per sample) use only blocking receives and
// sends: their behavior depends only on the data on their channels, not on timing. An activation can't wait, though,
// so time is counted where XLS's docs say timing-sensitive code belongs, in small procs activated every cycle with
// non-blocking receives (in effect RTL): the PHY (the prescaler, the rxd synchronizer, and txd held for 16 ticks per
// bit) and the receive FIFO's gate, which counts the FIFO's room, since a blocking send can't test for it, to drop a
// frame with an overrun when it's full.
// BEGIN-COMPONENT
#![feature(explicit_state_access)]
#![feature(channel_attributes)]

// BEGIN-CORE
enum Parity : u2 { NONE = 0, EVEN = 1, ODD = 2 }

// END-CORE
struct Config { divisor: u16, data_bits: u4, parity: Parity, stop_bits: u1 }

// BEGIN-CORE
struct RxFrame { data: u9, parity_error: bool, framing_error: bool }

// The parity bit sent with data (which has no bits above data_bits).
fn parity_bit(c: Config, data: u9) -> u1 { xor_reduce(data) ^ (c.parity == Parity::ODD) as u1 }

fn has_parity(c: Config) -> u4 { (c.parity != Parity::NONE) as u4 }

// The transmitter: an activation per bit, sent to the PHY (blocking until the PHY takes it, as the previous bit ends);
// between frames, it waits for the next byte.
proc Transmitter {
    settings: chan<Config> in,
    bytes: chan<u9> in,
    line: chan<u1> out,
    frame: u13,  // The frame's bits after the current one, LSB first,
    left: u4,  // and how many.
}

impl Transmitter {
    fn new(settings: chan<Config> in, bytes: chan<u9> in, line: chan<u1> out) -> Self {
        Self { settings, bytes, line, frame: u13:0, left: u4:0 }
    }

    fn next(self) {
        let (frame, left) = (read(self.frame), read(self.left));
        let (tok, c) = recv(join(), self.settings);
        let (tok, d) = recv_if(tok, self.bytes, left == u4:0, u9:0);
        let (frame, left) = if left == u4:0 {
            let data = d & ((u9:1 << c.data_bits) - u9:1);
            // A start bit, the data, the parity bit (if enabled) and stop bits.
            let frame = (all_ones!<u13>() << (c.data_bits + has_parity(c) + u4:1)) |
                        (parity_bit(c, data) as u13 << (c.data_bits + u4:1)) | (data as u13 << 1);
            (frame, c.data_bits + has_parity(c) + u4:2 + c.stop_bits as u4)
        } else {
            (frame, left)
        };
        send(tok, self.line, frame[0:1]);
        write(self.frame, frame >> 1);
        write(self.left, left - u4:1);
    }
}

// The receiver: an activation per sample of the line (16 per bit), counting samples from the start edge; a bit's
// value is the majority of its samples 7, 8 and 9.
struct Rx { busy: bool, t: u8, last: u2, data: u9, parity_error: bool }

proc Receiver {
    settings: chan<Config> in,
    samples: chan<u1> in,
    frames: chan<RxFrame> out,
    rx: Rx,
}

impl Receiver {
    fn new(settings: chan<Config> in, samples: chan<u1> in, frames: chan<RxFrame> out) -> Self {
        Self { settings, samples, frames, rx: zero!<Rx>() }
    }

    fn next(self) {
        let s = read(self.rx);
        let (tok, c) = recv(join(), self.settings);
        let (tok, line) = recv(tok, self.samples);
        let t = s.t + u8:1;
        let bit = (t >> 4) as u4;  // 0: start; 1 to data_bits: data; then parity (if enabled) and stop.
        let v = (s.last[0:1] & s.last[1:2]) | (line & (s.last[0:1] | s.last[1:2]));
        let decide = s.busy && t[0:4] == u4:9;
        let stop = decide && bit == c.data_bits + has_parity(c) + u4:1;
        let s = if !s.busy {
            Rx { busy: line == u1:0, t: u8:0, data: u9:0, parity_error: false, ..s }
        } else if !decide {
            Rx { t, last: s.last[0:1] ++ line, ..s }
        } else if bit == u4:0 {
            Rx { busy: v == u1:0, t, ..s }  // (If 1, a glitch.)
        } else if bit <= c.data_bits {
            Rx { t, data: bit_slice_update(s.data, bit - u4:1, v), ..s }
        } else if !stop {
            Rx { t, parity_error: v != parity_bit(c, s.data), ..s }
        } else {
            Rx { busy: false, ..s }
        };
        send_if(tok, self.frames, stop, RxFrame { data: s.data, parity_error: s.parity_error, framing_error: v == u1:0 });
        write(self.rx, s);
    }
}

// The PHY: an activation per cycle, it counts ticks, sends the synchronized rxd to the receiver at each, and holds
// each bit from the transmitter on txd for 16 (idling at 1).
proc Phy {
    settings: chan<Config> in,
    rxd: chan<u1> in,
    samples: chan<u1> out,
    tx_bits: chan<u1> in,
    txd: chan<u1> out,
    prescaler: u16,
    sync: u2,  // Its output in bit 1.
    tx: u1,
    ticks: u4,  // Left in the bit on txd.
}

impl Phy {
    fn new(settings: chan<Config> in, rxd: chan<u1> in, samples: chan<u1> out, tx_bits: chan<u1> in, txd: chan<u1> out)
        -> Self {
        Self { settings, rxd, samples, tx_bits, txd, prescaler: u16:0, sync: u2:0b11, tx: u1:1, ticks: u4:0 }
    }

    fn next(self) {
        let (prescaler, sync, tx, ticks) = (read(self.prescaler), read(self.sync), read(self.tx), read(self.ticks));
        let (tok, c) = recv(join(), self.settings);
        let (tok, rxd) = recv(tok, self.rxd);
        send(tok, self.txd, tx);
        let tick = prescaler == c.divisor - u16:1;
        send_if(tok, self.samples, tick, sync[1:2]);
        let (_, bit, next) = recv_if_non_blocking(tok, self.tx_bits, tick && ticks == u4:0, u1:1);
        write(self.prescaler, if tick { u16:0 } else { prescaler + u16:1 });
        write(self.sync, sync[0:1] ++ rxd);
        if tick && ticks == u4:0 {
            write(self.tx, bit);
            write(self.ticks, if next { u4:15 } else { u4:0 });
        } else {
            write(self.ticks, ticks - tick as u4);
        }
    }
}

// The receive FIFO's gate: an activation per cycle, it queues a frame if the FIFO has room, else drops it and signals
// an overrun.
const DEPTH = u32:8;

proc RxGate {
    frames: chan<RxFrame> in,
    fifo: chan<RxFrame> out,
    freed: chan<()> in,
    overrun: chan<()> out,
    room: u4,
}

impl RxGate {
    fn new(frames: chan<RxFrame> in, fifo: chan<RxFrame> out, freed: chan<()> in, overrun: chan<()> out) -> Self {
        Self { frames, fifo, freed, overrun, room: DEPTH as u4 }
    }

    fn next(self) {
        let room = read(self.room);
        let (tok, frame, arrived) = recv_non_blocking(join(), self.frames, zero!<RxFrame>());
        let (_, _, freed) = recv_non_blocking(join(), self.freed, ());
        let keep = arrived && room != u4:0;
        send_if(tok, self.fifo, keep, frame);
        send_if(tok, self.overrun, arrived && !keep, ());
        write(self.room, room - keep as u4 + freed as u4);
    }
}

// The receive FIFO's host port: alternately takes an entry from the FIFO, freeing its room, and offers it to the host.
// (Not both in one activation: a send ordered after another in the same pipeline stage can complete first.)
proc RxPort {
    fifo: chan<RxFrame> in,
    rx: chan<RxFrame> out,
    freed: chan<()> out,
    held: (bool, RxFrame),
}

impl RxPort {
    fn new(fifo: chan<RxFrame> in, rx: chan<RxFrame> out, freed: chan<()> out) -> Self {
        Self { fifo, rx, freed, held: (false, zero!<RxFrame>()) }
    }

    fn next(self) {
        let (held, frame) = read(self.held);
        let (tok, frame) = recv_if(join(), self.fifo, !held, frame);
        send_if(tok, self.freed, !held, ());
        send_if(tok, self.rx, held, frame);
        write(self.held, (!held, frame));
    }
}

// END-CORE
// The transmit FIFO's host port. (Only channels declared in the design are FIFOs, not the host's.)
proc TxPort {
    tx: chan<u9> in,
    fifo: chan<u9> out,
}

impl TxPort {
    fn new(tx: chan<u9> in, fifo: chan<u9> out) -> Self { Self { tx, fifo } }

    fn next(self) {
        let (tok, d) = recv(join(), self.tx);
        send(tok, self.fifo, d);
    }
}

// The UART. A channel has one receiver, so the settings come on one per proc reading them.
pub proc uart {
    settings: chan<Config>[3] in,
}

impl uart {
    fn new(settings: chan<Config>[3] in, tx: chan<u9> in, txd: chan<u1> out, rxd: chan<u1> in,
           rx: chan<RxFrame> out, rx_overrun: chan<()> out) -> Self {
        // BEGIN-CORE
        let (tx_fifo_in, tx_fifo) = #[channel(depth=8)] chan<u9>("tx_fifo");
        let (tx_bits_out, tx_bits) = #[channel(depth=0)] chan<u1>("tx_bits");
        let (samples_out, samples) = #[channel(depth=0)] chan<u1>("samples");
        let (frames_out, frames) = #[channel(depth=0)] chan<RxFrame>("frames");
        // (Registered push outputs: otherwise RxGate, the FIFO, RxPort and freed form a combinational loop.)
        let (rx_fifo_in, rx_fifo) = #[channel(depth=8, register_push_outputs=true)] chan<RxFrame>("rx_fifo");
        let (freed_out, freed) = #[channel(depth=0)] chan<()>("freed");
        TxPort::new(tx, tx_fifo_in).spawn();
        Transmitter::new(settings[0], tx_fifo, tx_bits_out).spawn();
        Phy::new(settings[1], rxd, samples_out, tx_bits, txd).spawn();
        Receiver::new(settings[2], samples, frames_out).spawn();
        RxGate::new(frames, rx_fifo_in, freed, rx_overrun).spawn();
        RxPort::new(rx_fifo, rx, freed_out).spawn();
        // END-CORE
        Self { settings }
    }

    fn next(self) { }
}
// END-COMPONENT

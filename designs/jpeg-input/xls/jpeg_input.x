// core_jpeg's jpeg_input (../SPEC.md) in DSLX (XLS): one proc whose state is the parser, scheduled (codegen.flags)
// as one stage without I/O flops, so each activation is one cycle. Its ports are two always-valid channels, one
// struct of the inputs and one of the outputs, which adapter.sv unpacks into the original's ports: XLS can't name
// the clock (always `clk`), prefixes channel ports (`_inputs`), and gives every channel valid/ready ports. The
// streams aren't XLS channels, because the input's accept depends on the byte itself (a stuffed 00 after FF is
// accepted without the downstream's) and on inport_last_i, and a receive's predicate can't depend on its data;
// and a backpressured send would stall the whole activation, where the original keeps detecting markers.
// BEGIN-COMPONENT
#![feature(explicit_state_access)]

pub struct Inputs {
    inport_valid: bool,
    inport_data: u32,
    inport_strb: u4,
    inport_last: bool,
    dqt_cfg_accept: bool,
    dht_cfg_accept: bool,
    data_accept: bool,
}

pub struct Outputs {
    inport_accept: bool,
    img_start: bool,
    img_end: bool,
    img_width: u16,
    img_height: u16,
    img_mode: u2,
    img_dqt_table_y: u2,
    img_dqt_table_cb: u2,
    img_dqt_table_cr: u2,
    dqt_cfg_valid: bool,
    dqt_cfg_data: u8,
    dqt_cfg_last: bool,
    dht_cfg_valid: bool,
    dht_cfg_data: u8,
    dht_cfg_last: bool,
    data_valid: bool,
    data_data: u8,
    data_last: bool,
}

// BEGIN-CORE
// A byte after FF: the markers the parser acts on. SKIP starts a segment it skips (APPn, COM, and the unsupported
// SOF2, DRI and RSTn); PAD is the 00 stuffed after an FF data byte.
enum Marker : u4 { NONE = 0, SOI = 1, EOI = 2, PAD = 3, SOF0 = 4, DQT = 5, DHT = 6, SOS = 7, SKIP = 8 }

fn marker(previous: u8, b: u8) -> Marker {
    if previous != u8:0xFF {
        Marker::NONE
    } else {
        match b {
            u8:0xD8 => Marker::SOI,
            u8:0xD9 => Marker::EOI,
            u8:0x00 => Marker::PAD,
            u8:0xC0 => Marker::SOF0,
            u8:0xDB => Marker::DQT,
            u8:0xC4 => Marker::DHT,
            u8:0xDA => Marker::SOS,
            u8:0xC2 | u8:0xDD | u8:0xD0..u8:0xD8 | u8:0xE0..=u8:0xEF | u8:0xFE => Marker::SKIP,
            _ => Marker::NONE,
        }
    }
}

// The parser waits for SOI (IDLE), then for markers (ACTIVE); a segment's two length bytes are followed by its
// body; SOS's body is followed by the entropy-coded data (SCAN) up to EOI.
enum Step : u3 { IDLE = 0, ACTIVE = 1, LENGTH_HI = 2, LENGTH_LO = 3, BODY = 4, SCAN = 5 }

enum Segment : u3 { SKIP = 0, DQT = 1, DHT = 2, SOS = 3, SOF = 4 }

enum Mode : u2 { MONOCHROME = 0, YCBCR_444 = 1, YCBCR_420 = 2, UNSUPPORTED = 3 }

// The frame header (SOF0) fields, per component (Y, Cb, Cr) its sampling factors and quantization table.
struct Frame { height: u16, width: u16, components: u8, factors: u8[3], tables: u2[3], mode: Mode }

const NO_FRAME = Frame { mode: Mode::UNSUPPORTED, ..zero!<Frame>() };

// The frame with SOF0 body byte i (wrapping at 64): precision, height, width, the component count, then 3 bytes
// per component: its id, sampling factors and table.
fn capture(f: Frame, i: u6, b: u8) -> Frame {
    match i {
        u6:1 => Frame { height: b ++ u8:0, ..f },
        u6:2 => Frame { height: f.height[8:] ++ b, ..f },
        u6:3 => Frame { width: b ++ u8:0, ..f },
        u6:4 => Frame { width: f.width[8:] ++ b, ..f },
        u6:5 => Frame { components: b, ..f },
        u6:7 => Frame { factors: update(f.factors, u2:0, b), ..f },
        u6:8 => Frame { tables: update(f.tables, u2:0, b as u2), ..f },
        u6:10 => Frame { factors: update(f.factors, u2:1, b), ..f },
        u6:11 => Frame { tables: update(f.tables, u2:1, b as u2), ..f },
        u6:13 => Frame { factors: update(f.factors, u2:2, b), ..f },
        u6:14 => Frame { tables: update(f.tables, u2:2, b as u2), ..f },
        _ => f,
    }
}

fn mode(f: Frame) -> Mode {
    match (f.components, f.factors[0], f.factors[1], f.factors[2]) {
        (u8:1, _, _, _) => Mode::MONOCHROME,
        (u8:3, u8:0x11, u8:0x11, u8:0x11) => Mode::YCBCR_444,
        (u8:3, u8:0x22, u8:0x11, u8:0x11) => Mode::YCBCR_420,
        _ => Mode::UNSUPPORTED,
    }
}

// END-CORE
pub proc jpeg_input {
    inputs: chan<Inputs> in,
    outputs: chan<Outputs> out,
    // BEGIN-CORE
    lane: u2,  // The input word's byte being parsed.
    previous: u8,  // The last byte taken (0 after a word with last).
    step: Step,
    segment: Segment,
    length: u16,  // The segment body's bytes left.
    index: u6,  // Of the SOF0 body byte.
    frame: Frame,
    scan: (bool, u8),  // The entropy-coded byte taken last, if it's data, sent once the next byte shows it isn't EOI.
    started: bool,
    ended: bool,
    // END-CORE
}

impl jpeg_input {
    fn new(inputs: chan<Inputs> in, outputs: chan<Outputs> out) -> Self {
        Self {
            inputs, outputs,
            // BEGIN-CORE
            lane: u2:0, previous: u8:0, step: Step::IDLE, segment: Segment::SKIP, length: u16:0, index: u6:0,
            frame: NO_FRAME, scan: (false, u8:0), started: false, ended: true,
            // END-CORE
        }
    }

    fn next(self) {
        // BEGIN-CORE
        let (lane, previous, step, segment, length, index, frame, scan) = (
            read(self.lane), read(self.previous), read(self.step), read(self.segment), read(self.length),
            read(self.index), read(self.frame), read(self.scan),
        );
        // END-CORE
        let (_, i) = recv(join(), self.inputs);
        // BEGIN-CORE
        let valid = i.inport_valid;
        let b = if i.inport_strb[lane +: u1] { i.inport_data[lane as u32 * u32:8 +: u8] } else { u8:0 };
        let m = marker(previous, b);
        let ready = match (step, segment) {
            (Step::BODY, Segment::DQT) => i.dqt_cfg_accept,
            (Step::BODY, Segment::DHT) => i.dht_cfg_accept,
            (Step::SCAN, _) => i.data_accept || m == Marker::PAD,
            _ => true,
        };
        let take = valid && ready;
        let stream_end = take && i.inport_last;  // A word with last ends the stream (at its first byte).
        let body_done = take && length <= u16:1;

        let (next_step, next_segment) = match step {
            Step::IDLE => (if m == Marker::SOI { Step::ACTIVE } else { step }, segment),
            Step::ACTIVE => match m {
                Marker::EOI => (Step::IDLE, segment),
                Marker::SOF0 => (Step::LENGTH_HI, Segment::SOF),
                Marker::DQT => (Step::LENGTH_HI, Segment::DQT),
                Marker::DHT => (Step::LENGTH_HI, Segment::DHT),
                Marker::SOS => (Step::LENGTH_HI, Segment::SOS),
                Marker::SKIP => (Step::LENGTH_HI, Segment::SKIP),
                _ => (step, segment),
            },
            Step::LENGTH_HI => (if valid { Step::LENGTH_LO } else { step }, segment),
            Step::LENGTH_LO => (if valid { Step::BODY } else { step }, segment),
            Step::BODY => (
                if !body_done {
                    step
                } else if segment == Segment::SOS {
                    Step::SCAN
                } else {
                    Step::ACTIVE
                }, segment,
            ),
            _ => (if m == Marker::EOI { Step::IDLE } else { step }, segment),
        };
        let next_step = if stream_end { Step::IDLE } else { next_step };

        let in_sof = step == Step::BODY && segment == Segment::SOF;
        let next_frame = if m == Marker::SOF0 {
            NO_FRAME
        } else if in_sof && next_step == Step::ACTIVE {
            Frame { mode: mode(frame), ..capture(frame, index, b) }
        } else if in_sof {
            capture(frame, index, b)
        } else {
            frame
        };

        let img_start = read(self.started);
        let soi = step == Step::IDLE && m == Marker::SOI;
        let img_end = read(self.ended) || valid && m == Marker::EOI;
        let scanning = step == Step::SCAN;
        let (pending, data_data) = scan;
        let cfg_last = i.inport_last || length == u16:1;
        let inport_accept = (lane == u2:3 || i.inport_last) && ready;
        let dqt_cfg_valid = step == Step::BODY && segment == Segment::DQT && valid;
        let dht_cfg_valid = step == Step::BODY && segment == Segment::DHT && valid;
        let data_valid = pending && valid && m != Marker::EOI;
        let data_last = pending && valid && m == Marker::EOI;
        // END-CORE
        send(join(), self.outputs, Outputs {
            inport_accept, img_start, img_end, img_width: frame.width, img_height: frame.height,
            img_mode: frame.mode as u2, img_dqt_table_y: frame.tables[0], img_dqt_table_cb: frame.tables[1],
            img_dqt_table_cr: frame.tables[2], dqt_cfg_valid, dqt_cfg_data: b, dqt_cfg_last: cfg_last, dht_cfg_valid,
            dht_cfg_data: b, dht_cfg_last: cfg_last, data_valid, data_data, data_last,
        });
        // BEGIN-CORE
        write(self.lane, if stream_end { u2:0 } else if take { lane + u2:1 } else { lane });
        write(self.previous, if stream_end { u8:0 } else if take { b } else { previous });
        write(self.step, next_step);
        write(self.segment, next_segment);
        write(self.length, match step {
            Step::LENGTH_LO => b as u16 - u16:2,  // (The original ignores the length's high byte.)
            Step::BODY => if take { length - u16:1 } else { length },
            _ => length,
        });
        write(self.index, if in_sof && take { index + u6:1 } else if step == Step::LENGTH_HI { u6:0 } else { index });
        write(self.frame, next_frame);
        write(self.scan, if valid && i.data_accept {
            (scanning && m != Marker::PAD && m != Marker::EOI, b)
        } else if scanning {
            scan
        } else {
            (false, data_data)
        });
        write(self.started, if valid && m == Marker::SOS { false } else if soi { true } else { img_start });
        write(self.ended, if soi { false } else { img_end });
        // END-CORE
    }
}
// END-COMPONENT

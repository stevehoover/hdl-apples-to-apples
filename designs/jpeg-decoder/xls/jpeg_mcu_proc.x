// core_jpeg's jpeg_mcu_proc: Huffman decoding of the scan, block by block, from the bit buffer. A block starts when
// the dequantizer has space for it; then for each code: fetch (the bit buffer's next 32 bits), look the code up in its
// table (jpeg_dht, a cycle), and output its coefficient, popping the code and the coefficient's bits. The first code
// is the DC difference from the component's previous DC; the rest are AC coefficients after runs of zeros, to the end
// of the block. jpeg_mcu_id gives each block's id; after the image's last block, end-of-image blocks follow. A state
// struct, its step function and its outputs' functions of the state (jpeg_core.x says why).
// BEGIN-COMPONENT
import jpeg_dht;
import jpeg_mcu_id;

// BEGIN-CORE
// BEGIN-STITCH
// A coefficient (valid), at its position, of a block (its id: kind in [30:32]), and the block's end (with or without
// a coefficient): the stream from here to the dequantizer, and from there to the IDCT (row-major positions).
pub struct Coefficient { valid: bool, data: u16, idx: u6, id: u32, eob: bool }

// END-STITCH
enum State : u3 { IDLE = 0, FETCH = 1, LOOKUP = 2, OUTPUT = 3, END_BLOCK = 4, END_IMAGE = 5 }

pub struct McuProc {
    state: State,
    first: bool,  // The block's first code (the DC's) is next.
    coeff_idx: u7,  // The next coefficient's (64 at the block's end; at most 79).
    // The lookup: the code's length and symbol (run of zeros [4:8], coefficient size in bits [0:4]), and the 16 bits
    // after the code.
    width: u5,
    symbol: u8,
    rest: u16,
    coeff: u16,
    dc: u16,
    dc_pred: u16[3],
    push: bool,
    // BEGIN-STITCH
    ids: jpeg_mcu_id::McuId,
    // END-STITCH
}

pub const MCU_PROC = McuProc { first: true, ..zero!<McuProc>() };

// The bits consumed: the code and its coefficient's.
// BEGIN-STITCH
pub fn pop(m: McuProc) -> u6 {
    // END-STITCH
    if m.state == State::OUTPUT { m.width as u6 + m.symbol[0:4] as u6 } else { u6:0 }
}

// The lookup request: the table ({chrominance, AC}) and the next 16 bits.
// BEGIN-STITCH
pub fn lookup(m: McuProc, bits_valid: bool, window: u32) -> (bool, u2, u16) {
    // END-STITCH
    (m.state == State::FETCH && bits_valid, (m.ids.kind != jpeg_mcu_id::Kind::Y) ++ !m.first, window[16:32])
}

// Output, the cycle after OUTPUT (an EOB code's: not valid), or each cycle of an end-of-image block.
// BEGIN-STITCH
pub fn coefficient(m: McuProc) -> Coefficient {
    // END-STITCH
    Coefficient {
        valid: m.push && m.coeff_idx < u7:64, data: m.coeff, idx: m.coeff_idx[0:6],
        // BEGIN-STITCH
        id: jpeg_mcu_id::block_id(m.ids),
        // END-STITCH
        eob: m.state == State::END_BLOCK || m.state == State::END_IMAGE && m.push,
    }
}

// The coefficient's size's bits, sign-extended as T.81 F.2.2.1's EXTEND does (a leading 0 is negative).
fn extend(v: u16, n: u4) -> u16 {
    if n != u4:0 && (v >> (n - u4:1)) as u1 == u1:0 { v - (u16:1 << n) + u16:1 } else { v }
}

// BEGIN-STITCH
pub fn mcu_proc_next(m: McuProc, img_start: bool, img_end: bool, img_width: u16, img_mode: u2, bits_valid: bool,
                     window: u32, dht: jpeg_dht::Dht, blk_space: bool) -> McuProc {
    // END-STITCH
    let kind = m.ids.kind;
    // The sequence: a block's codes, or after the image's last block, end-of-image blocks (until the image ends).
    let start = m.state == State::IDLE && blk_space && (m.ids.end_of_image || bits_valid);
    let state = if img_start {
        State::IDLE
    } else {
        match m.state {
            State::IDLE => if !start { m.state } else if m.ids.end_of_image { State::END_IMAGE } else { State::FETCH },
            State::FETCH => if m.coeff_idx >= u7:63 { State::END_BLOCK }
                            else if bits_valid { State::LOOKUP } else { m.state },
            State::LOOKUP => if dht.valid { State::OUTPUT } else { m.state },
            State::OUTPUT => State::FETCH,
            State::END_BLOCK => State::IDLE,
            _ => if !img_end { State::IDLE } else { m.state },
        }
    };
    let looked_up = m.state == State::LOOKUP && dht.valid;

    // The coefficient: a DC coefficient's added to its component's previous DC (reset at each image's start).
    let size = m.symbol[0:4];
    let value = extend(m.rest >> (u16:16 - size as u16), size) +
        if m.coeff_idx == u7:0 { m.dc_pred[kind as u2] } else { u16:0 };
    let output = m.state == State::OUTPUT;
    McuProc {
        state,
        first: if m.state == State::IDLE { true } else if output { false } else { m.first },
        // The coefficient index: a step per code after the DC's, plus an AC code's run of zeros (ZRL, F0: 15 and its
        // own step), or to 64 at an end of block (EOB, 00).
        coeff_idx: if img_start || m.state == State::END_BLOCK {
            u7:0
        } else if m.state == State::FETCH && !m.first && bits_valid {
            m.coeff_idx + u7:1
        } else if output && m.coeff_idx != u7:0 {
            if m.symbol == u8:0 { u7:64 } else { m.coeff_idx + m.symbol[4:8] as u7 }
        } else {
            m.coeff_idx
        },
        width: if looked_up { dht.width } else { m.width },
        symbol: if looked_up { dht.value } else { m.symbol },
        rest: if looked_up { (window >> (u32:16 - dht.width as u32))[0:16] } else { m.rest },
        coeff: if output { value } else { m.coeff },
        dc: if output && m.coeff_idx == u7:0 { value } else { m.dc },
        dc_pred: if img_start {
            u16[3]:[0, ...]
        } else {
            update(m.dc_pred, (m.state != State::END_BLOCK) ++ kind as u2, m.dc)  // (Write enable: jpeg_core.x.)
        },
        push: output || m.state == State::END_IMAGE,
        // BEGIN-STITCH
        ids: jpeg_mcu_id::mcu_id_next(
            m.ids, img_start, img_end, img_width, img_mode, start, m.state == State::END_BLOCK),
        // END-STITCH
    }
}
// END-CORE
// END-COMPONENT

// core_jpeg's jpeg_bitbuffer: the scan's bytes into an eight-byte circular buffer, and its next 32 bits out, from
// any bit position: the decoder consumes a Huffman code and its coefficient's bits (up to 31) at once. Output is
// valid with at least 32 bits buffered, or any after the scan's end. A state struct, its step function and its
// outputs' functions of the state (jpeg_core.x says why).
// BEGIN-COMPONENT
// BEGIN-CORE
pub struct BitBuffer {
    ram: u8[8],
    wr_ptr: u6,  // In bits: byte [3:6], bit [0:3].
    rd_ptr: u6,
    count: u7,  // Bits buffered.
    drain: bool,  // The scan has ended.
}

// BEGIN-STITCH
pub fn accepting(b: BitBuffer) -> bool {
    // END-STITCH
    b.count <= u7:56
}

// BEGIN-STITCH
pub fn valid(b: BitBuffer) -> bool {
    // END-STITCH
    b.count >= u7:32 || b.drain && b.count != u7:0
}

// The next 32 bits, the first in bit 31: the five bytes from the read pointer's, shifted to its bit.
// BEGIN-STITCH
pub fn next_bits(b: BitBuffer) -> u32 {
    // END-STITCH
    let byte = b.rd_ptr[3:6];
    let window = b.ram[byte] ++ b.ram[byte + u3:1] ++ b.ram[byte + u3:2] ++ b.ram[byte + u3:3] ++ b.ram[byte + u3:4];
    (window << b.rd_ptr[0:3])[8:40]
}

// The buffer after a cycle: a scan byte (taken if accepting), the scan's end (with no byte), and the bits consumed
// (when valid). An image start empties it.
// BEGIN-STITCH
pub fn bitbuffer_next(b: BitBuffer, img_start: bool, in_valid: bool, data: u8, last: bool, pop_bits: u6) -> BitBuffer {
    // END-STITCH
    let push = in_valid && accepting(b);
    let pop = valid(b) && pop_bits != u6:0;
    let ram = update(b.ram, !(push && !img_start) ++ b.wr_ptr[3:6], data);  // (Write enable: jpeg_core.x.)
    if img_start {
        BitBuffer { ram, wr_ptr: u6:0, rd_ptr: u6:0, count: u7:0, drain: false }
    } else {
        BitBuffer {
            ram,
            wr_ptr: if push { b.wr_ptr + u6:8 } else { b.wr_ptr },
            rd_ptr: if pop { b.rd_ptr + pop_bits } else { b.rd_ptr },
            count: if push || pop {
                b.count + (if push { u7:8 } else { u7:0 }) - (if pop { pop_bits as u7 } else { u7:0 })
            } else {
                b.count
            },
            drain: if last { true } else { b.drain },
        }
    }
}
// END-CORE
// END-COMPONENT

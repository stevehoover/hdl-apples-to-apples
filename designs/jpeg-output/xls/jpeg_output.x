// core_jpeg's jpeg_output (../SPEC.md) in DSLX (XLS): the decoder's output stage. The 2-D IDCT's samples (each block's
// 64 in column order, with the block's id: its kind and position) are written by position into three block buffers,
// Y, Cb and Cr, and each Y block's id into a FIFO. Once a block is buffered in all three (4:2:0: a whole MCU), its
// pixels are read out one per cycle in raster order (in 4:2:0, each chroma sample for a 2x2 of pixels), converted to
// RGB and registered as the output, with their coordinates from the id.
//
// One proc, scheduled (codegen.flags) as one stage without I/O flops, so each activation is one cycle; its
// sub-blocks are pure step functions over their state structs (Buffer, specialized for Y and chroma, and Fifo),
// called from it, as for the uart. They aren't procs: the control decides each cycle's pop from the buffers' levels
// and outputs, and procs joined by channels can't form such a cycle (a proc's input ready is its outputs' readiness,
// so the readies would form a combinational loop; jpeg-idct2d's procs form a pipeline). The ports are two
// always-valid channels, a struct of the inputs and one of the outputs, unpacked by adapter.sv: the output's
// valid/accept isn't a channel's, since a blocked send would stall the whole stage, and the input's accept isn't a
// handshake (it's room for more blocks). Behavior is the original's, quirks included (noted "Original:"), but for
// one: all state resets, the RAMs and the id FIFO's entries included (XLS has no opting out), so after a reset, where
// the original shows a memory's stale contents (a buffer popped empty shows its RAM's last read; the FIFO's head is
// read when empty), this shows zeros (../../../toolchains/xls/README.md).
// BEGIN-COMPONENT
#![feature(explicit_state_access)]
#![feature(generics)]

import std;

pub struct Inputs {
    img_start: bool,
    img_mode: u2,
    img_width: u16,
    img_height: u16,
    inport_valid: bool,
    inport_data: u32,
    inport_idx: u6,
    inport_id: u32,
    outport_accept: bool,
}

pub struct Outputs {
    inport_accept: bool,
    outport_valid: bool,
    outport_width: u16,
    outport_height: u16,
    outport_pixel_x: u16,
    outport_pixel_y: u16,
    outport_pixel_r: u8,
    outport_pixel_g: u8,
    outport_pixel_b: u8,
    idle: bool,
}

// BEGIN-CORE
// A block buffer: a RAM of 64-sample blocks (2^AW samples), each sample written at its position in the block that the
// write count has reached, and read out in order (raster order; for 4:2:0 chroma, an MCU's pixels in turn) through an
// output stage: the RAM's registered read and a skid register, which keeps a sample offered but not taken.
struct Buffer<AW: u32> {
    ram: u32[u32:1 << AW],
    wr_ptr: uN[AW],
    rd_ptr: uN[AW],
    // The level: 32 bits, as the original's, since after an image's last pixel a 4:2:0 chroma level grows unbounded.
    level: u32,  // Samples written and not yet popped (4:2:0 chroma: pixels, four per sample).
    pix: u8,  // 4:2:0 chroma: the next read's pixel of the MCU (whose chroma block is in slot mcu),
    mcu: uN[AW - u32:6],
    up_addr: u6,  // and its sample's position in that block.
    rd_data: u32,
    rd_valid: bool,
    skid: bool,
    skid_data: u32,
}

// 4:2:0 chroma: pixel p of an MCU (in Y block p[6:8], row p[3:6], column p[0:3]) reads row p[7] ++ p[4:6] and column
// p[6] ++ p[1:3] of its chroma block.
fn chroma_pos(p: u8) -> u6 { p[7:8] ++ p[4:6] ++ p[6:7] ++ p[1:3] }

// The buffer after a cycle, of BLOCKS blocks; with CHROMA, read while more than one sample is counted.
// BEGIN-STITCH
fn buffer_next<BLOCKS: u32, CHROMA: bool, AW: u32 = {std::clog2(BLOCKS * u32:64)}>(
    b: Buffer<AW>, flush: bool, upsample: bool, push: bool, push_idx: u6, push_data: u32, pop: bool) -> Buffer<AW> {
    // END-STITCH
    let valid = b.rd_valid || b.skid;
    let popped = pop && valid;
    // A read is taken (the address advances) when there's a sample to read and the output stage is free or being
    // popped. (Original: a chroma buffer reads while its level counts more than one sample, including the one in its
    // output stage; the Y buffer while its write count is ahead of its reads.)
    let read_ok = if CHROMA { b.level > u32:1 } else { b.wr_ptr != b.rd_ptr };
    let advance = read_ok && (!valid || pop);
    // (Original: a flush doesn't clear up_addr, so an image's first read can use the last's.)
    let rd_addr = if upsample { b.mcu ++ b.up_addr } else { b.rd_ptr };
    let step = if push { if upsample { u32:4 } else { u32:1 } } else { u32:0 };
    Buffer {
        // The RAM: written whenever a sample comes (a flush doesn't stop it), and read every cycle, registered.
        // (Original: the read isn't held, and a pop with no sample shows it.) The write enable is the index's top bit
        // (out of range, a no-op, when not writing): XLS's optimizer turns `if push { update(..) } else { b.ram }`
        // into a write every cycle, of the sample or the RAM's own word read back, which hides the enable from
        // synthesis.
        ram: update(b.ram, !push ++ (b.wr_ptr >> 6) as uN[AW - u32:6] ++ push_idx, push_data),
        rd_data: b.ram[rd_addr],
        level: if flush { u32:0 } else if push || popped { b.level + step - popped as u32 } else { b.level },
        wr_ptr: if flush { uN[AW]:0 } else if push { b.wr_ptr + uN[AW]:1 } else { b.wr_ptr },
        rd_ptr: if flush { uN[AW]:0 } else if advance { b.rd_ptr + uN[AW]:1 } else { b.rd_ptr },
        pix: if flush { u8:0 } else if advance { b.pix + u8:1 } else { b.pix },
        mcu: if flush { zero!<uN[AW - u32:6]>() } else if advance && b.pix == u8:255 { b.mcu + uN[AW - u32:6]:1 }
             else { b.mcu },
        up_addr: if advance { chroma_pos(b.pix + u8:1) } else { b.up_addr },
        // The output stage: the sample read (if a read was taken), or the skid register's, which takes a read
        // sample that isn't popped and holds it until it is.
        rd_valid: !flush && advance,
        skid: !flush && valid && !pop,
        skid_data: if b.rd_valid && !b.skid && !pop { b.rd_data } else { b.skid_data },
    }
}

// The next sample (or, if there's none, the RAM's last read).
// BEGIN-STITCH
fn data<AW: u32>(b: Buffer<AW>) -> u32 {
    // END-STITCH
    if b.skid { b.skid_data } else { b.rd_data }
}

// A FIFO of eight values (pushes when full are dropped), its head readable even when empty. Hand-built: XLS's FIFOs
// are channels, which join procs (this is one), can't be flushed, and can't be read without popping or when empty.
// BEGIN-LIBRARY
struct Fifo<T: type> { items: T[8], wr: u3, rd: u3, count: u4 }

fn fifo_next<T: type>(f: Fifo<T>, flush: bool, push: bool, item: T, pop: bool) -> Fifo<T> {
    let push = push && f.count != u4:8;
    let pop = pop && f.count != u4:0;
    let items = update(f.items, !(push && !flush) ++ f.wr, item);  // (Write enable: as Buffer's RAM's.)
    if flush {
        Fifo { items, wr: u3:0, rd: u3:0, count: u4:0 }
    } else {
        Fifo {
            items,
            wr: if push { f.wr + u3:1 } else { f.wr },
            rd: if pop { f.rd + u3:1 } else { f.rd },
            count: if push == pop { f.count } else if push { f.count + u4:1 } else { f.count - u4:1 },
        }
    }
}
// END-LIBRARY

enum Mode : u2 { MONOCHROME = 0, YCBCR_444 = 1, YCBCR_420 = 2, UNSUPPORTED = 3 }

enum Kind : u2 { Y = 0, CB = 1, CR = 2, EOI = 3 }  // EOI: the blocks after an image's last.

struct BlockId { kind: Kind, y: u14, x: u16 }  // The block's position, in blocks.

// Color conversion (JFIF YCbCr to RGB, coefficients in 1/4096ths; samples are centered on 0), saturated.
fn saturate(v: s32) -> u8 { if v < s32:0 { u8:0 } else if v > s32:255 { u8:255 } else { v as u8 } }

struct Pixel { x: u16, y: u16, r: u8, g: u8, b: u8 }

// END-CORE
pub proc jpeg_output {
    inputs: chan<Inputs> in,
    outputs: chan<Outputs> out,
    // BEGIN-CORE
    // BEGIN-STITCH
    y: Buffer<9>,
    cb: Buffer<8>,
    cr: Buffer<8>,
    ids: Fifo<BlockId>,
    // END-STITCH
    active: bool,  // Reading out a block's 64 pixels (pix),
    pix: u6,
    quad: u2,  // the quad'th Y block of a 4:2:0 MCU.
    out_valid: bool,  // The output pixel.
    pixel: Pixel,
    idle: bool,
    // END-CORE
}

impl jpeg_output {
    fn new(inputs: chan<Inputs> in, outputs: chan<Outputs> out) -> Self {
        Self {
            inputs, outputs,
            // BEGIN-CORE
            // BEGIN-STITCH
            y: zero!<Buffer<9>>(), cb: zero!<Buffer<8>>(), cr: zero!<Buffer<8>>(), ids: zero!<Fifo<BlockId>>(),
            // END-STITCH
            active: false, pix: u6:0, quad: u2:0, out_valid: false, pixel: zero!<Pixel>(), idle: true,
            // END-CORE
        }
    }

    fn next(self) {
        let (tok, i) = recv(join(), self.inputs);
        // BEGIN-CORE
        let (y, cb, cr, ids, active, pix, quad, out_valid, pixel, idle) = (
            read(self.y), read(self.cb), read(self.cr), read(self.ids), read(self.active), read(self.pix),
            read(self.quad), read(self.out_valid), read(self.pixel), read(self.idle),
        );
        let mode = i.img_mode as Mode;

        // Samples go to their kind's buffer, end-of-image blocks' to all three; each Y block's id, with its first
        // sample, to the FIFO. The FIFO's head is the oldest Y block's: the one being output.
        let in_id = BlockId { kind: i.inport_id[30:32] as Kind, y: i.inport_id[16:30], x: i.inport_id[0:16] };
        let push_y = i.inport_valid && (in_id.kind == Kind::Y || in_id.kind == Kind::EOI);
        let push_cb = i.inport_valid && (in_id.kind == Kind::CB || in_id.kind == Kind::EOI);
        let push_cr = i.inport_valid && (in_id.kind == Kind::CR || in_id.kind == Kind::EOI);
        let upsample = mode == Mode::YCBCR_420;
        let id = ids.items[ids.rd];
        let pop = active && (!out_valid || i.outport_accept);
        // BEGIN-STITCH
        write(self.y, buffer_next<u32:8, false>(y, i.img_start, false, push_y, i.inport_idx, i.inport_data, pop));
        write(self.cb, buffer_next<u32:4, true>(cb, i.img_start, upsample, push_cb, i.inport_idx, i.inport_data, pop));
        write(self.cr, buffer_next<u32:4, true>(cr, i.img_start, upsample, push_cr, i.inport_idx, i.inport_data, pop));
        write(self.ids, fifo_next(ids, i.img_start, push_y && i.inport_idx == u6:0, in_id, pop && pix == u6:63));
        // END-STITCH

        // Blocks are taken while there's room for two more Y blocks and a chroma block's worth of 4:2:0 pixels, and
        // always once idle. (Original: the Cr level stands for both chroma buffers'.)
        let inport_accept = y.level <= u32:384 && cr.level <= u32:128 || idle;

        // Read-out: a block's 64 pixels, one per cycle that the output register is free, from when it's buffered
        // (4:2:0: its whole MCU, for the first of the MCU's four Y blocks). (Original: an unsupported mode waits as
        // 4:2:0 does.)
        if i.img_start {
            write(self.active, false);
            write(self.pix, u6:0);
            write(self.quad, u2:0);
        } else if !active {
            write(self.active, match mode {
                Mode::MONOCHROME => y.level >= u32:64,
                Mode::YCBCR_444 => y.level >= u32:64 && cb.level >= u32:64 && cr.level >= u32:64,
                _ => quad != u2:0 || y.level >= u32:256 && cb.level >= u32:256 && cr.level >= u32:256,
            });
        } else if pop {
            write(self.pix, pix + u6:1);
            if pix == u6:63 {
                write(self.active, false);
                if upsample { write(self.quad, quad + u2:1) } else { () };
            } else { () };
        } else { () };

        let luma = s32:128 + data(y) as s32;
        let (cb, cr) = (data(cb) as s32, data(cr) as s32);
        let (r, g, b) = if mode == Mode::MONOCHROME {
            (luma, luma, luma)
        } else {
            (
                luma + (cr * s32:5743 >> 12),  // 1.402 Cr
                luma - (cb * s32:1410 >> 12) - (cr * s32:2925 >> 12),  // 0.34414 Cb, 0.71414 Cr
                luma + (cb * s32:7258 >> 12),  // 1.772 Cb
            )
        };

        // The output pixel, registered as it's popped (at its block's position x 8, plus its column and row), valid
        // unless it's an end-of-image block's.
        if !out_valid || i.outport_accept { write(self.out_valid, active && id.kind != Kind::EOI) } else { () };
        if pop {
            write(self.pixel, Pixel {
                x: id.x[0:13] ++ pix[0:3], y: id.y[0:13] ++ pix[3:6], r: saturate(r), g: saturate(g), b: saturate(b),
            });
        } else { () };

        // Idle from reset, and from when an end-of-image block is the oldest, until the next image.
        if i.img_start {
            write(self.idle, false);
        } else if ids.count != u4:0 && id.kind == Kind::EOI {
            write(self.idle, true);
        } else { () };
        // END-CORE
        send(tok, self.outputs, Outputs {
            inport_accept, outport_valid: out_valid, outport_width: i.img_width, outport_height: i.img_height,
            outport_pixel_x: pixel.x, outport_pixel_y: pixel.y, outport_pixel_r: pixel.r, outport_pixel_g: pixel.g,
            outport_pixel_b: pixel.b, idle,
        });
    }
}
// END-COMPONENT

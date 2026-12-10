// core_jpeg's 2-D IDCT, jpeg_idct (../../jpeg-idct2d/SPEC.md), in DSLX (XLS):
//
//   coefficients -> Buffer (4 blocks)  -> Idct (rows)    -> Buffer (2 blocks, read by column)
//                -> Idct (columns)     -> results, with the block's id from a FIFO of eight
//
// The jpeg-idct2d design's (../../jpeg-idct2d/xls/jpeg_idct.x), copied as a team reuses its own modules, and adapted to
// compose in one proc (jpeg_core.x says why): there, a network of procs joined by channels; here, each proc's members
// are a state struct (Buffer, idct::Idct, and Idct2d for the top proc's FIFO and its sub-blocks), its activation a
// step function of the state and its inputs (buffer_next, idct::idct_next, idct2d_next), and its sends functions of
// the state alone (read_out, idct::result, result). Each depth-0 channel becomes a call's argument. The logic is
// unchanged; what the channels forced is gone: the transpose buffer's unused `last` and `ready` channels (now
// arguments it ignores), one image-start channel per proc, and the receives' zero data when nothing is sent. The
// banks' and the id FIFO's writes, predicated state writes there, are update(a, !we ++ i, v) here (jpeg_core.x "Write
// enables"), as are the written flags'. One change works around an XLS optimizer bug: a buffer's
// complete flags are a bit vector, not a bool array, with which the transpose buffer's writes to its second block
// were optimized away (../../../toolchains/xls/README.md).
// The sub-blocks' interfaces are stitching (METRICS.md "Code tiers"). The input buffer takes coefficients only while
// it has space (inport_accept), as there.
// BEGIN-COMPONENT
import idct;

// BEGIN-CORE
// Bank k holds values 2k and 2k+1 of each row (TRANSPOSE: of each column), so that a cycle reads one from each. A
// value's address in its bank: its block, then its row (column) and which of the pair it is.
fn bank<TRANSPOSE: bool>(idx: u6) -> u2 { if TRANSPOSE { idx[4:6] } else { idx[1:3] } }

fn offset<TRANSPOSE: bool>(idx: u6) -> u4 { if TRANSPOSE { idx[0:4] } else { idx[3:6] ++ idx[0:1] } }

// The value bank k outputs at read-out position pos (row or column pos[3:6], index pos[0:3]).
fn value<TRANSPOSE: bool>(pos: u6, k: u2) -> u6 {
    let odd = pos[0:1] ^ pos[2:3];
    if TRANSPOSE { k ++ odd ++ pos[3:6] } else { pos[3:6] ++ k ++ odd }
}

enum Phase : u2 { IDLE = 0, SETUP = 1, ACTIVE = 2 }

// Blocks of 64 values, written one at a time by row-major position and read four per cycle, a row (or with TRANSPOSE,
// a column) every eight cycles, in the order Idct takes them (index 0-7): even-numbered values of the row at indexes
// 0, 2, 5 and 7, odd-numbered at 1, 3, 4 and 6. 2^B blocks are written and read in turn: a block is complete at
// `last`, and its read-out (two cycles after it's complete and `ready`, then 64 cycles) frees it. With SPARSE, values
// not written since the block was last read out read as 0. With TRANSPOSE, the transpose buffer, a block is complete
// at its value 63 and read out without waiting for `ready` (neither argument is used).
struct Buffer<W: u32, B: u32> {
    phase: Phase,
    complete: uN[u32:1 << B],  // Blocks complete and not yet read out (a bit each),
    wr_blk: uN[B],  // the blocks being written and read,
    rd_blk: uN[B],
    rd_pos: u6,  // and the read-out's position.
    mem: sN[W][u32:16 << B][4],  // The banks,
    rd_data: sN[W][4],  // and their registered reads.
    written: bool[64][u32:1 << B],  // SPARSE: each block's values written since its last read-out,
    rd_written: bool[4],  // read alongside the banks.
}

// A value is taken if the block being written isn't complete.
// BEGIN-STITCH
fn accepting<W: u32, B: u32>(b: Buffer<W, B>) -> bool {
    // END-STITCH
    !b.complete[b.wr_blk +: u1]
}

// BEGIN-STITCH
fn buffer_next<TRANSPOSE: bool, SPARSE: bool, W: u32, B: u32>(
    b: Buffer<W, B>, flush: bool, valid: bool, v: idct::Sample<W>, last: bool, ready: bool) -> Buffer<W, B> {
    // END-STITCH
    let accept = accepting(b);
    let wr = valid && accept;
    let last = if TRANSPOSE { wr && v.idx == u6:63 } else { last && accept };
    let ready = TRANSPOSE || ready;
    let rd_done = b.phase == Phase::ACTIVE && b.rd_pos == u6:63;
    let complete = if last { b.complete | (uN[u32:1 << B]:1 << b.wr_blk) } else { b.complete };
    let (phase, rd_pos) = match b.phase {
        Phase::IDLE => (if b.complete[b.rd_blk +: u1] && ready { Phase::SETUP } else { b.phase }, b.rd_pos),
        Phase::SETUP => (Phase::ACTIVE, b.rd_pos),
        _ => (if rd_done { Phase::IDLE } else { b.phase }, b.rd_pos + u6:1),
    };

    // The banks, read (while reading a block) a cycle ahead: in SETUP the first position, then each next one.
    let reading = b.phase != Phase::IDLE;
    let rd_next = b.rd_pos + (b.phase == Phase::ACTIVE) as u6;
    let rd_addr = b.rd_blk ++ offset<TRANSPOSE>(value<TRANSPOSE>(rd_next, u2:0));

    // SPARSE: values read as 0 unless written since the block's last read-out.
    let written = update(b.written, !rd_done ++ b.rd_blk, bool[64]:[false, ...]);
    let written = update(written, (!wr ++ b.wr_blk, v.idx), true);
    Buffer {
        phase: if flush { Phase::IDLE } else { phase },
        complete: if flush {
            uN[u32:1 << B]:0
        } else if rd_done {
            complete & !(uN[u32:1 << B]:1 << b.rd_blk)
        } else {
            complete
        },
        wr_blk: if flush { uN[B]:0 } else if last { b.wr_blk + uN[B]:1 } else { b.wr_blk },
        rd_blk: if flush { uN[B]:0 } else if rd_done { b.rd_blk + uN[B]:1 } else { b.rd_blk },
        rd_pos: if flush { u6:0 } else { rd_pos },
        // (Write enable: jpeg_core.x.)
        mem: update(b.mem, (!wr ++ bank<TRANSPOSE>(v.idx), b.wr_blk ++ offset<TRANSPOSE>(v.idx)), v.data),
        rd_data: if reading {
            [b.mem[0][rd_addr], b.mem[1][rd_addr], b.mem[2][rd_addr], b.mem[3][rd_addr]]
        } else {
            b.rd_data
        },
        written: if !SPARSE { b.written } else if flush { zero!<bool[64][u32:1 << B]>() } else { written },
        rd_written: if SPARSE && reading {
            unroll_for! (k, r): (u32, bool[4]) in u32:0..u32:4 {
                update(r, k, b.written[b.rd_blk][value<TRANSPOSE>(rd_next, k as u2)])
            }(b.rd_written)
        } else {
            b.rd_written
        },
    }
}

// The values read out this cycle, if valid: a row (TRANSPOSE: a column) at its index.
// BEGIN-STITCH
fn read_out<SPARSE: bool, W: u32, B: u32>(b: Buffer<W, B>) -> (bool, idct::Coefs<W>) {
    // END-STITCH
    let data = if SPARSE {
        unroll_for! (k, d): (u32, sN[W][4]) in u32:0..u32:4 {
            update(d, k, if b.rd_written[k] { b.rd_data[k] } else { sN[W]:0 })
        }(b.rd_data)
    } else {
        b.rd_data
    };
    (b.phase == Phase::ACTIVE, idct::Coefs<W> { idx: b.rd_pos[0:3], data })
}

// The 2-D IDCT's result: a value of the block, its position (row-major), and the block's id.
// BEGIN-STITCH
pub struct Result { data: s32, idx: u6, id: u32 }

// END-STITCH
pub struct Idct2d {
    // BEGIN-STITCH
    input: Buffer<16, 2>,
    rows: idct::Idct,
    transpose: Buffer<32, 1>,
    columns: idct::Idct,
    // END-STITCH
    // Block ids, from each block's end of input to its last result: a FIFO of eight (pointers with a wrap bit),
    // hand-built: XLS's FIFOs are channels, which can't be flushed (an image start empties this one) or read without
    // popping (its head is each result's id, read even when empty).
    // BEGIN-LIBRARY
    id_mem: u32[8],
    id_wr: u4,
    id_rd: u4,
    // END-LIBRARY
}

// Coefficients are taken while the input buffer has space.
// BEGIN-STITCH
pub fn inport_accept(s: Idct2d) -> bool { accepting(s.input) }

// END-STITCH

// The IDCT after a cycle: a coefficient (taken if inport_accept), the end of a block and its id, and the consumer's
// space for a block (outport_accept).
// BEGIN-STITCH
pub fn idct2d_next(s: Idct2d, img_start: bool, coef_valid: bool, coef: idct::Sample<16>, eob: bool, id: u32,
                   outport_accept: bool) -> Idct2d {
    let (in_valid, in_row) = read_out<true>(s.input);
    let (row_valid, row) = idct::result<false>(s.rows);
    let (transposed_valid, column) = read_out<false>(s.transpose);
    let (valid, sample) = idct::result<true>(s.columns);
    // END-STITCH
    // Ends of blocks the input buffer doesn't accept are pushed too, as in the original; when it's empty, its
    // output is whatever its read pointer addresses.
    // BEGIN-LIBRARY
    let full = s.id_wr == (s.id_rd ^ u4:0b1000);
    let empty = s.id_wr == s.id_rd;
    let push = eob && !full;
    let pop = valid && sample.idx == u6:63 && !empty;
    // END-LIBRARY
    Idct2d {
        // BEGIN-STITCH
        input: buffer_next<false, true>(s.input, img_start, coef_valid, coef, eob, outport_accept),
        rows: idct::idct_next<u32:11>(s.rows, img_start, in_valid, in_row),
        transpose: buffer_next<true, false>(s.transpose, img_start, row_valid, row, false, false),
        columns: idct::idct_next<u32:15>(s.columns, img_start, transposed_valid, column),
        // END-STITCH
        // BEGIN-LIBRARY
        id_mem: update(s.id_mem, !(push && !img_start) ++ s.id_wr[0:3], id),  // (Write enable: jpeg_core.x.)
        id_wr: if img_start { u4:0 } else if push { s.id_wr + u4:1 } else { s.id_wr },
        id_rd: if img_start { u4:0 } else if pop { s.id_rd + u4:1 } else { s.id_rd },
        // END-LIBRARY
    }
}

// The result emitted this cycle, if valid.
// BEGIN-STITCH
pub fn result(s: Idct2d) -> (bool, Result) {
    let (valid, r) = idct::result<true>(s.columns);
    // END-STITCH
    // BEGIN-LIBRARY
    let id = s.id_mem[s.id_rd[0:3]];
    // END-LIBRARY
    // BEGIN-STITCH
    (valid, Result { data: r.data, idx: r.idx, id })
}
// END-STITCH
// END-CORE
// END-COMPONENT

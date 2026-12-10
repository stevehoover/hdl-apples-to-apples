// core_jpeg's 2-D IDCT, jpeg_idct (../SPEC.md), in DSLX (XLS): a network of procs joined by channels, XLS's means of
// composition, as the SystemVerilog design's modules are joined by wires:
//
//   coefficients -> Buffer (4 blocks)  -> Idct (rows)    -> Buffer (2 blocks, read by column)
//                -> Idct (columns)     -> jpeg_idct: results, with the block's id from a FIFO of eight
//
// One parametric proc, Buffer, serves as both the input and the transpose buffer, and Idct is the jpeg-idct design's
// (idct.x), spawned for rows and for columns. The top proc, jpeg_idct, spawns them and holds the id FIFO. Each proc is
// scheduled (codegen.flags) as one stage without I/O flops: an activation per cycle, the original's registers being
// the procs' state. Channels are XLS's only connections between procs, and each has valid/ready handshaking, which
// shapes the composition:
//
// - A channel is a FIFO; these are depth 0 (bypass), so a value sent in a cycle is received in it. Codegen leaves
//   them to an external FIFO module, which adapter.sv provides: for depth 0, wires.
// - A proc's input ready is its outputs' readiness, so a cycle of procs would be a combinational loop of readies.
//   The procs form a pipeline, so the id FIFO, which takes the columns' results, can be inline in the top (which
//   sends nothing to the others), as in the SystemVerilog design.
// - A channel has one receiver, so the image start comes to each proc on its own channel (adapter.sv drives them all
//   from img_start_i), as do the end of block (the input buffer's and the FIFO's).
// - A proc's channels are fixed, while the original's two buffers differ in their inputs: the transpose buffer
//   completes a block at its value 63 and is always read out, so its `last` and `ready` channels aren't received
//   (a constant-false predicate) and have no sender.
// - The input buffer refuses coefficients while full with the receive's predicate, and the receive's ready is the
//   predicate: it's inport_accept_o. The transpose buffer takes every value, dropping it if full, as the original
//   does (it never fills): refusing it would stall the row IDCT (a whole activation), and so make every register
//   of the row IDCT and the input buffer wait on the transpose buffer's ready (load enables, as synthesis showed).
//
// All state resets, memories included (XLS has no opting out: ../../../toolchains/xls/README.md).
//
// Write enables: an array's conditional write is `update(a, !we ++ i, v)`, its index out of range (a no-op) when not
// writing, not `if we { update(a, i, v) } else { a }`, which XLS's optimizer turns into a write every cycle of `if we
// { v } else { a[i] }`: a second read of the array, at the write address, which hides the write enable from
// synthesis. So does a `match` of array updates (idct.x's results), selected AND-OR.
// BEGIN-COMPONENT
#![feature(explicit_state_access)]
#![feature(channel_attributes)]

import std;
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
// 0, 2, 5 and 7, odd-numbered at 1, 3, 4 and 6. BLOCKS blocks (a power of 2) are written and read in turn: a block is
// complete at `last`, and its read-out (two cycles after it's complete and `ready`, then 64 cycles) frees it. With
// SPARSE, values not written since the block was last read out read as 0. With TRANSPOSE, the transpose buffer, a
// block is complete at its value 63 and read out without waiting for `ready` (neither channel is received).
// BEGIN-STITCH
proc Buffer<W: u32, BLOCKS: u32, TRANSPOSE: bool, SPARSE: bool, B: u32 = {std::clog2(BLOCKS)},
            WORDS: u32 = {BLOCKS * u32:16}> {
    flush: chan<()> in,
    values: chan<idct::Sample<W>> in,  // Taken if the block being written isn't complete (the receive's ready),
    last: chan<()> in,  // which this completes.
    ready: chan<()> in,  // The consumer has space for a block: checked before each block's read-out.
    rows: chan<idct::Coefs<W>> out,
    // END-STITCH
    phase: Phase,
    complete: bool[BLOCKS],  // Blocks complete and not yet read out,
    wr_blk: uN[B],  // the blocks being written and read,
    rd_blk: uN[B],
    rd_pos: u6,  // and the read-out's position.
    mem: sN[W][WORDS][4],  // The banks,
    rd_data: sN[W][4],  // and their registered reads.
    written: bool[64][BLOCKS],  // SPARSE: each block's values written since its last read-out,
    rd_written: bool[4],  // read alongside the banks.
    // BEGIN-STITCH
}

impl Buffer<W, BLOCKS, TRANSPOSE, SPARSE, B, WORDS> {
    fn new(flush: chan<()> in, values: chan<idct::Sample<W>> in, last: chan<()> in, ready: chan<()> in,
           rows: chan<idct::Coefs<W>> out) -> Self {
        Self {
            flush, values, last, ready, rows,
            // END-STITCH
            phase: Phase::IDLE, complete: bool[BLOCKS]:[false, ...], wr_blk: uN[B]:0, rd_blk: uN[B]:0, rd_pos: u6:0,
            mem: zero!<sN[W][WORDS][4]>(), rd_data: zero!<sN[W][4]>(), written: zero!<bool[64][BLOCKS]>(),
            rd_written: bool[4]:[false, ...],
            // BEGIN-STITCH
        }
    }

    // END-STITCH
    fn next(self) {
        let (phase, complete, wr_blk, rd_blk, rd_pos, mem, rd_data, written, rd_written) = (
            read(self.phase), read(self.complete), read(self.wr_blk), read(self.rd_blk), read(self.rd_pos),
            read(self.mem), read(self.rd_data), read(self.written), read(self.rd_written),
        );
        let accept = !complete[wr_blk];
        // BEGIN-STITCH
        let (_, _, flush) = recv_non_blocking(join(), self.flush, ());
        let (tok, v, valid) =
            recv_if_non_blocking(join(), self.values, accept || TRANSPOSE, zero!<idct::Sample<W>>());
        let (_, _, last) = recv_if_non_blocking(join(), self.last, !TRANSPOSE, ());
        let (_, _, ready) = recv_if_non_blocking(join(), self.ready, !TRANSPOSE, ());
        // END-STITCH
        let wr = valid && accept;
        let last = if TRANSPOSE { wr && v.idx == u6:63 } else { last && accept };
        let ready = TRANSPOSE || ready;
        let rd_done = phase == Phase::ACTIVE && rd_pos == u6:63;

        if flush {
            write(self.phase, Phase::IDLE);
            write(self.complete, bool[BLOCKS]:[false, ...]);
            write(self.wr_blk, uN[B]:0);
            write(self.rd_blk, uN[B]:0);
            write(self.rd_pos, u6:0);
        } else {
            let completed = update(complete, !last ++ wr_blk, true);  // (Write enables: the header.)
            write(self.complete, update(completed, !rd_done ++ rd_blk, false));
            if last { write(self.wr_blk, wr_blk + uN[B]:1) } else { () };
            if rd_done { write(self.rd_blk, rd_blk + uN[B]:1) } else { () };
            match phase {
                Phase::IDLE => if complete[rd_blk] && ready { write(self.phase, Phase::SETUP) } else { () },
                Phase::SETUP => write(self.phase, Phase::ACTIVE),
                _ => {
                    write(self.rd_pos, rd_pos + u6:1);
                    if rd_pos == u6:63 { write(self.phase, Phase::IDLE) } else { () }
                },
            }
        };

        // The banks, read (while reading a block) a cycle ahead: in SETUP the first position, then each next one.
        if wr {
            write(self.mem, update(mem, (bank<TRANSPOSE>(v.idx), wr_blk ++ offset<TRANSPOSE>(v.idx)), v.data));
        } else { () };
        let rd_next = rd_pos + (phase == Phase::ACTIVE) as u6;
        let rd_addr = rd_blk ++ offset<TRANSPOSE>(value<TRANSPOSE>(rd_next, u2:0));
        if phase != Phase::IDLE {
            write(self.rd_data, [mem[0][rd_addr], mem[1][rd_addr], mem[2][rd_addr], mem[3][rd_addr]]);
        } else { () };

        // SPARSE: values read as 0 unless written since the block's last read-out.
        let data = if SPARSE {
            if flush {
                write(self.written, zero!<bool[64][BLOCKS]>());
            } else if rd_done || wr {
                let written = update(written, !rd_done ++ rd_blk, bool[64]:[false, ...]);
                write(self.written, update(written, (!wr ++ wr_blk, v.idx), true));
            } else { () };
            if phase != Phase::IDLE {
                write(self.rd_written, unroll_for! (k, r): (u32, bool[4]) in u32:0..u32:4 {
                    update(r, k, written[rd_blk][value<TRANSPOSE>(rd_next, k as u2)])
                }(rd_written));
            } else { () };
            unroll_for! (k, d): (u32, sN[W][4]) in u32:0..u32:4 {
                update(d, k, if rd_written[k] { rd_data[k] } else { sN[W]:0 })
            }(rd_data)
        } else {
            rd_data
        };
        // BEGIN-STITCH
        send_if(tok, self.rows, phase == Phase::ACTIVE, idct::Coefs<W> { idx: rd_pos[0:3], data });
        // END-STITCH
    }
}

// END-CORE
// The 2-D IDCT's result: a value of the block, its position (row-major), and the block's id.
pub struct Result { data: s32, idx: u6, id: u32 }

pub proc jpeg_idct {
    img_start: chan<()>[5] in,
    ids: chan<u32> in,
    // BEGIN-CORE
    // BEGIN-STITCH
    columns: chan<idct::Sample<32>> in,
    // END-STITCH
    // END-CORE
    results: chan<Result> out,
    // BEGIN-CORE
    // Block ids, from each block's end of input to its last result: a FIFO of eight (pointers with a wrap bit),
    // hand-built: XLS's FIFOs are channels, which can't be flushed (an image start empties this one) or read without
    // popping (its head is each result's id, read even when empty).
    // BEGIN-LIBRARY
    id_mem: u32[8],
    id_wr: u4,
    id_rd: u4,
    // END-LIBRARY
    // END-CORE
}

impl jpeg_idct {
    // img_start: one per proc (each channel has one receiver); coefs: written only if accepted (their ready is
    // inport_accept_o); eob and ids: the end of block, for the input buffer and the id FIFO; outport_accept: the
    // consumer's space for a block.
    fn new(img_start: chan<()>[5] in, coefs: chan<idct::Sample<16>> in, eob: chan<()> in, ids: chan<u32> in,
           outport_accept: chan<()> in, results: chan<Result> out) -> Self {
        // BEGIN-CORE
        // The pipeline: coefficients to rows to columns.
        // BEGIN-STITCH
        let (rows_out, rows) = #[channel(depth=0)] chan<idct::Coefs<16>>("rows");
        let (row_results_out, row_results) = #[channel(depth=0)] chan<idct::Sample<32>>("row_results");
        let (_, no_last) = #[channel(depth=0)] chan<()>("no_last");
        let (_, no_ready) = #[channel(depth=0)] chan<()>("no_ready");
        let (cols_out, cols) = #[channel(depth=0)] chan<idct::Coefs<32>>("cols");
        let (columns_out, columns) = #[channel(depth=0)] chan<idct::Sample<32>>("columns");
        Buffer<u32:16, u32:4, false, true>::new(img_start[0], coefs, eob, outport_accept, rows_out).spawn();
        idct::Idct<u32:16, u32:11, false>::new(rows, img_start[1], row_results_out).spawn();
        Buffer<u32:32, u32:2, true, false>::new(img_start[2], row_results, no_last, no_ready, cols_out).spawn();
        idct::Idct<u32:32, u32:15, true>::new(cols, img_start[3], columns_out).spawn();
        // END-STITCH
        // END-CORE
        Self {
            img_start, ids, results,
            // BEGIN-CORE
            // BEGIN-STITCH
            columns,
            // END-STITCH
            // BEGIN-LIBRARY
            id_mem: u32[8]:[0, ...], id_wr: u4:0, id_rd: u4:0,
            // END-LIBRARY
            // END-CORE
        }
    }

    fn next(self) {
        let (_, _, start) = recv_non_blocking(join(), self.img_start[4], ());
        let (_, id, eob) = recv_non_blocking(join(), self.ids, u32:0);
        // BEGIN-CORE
        // BEGIN-STITCH
        let (tok, s, valid) = recv_non_blocking(join(), self.columns, zero!<idct::Sample<32>>());
        // END-STITCH
        // Ends of blocks the input buffer doesn't accept are pushed too, as in the original; when it's empty, its
        // output is whatever its read pointer addresses.
        // BEGIN-LIBRARY
        let (id_mem, id_wr, id_rd) = (read(self.id_mem), read(self.id_wr), read(self.id_rd));
        let full = id_wr == (id_rd ^ u4:0b1000);
        let empty = id_wr == id_rd;
        if start {
            write(self.id_wr, u4:0);
            write(self.id_rd, u4:0);
        } else {
            if eob && !full {
                write(self.id_mem, update(id_mem, id_wr[0:3], id));
                write(self.id_wr, id_wr + u4:1);
            } else { () };
            if valid && s.idx == u6:63 && !empty { write(self.id_rd, id_rd + u4:1) } else { () };
        };
        let id = id_mem[id_rd[0:3]];
        // END-LIBRARY
        // END-CORE
        send_if(tok, self.results, valid, Result { data: s.data, idx: s.idx, id });
    }
}
// END-COMPONENT

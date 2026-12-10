# core_jpeg's 2-D IDCT, jpeg_idct (../SPEC.md), in PyMTL3. Dequantized coefficients arrive one at a time, by position
# in their 8x8 block, and each block's 64 results leave in column-major order with the block's id:
#
#   coefficients -> BlockBuffer (4 blocks) -> JpegIdct (rows, written transposed) -> BlockBuffer (2 blocks)
#                -> JpegIdct (columns)     -> results, with the block's id from a FIFO of eight
#
# One BlockBuffer component, specialized by its construct() parameters (width, block count, whether unwritten values
# read as 0), serves as both the input buffer and the transpose buffer: four banks (the stdlib's RegisterFile, read
# through a register loaded only while a block is being read) so that a cycle reads four values of a row. JpegIdct is
# the jpeg-idct design's (jpeg_idct.py), instantiated for rows and columns, both with its transposed output index: the
# row IDCT's results are written at transposed positions, so the transpose buffer reads columns as rows. The id FIFO
# is inline: a few lines. Reset (and an image start) clears only control state: valids, pointers, states and the input
# buffer's written-coefficient bits. PyMTL3 names the clock and reset clk and reset: adapter.sv renames them.
import os
import sys

from pymtl3.passes.backends.verilog import VerilogTranslationPass

# BEGIN-COMPONENT
from pymtl3 import (Bits2, Bits6, Component, InPort, OutPort, Wire, clog2, concat, connect, mk_bits, sext, update,
                    update_ff, zext)
from pymtl3.stdlib.basic_rtl import RegisterFile

from jpeg_idct import JpegIdct

# BEGIN-CORE
IDLE, SETUP, ACTIVE = range(3)  # BlockBuffer's read-out states.


# Blocks of 64 values, written one at a time by row-major position and read four per cycle, a row every eight cycles,
# in the order JpegIdct takes them (out_idx_o 0-7): even-numbered values of the row at indexes 0, 2, 5 and 7,
# odd-numbered at 1, 3, 4 and 6. The blocks (a power of 2) are written and read in turn: a block is complete at
# in_last_i, and its read-out (two cycles after it's complete and out_ready_i, then 64 cycles) frees it. If sparse,
# values not written since the block was last read out read as 0.
# BEGIN-STITCH
class BlockBuffer(Component):
    def construct(s, width, blocks, sparse=False):
        s.flush_i = InPort()
        s.in_valid_i = InPort()  # A value, written only if in_accept_o.
        s.in_data_i = InPort(width)
        s.in_idx_i = InPort(6)
        s.in_last_i = InPort()  # Completes the block being written, if in_accept_o.
        s.in_accept_o = OutPort()  # The block being written isn't complete.
        s.out_ready_i = InPort()
        s.out_valid_o = OutPort()
        s.out_data_o = [OutPort(width) for _ in range(4)]
        s.out_idx_o = OutPort(3)
        # END-STITCH

        # Blocks complete and not yet read out, and the blocks being written and read. (Flags are bit vectors updated
        # through one-hot masks, not lists: a PyMTL3 list is an unpacked array, which Yosys infers as a memory.)
        s.state = Wire(2)
        s.complete = Wire(blocks)
        s.completed = Wire(blocks)
        s.freed = Wire(blocks)
        s.wr_blk = Wire(clog2(blocks))
        s.rd_blk = Wire(clog2(blocks))
        s.rd_pos = Wire(6)
        s.wr = Wire()
        s.rd_done = Wire()

        @update
        def status():
            s.in_accept_o @= ~s.complete[s.wr_blk]
            s.wr @= s.in_valid_i & s.in_accept_o
            s.rd_done @= (s.state == ACTIVE) & (s.rd_pos == 63)
            s.out_valid_o @= s.state == ACTIVE
            s.completed @= zext(s.in_last_i & s.in_accept_o, blocks) << zext(s.wr_blk, blocks)
            s.freed @= zext(s.rd_done, blocks) << zext(s.rd_blk, blocks)

        @update_ff
        def control():
            if s.reset | s.flush_i:
                s.state <<= IDLE
                s.complete <<= 0
                s.wr_blk <<= 0
                s.rd_blk <<= 0
                s.rd_pos <<= 0
            else:
                if s.completed | s.freed:
                    s.complete <<= s.complete & ~s.freed | s.completed
                if s.in_last_i & s.in_accept_o:
                    s.wr_blk <<= s.wr_blk + 1
                if s.rd_done:
                    s.rd_blk <<= s.rd_blk + 1
                if s.state == IDLE:
                    if s.complete[s.rd_blk] & s.out_ready_i:
                        s.state <<= SETUP
                elif s.state == SETUP:
                    s.state <<= ACTIVE
                elif s.state == ACTIVE:
                    s.rd_pos <<= s.rd_pos + 1
                    if s.rd_pos == 63:
                        s.state <<= IDLE

        s.out_idx_o //= s.rd_pos[0:3]

        # Bank k holds values 2k and 2k+1 of each row (addressed by block, row and which of the pair), so that a cycle
        # reads one from each: the odd ones where read-out index bits 0 and 2 differ. The banks are read (while
        # reading a block) a cycle ahead: in SETUP the first position, then each next one.
        s.wr_addr = Wire(clog2(blocks) + 4)
        s.rd_next = Wire(6)
        s.rd_odd = Wire()
        s.rd_addr = Wire(clog2(blocks) + 4)
        # BEGIN-STITCH
        s.banks = [RegisterFile(mk_bits(width), blocks * 16) for _ in range(4)]
        for bank in s.banks:
            bank.waddr[0] //= s.wr_addr
            bank.wdata[0] //= s.in_data_i
            bank.raddr[0] //= s.rd_addr
        # END-STITCH

        @update
        def addresses():
            for k in range(4):
                s.banks[k].wen[0] @= s.wr & (s.in_idx_i[1:3] == k)
            s.wr_addr @= concat(s.wr_blk, s.in_idx_i[3:6], s.in_idx_i[0])
            s.rd_next @= s.rd_pos + zext(s.state == ACTIVE, 6)
            s.rd_odd @= s.rd_next[0] ^ s.rd_next[2]
            s.rd_addr @= concat(s.rd_blk, s.rd_next[3:6], s.rd_odd)

        s.rd_data = [Wire(width) for _ in range(4)]

        @update_ff
        def read():
            if s.state != IDLE:
                for k in range(4):
                    s.rd_data[k] <<= s.banks[k].rdata[0]

        if sparse:
            # Which values each block has had written since its last read-out (a bit each, by block and position,
            # updated as above), read alongside the banks.
            n = blocks * 64
            s.written = Wire(n)
            s.marked = Wire(n)
            s.cleared = Wire(n)
            s.rd_written = [Wire() for _ in range(4)]

            @update
            def masks():
                s.marked @= zext(s.wr, n) << zext(concat(s.wr_blk, s.in_idx_i), n)
                s.cleared @= zext(sext(s.rd_done, 64), n) << zext(concat(s.rd_blk, Bits6(0)), n)

            @update_ff
            def mark():
                if s.reset | s.flush_i:
                    s.written <<= 0
                elif s.wr | s.rd_done:
                    s.written <<= s.written & ~s.cleared | s.marked

            @update_ff
            def read_written():
                if s.state != IDLE:
                    for k in range(4):
                        s.rd_written[k] <<= s.written[concat(s.rd_blk, s.rd_next[3:6], Bits2(k), s.rd_odd)]

            @update
            def mask():
                for k in range(4):
                    s.out_data_o[k] @= s.rd_data[k] if s.rd_written[k] else 0
        else:
            for k in range(4):
                s.out_data_o[k] //= s.rd_data[k]
# END-CORE


class JpegIdct2d(Component):
    def construct(s):
        s.img_start_i = InPort()  # Empties the IDCT (held for an image's header).
        s.img_end_i = InPort()  # (Unused, as in the original.)
        s.inport_valid_i = InPort()  # A coefficient, written only if inport_accept_o.
        s.inport_data_i = InPort(16)
        s.inport_idx_i = InPort(6)  # Its position in the block, row-major.
        s.inport_eob_i = InPort()  # Ends the block (with or without a coefficient), if inport_accept_o.
        s.inport_id_i = InPort(32)  # The block's id, taken at its end.
        s.outport_accept_i = InPort()  # The consumer has space for a block: checked before each block's read-out.
        s.inport_accept_o = OutPort()
        s.outport_valid_o = OutPort()
        s.outport_data_o = OutPort(32)
        s.outport_idx_o = OutPort(6)  # Of the result, row-major (results leave column by column).
        s.outport_id_o = OutPort(32)

        # BEGIN-CORE
        # The pipeline: coefficients to rows to columns.
        # BEGIN-STITCH
        s.blocks = BlockBuffer(16, 4, sparse=True)
        s.rows = JpegIdct(16, 11, transposed=True)  # (Results written by column: see the header.)
        s.transpose = BlockBuffer(32, 2)  # (Never full: it drains as fast as it fills.)
        s.cols = JpegIdct(32, 15, transposed=True)
        s.blocks.in_valid_i //= s.inport_valid_i
        s.blocks.in_data_i //= s.inport_data_i
        s.blocks.in_idx_i //= s.inport_idx_i
        s.blocks.in_last_i //= s.inport_eob_i
        s.blocks.in_accept_o //= s.inport_accept_o
        s.blocks.out_ready_i //= s.outport_accept_i
        s.transpose.in_valid_i //= s.rows.outport_valid_o
        s.transpose.in_data_i //= s.rows.outport_data_o
        s.transpose.in_idx_i //= s.rows.outport_idx_o
        s.transpose.in_last_i //= lambda: s.rows.outport_valid_o & (s.rows.outport_idx_o == 63)
        s.transpose.out_ready_i //= 1
        for buf, idct in (s.blocks, s.rows), (s.transpose, s.cols):
            buf.flush_i //= s.img_start_i
            idct.img_start_i //= s.img_start_i
            idct.img_end_i //= s.img_end_i
            idct.inport_valid_i //= buf.out_valid_o
            idct.inport_idx_i //= buf.out_idx_o
            for k in range(4):
                connect(getattr(idct, f"inport_data{k}_i"), buf.out_data_o[k])
        s.cols.outport_valid_o //= s.outport_valid_o
        s.cols.outport_data_o //= s.outport_data_o
        s.cols.outport_idx_o //= s.outport_idx_o
        # END-STITCH

        # Block ids, from each block's end of input to its last result: a FIFO of eight (pointers with a wrap bit).
        # Ends of blocks the input buffer doesn't accept are pushed too, as in the original; when it's empty, its
        # output is whatever its read pointer addresses. (Not the stdlib's NormalQueueRTL: an image start must flush
        # it, and a child's reset is always its parent's.)
        # BEGIN-LIBRARY
        s.ids = [Wire(32) for _ in range(8)]
        s.id_wr = Wire(4)
        s.id_rd = Wire(4)

        @update_ff
        def id_fifo():
            if s.reset | s.img_start_i:
                s.id_wr <<= 0
                s.id_rd <<= 0
            else:
                if s.inport_eob_i & (s.id_wr != (s.id_rd ^ 0b1000)):
                    s.ids[s.id_wr[0:3]] <<= s.inport_id_i
                    s.id_wr <<= s.id_wr + 1
                if s.outport_valid_o & (s.outport_idx_o == 63) & (s.id_wr != s.id_rd):
                    s.id_rd <<= s.id_rd + 1

        @update
        def id_out():
            s.outport_id_o @= s.ids[s.id_rd[0:3]]
        # END-LIBRARY
        # END-CORE
# END-COMPONENT


if __name__ == "__main__":
    os.chdir(sys.argv[1])  # The translation pass writes to the working directory (JpegIdct2d_noparam__pickled.v).
    top = JpegIdct2d()
    top.set_metadata(VerilogTranslationPass.enable, True)
    top.elaborate()
    top.apply(VerilogTranslationPass())

# core_jpeg's 2-D IDCT, jpeg_idct (../SPEC.md), in MyHDL. Dequantized coefficients arrive one at a time, by position
# in their 8x8 block, and each block's 64 results leave in column-major order with the block's id:
#
#   coefficients -> block_buffer (4 blocks)  -> jpeg_idct (rows)    -> block_buffer (2 blocks, read by column)
#                -> jpeg_idct (columns)      -> results, with the block's id from a FIFO of eight
#
# One block_buffer block, specialized by Python elaboration parameters (block count, read direction, whether
# unwritten values read as 0; its width is its signals'), serves as both the input buffer and the transpose buffer.
# Its four banks and its per-block written bits are inner blocks (closures over the buffer's signals, replicated by a
# list comprehension: MyHDL's generate loop), each a list-of-signals memory or a 64-bit word. The 1-D IDCT is the
# jpeg-idct design's `jpeg_idct` block (jpeg_idct.py), instantiated for rows and columns; MyHDL flattens the
# hierarchy into one Verilog module. Reset (and an image start) clears only control state: valids, pointers, states
# and the input buffer's written-coefficient bits.
import sys

from myhdl import ResetSignal

# BEGIN-COMPONENT
from myhdl import ConcatSignal, Signal, always, always_comb, always_seq, block, enum, intbv, modbv

from jpeg_idct import jpeg_idct, word

# BEGIN-CORE
BufState = enum('IDLE', 'SETUP', 'ACTIVE')


# Blocks of 64 values, written one at a time by row-major position and read four per cycle, a row (or transposed, a
# column) every eight cycles, in the order jpeg_idct takes them (out_idx 0-7): even-numbered values of the row at
# indexes 0, 2, 5 and 7, odd-numbered at 1, 3, 4 and 6. The blocks (a power of 2) are written and read in turn: a
# block is complete at in_last, and its read-out (two cycles after it's complete and out_ready, then 64 cycles) frees
# it. If sparse, values not written since the block was last read out read as 0.
# BEGIN-STITCH
@block
def block_buffer(clk, rst, flush, in_valid, in_data, in_idx, in_last, in_accept, out_ready, out_valid, out_data,
                 out_idx, blocks, transposed=False, sparse=False):
    # END-STITCH
    # Blocks complete and not yet read out, and the blocks being written and read.
    state = Signal(BufState.IDLE)
    complete = Signal(intbv(0)[blocks:])
    wr_blk, rd_blk = Signal(modbv(0, min=0, max=blocks)), Signal(modbv(0, min=0, max=blocks))
    rd_pos = Signal(modbv(0)[6:])
    wr, rd_done, reading = Signal(bool(0)), Signal(bool(0)), Signal(bool(0))

    @always_comb
    def status():
        in_accept.next = not complete[wr_blk]
        wr.next = in_valid and not complete[wr_blk]
        rd_done.next = state == BufState.ACTIVE and rd_pos == 63
        reading.next = state != BufState.IDLE
        out_valid.next = state == BufState.ACTIVE
        out_idx.next = rd_pos[3:]

    @always_seq(clk.posedge, reset=rst)
    def control():
        if flush:
            state.next = BufState.IDLE
            complete.next = 0
            wr_blk.next = 0
            rd_blk.next = 0
            rd_pos.next = 0
        else:
            if in_last and in_accept:
                complete.next[wr_blk] = 1
                wr_blk.next = wr_blk + 1
            if rd_done:
                complete.next[rd_blk] = 0
                rd_blk.next = rd_blk + 1
            if state == BufState.IDLE:
                if complete[rd_blk] and out_ready:
                    state.next = BufState.SETUP
            elif state == BufState.SETUP:
                state.next = BufState.ACTIVE
            else:
                rd_pos.next = rd_pos + 1
                if rd_pos == 63:
                    state.next = BufState.IDLE

    # Bank k holds values 2k and 2k+1 of each row (transposed: of each column), so that a cycle reads one from each.
    # A value's address in its bank: its block, then its row (column) and which of the pair it is. The banks are read
    # (while reading a block) a cycle ahead: in SETUP the first position, then each next one (rd_next); at read-out
    # position pos (row or column pos[5:3], index pos[2:0]) bank k outputs value {pos[5:3], k, odd} (transposed:
    # {k, odd, pos[5:3]}).
    rd_next = Signal(modbv(0)[6:])
    odd = Signal(bool(0))

    @always_comb
    def next_position():
        rd_next.next = rd_pos + 1 if state == BufState.ACTIVE else rd_pos
        odd.next = rd_next[0] ^ rd_next[2]

    if transposed:
        wr_bank, wr_addr = in_idx(6, 4), ConcatSignal(wr_blk, in_idx(4, 0))
        rd_addr = ConcatSignal(rd_blk, odd, rd_next(6, 3))
        value = lambda k: (intbv(k)[2:], odd, rd_next(6, 3))
    else:
        wr_bank, wr_addr = in_idx(3, 1), ConcatSignal(wr_blk, in_idx(6, 3), in_idx(0))
        rd_addr = ConcatSignal(rd_blk, rd_next(6, 3), odd)
        value = lambda k: (rd_next(6, 3), intbv(k)[2:], odd)

    if sparse:
        # Which values each block has had written since its last read-out: a word per block.
        written = [Signal(intbv(0)[64:]) for _ in range(blocks)]
        all_written = ConcatSignal(*reversed(written))  # Indexed by {block, value}.

        @block
        def written_word(b):
            bits = written[b]

            @always_seq(clk.posedge, reset=rst)
            def update():
                if flush or rd_done and rd_blk == b:
                    bits.next = 0
                elif wr and wr_blk == b:
                    bits.next = bits | (1 << in_idx)
            return update
        words = [written_word(b) for b in range(blocks)]

    @block
    def bank(k):
        mem = [Signal(intbv(0, min=in_data.min, max=in_data.max)) for _ in range(blocks * 16)]
        out = out_data[k]
        rd_data = Signal(intbv(0, min=in_data.min, max=in_data.max)) if sparse else out

        @always(clk.posedge)
        def access():
            if wr and wr_bank == k:
                mem[wr_addr].next = in_data
            if reading:
                rd_data.next = mem[rd_addr]
        if not sparse:
            return access
        # The value's written bit, read alongside it.
        rd_written = Signal(bool(0))
        written_idx = ConcatSignal(rd_blk, *value(k))

        @always(clk.posedge)
        def read_written():
            if reading:
                rd_written.next = all_written[written_idx]

        @always_comb
        def output():
            out.next = rd_data if rd_written else 0
        return access, read_written, output
    banks = [bank(k) for k in range(4)]
    # BEGIN-STITCH
    return status, control, next_position, banks, words if sparse else ()
    # END-STITCH
# END-CORE


@block
def jpeg_idct2d(clk_i, rst_i, img_start_i, img_end_i, inport_valid_i, inport_data_i, inport_idx_i, inport_eob_i,
                inport_id_i, outport_accept_i, inport_accept_o, outport_valid_o, outport_data_o, outport_idx_o,
                outport_id_o):
    # (inport_data_i is signed, sign-extended into the 1-D IDCT's datapath.)
    # BEGIN-CORE
    # The pipeline: coefficients to rows to columns.
    # BEGIN-STITCH
    row_valid, x_valid, x_last, col_valid = (Signal(bool(0)) for _ in range(4))
    row_data = [Signal(intbv(0, min=-2**15, max=2**15)) for _ in range(4)]
    col_data = [word() for _ in range(4)]
    x_data = word()
    row_idx, col_idx = Signal(intbv(0)[3:]), Signal(intbv(0)[3:])
    x_idx = Signal(intbv(0)[6:])
    blocks = block_buffer(clk_i, rst_i, img_start_i, inport_valid_i, inport_data_i, inport_idx_i, inport_eob_i,
                          inport_accept_o, outport_accept_i, row_valid, row_data, row_idx, blocks=4, sparse=True)
    rows = jpeg_idct(clk_i, rst_i, img_start_i, img_end_i, row_valid, *row_data, row_idx, x_valid, x_data, x_idx,
                     out_shift=11, transposed=False)

    @always_comb
    def row_end():
        x_last.next = x_valid and x_idx == 63
    transpose = block_buffer(clk_i, rst_i, img_start_i, x_valid, x_data, x_idx, x_last, Signal(bool(0)), True,
                             col_valid, col_data, col_idx, blocks=2, transposed=True)  # (Never full.)
    cols = jpeg_idct(clk_i, rst_i, img_start_i, img_end_i, col_valid, *col_data, col_idx, outport_valid_o,
                     outport_data_o, outport_idx_o, out_shift=15, transposed=True)
    # END-STITCH

    # Block ids, from each block's end of input to its last result: a FIFO of eight (pointers with a wrap bit). Ends
    # of blocks the input buffer doesn't accept are pushed too, as in the original; when it's empty, its output is
    # whatever its read pointer addresses.
    # BEGIN-LIBRARY
    ids = [Signal(intbv(0)[32:]) for _ in range(8)]
    id_wr, id_rd = Signal(modbv(0)[4:]), Signal(modbv(0)[4:])
    ids_full, ids_empty = Signal(bool(0)), Signal(bool(0))

    @always_comb
    def id_status():
        ids_full.next = id_wr == id_rd ^ 8
        ids_empty.next = id_wr == id_rd
        outport_id_o.next = ids[id_rd[3:]]

    @always(clk_i.posedge)
    def id_fifo():
        if rst_i or img_start_i:
            id_wr.next = 0
            id_rd.next = 0
        else:
            if inport_eob_i and not ids_full:
                ids[id_wr[3:]].next = inport_id_i
                id_wr.next = id_wr + 1
            if outport_valid_o and outport_idx_o == 63 and not ids_empty:
                id_rd.next = id_rd + 1
    # END-LIBRARY
    # END-CORE

    return blocks, rows, row_end, transpose, cols, id_status, id_fifo
# END-COMPONENT


if __name__ == "__main__":
    bit = lambda: Signal(bool(0))
    bits = lambda width: Signal(intbv(0)[width:])
    jpeg_idct2d(bit(), ResetSignal(0, active=1, isasync=False), bit(), bit(), bit(),
                Signal(intbv(0, min=-2**15, max=2**15)), bits(6), bit(), bits(32), bit(), bit(), bit(), word(),
                bits(6), bits(32)).convert(hdl="Verilog", path=sys.argv[1], name="jpeg_idct", testbench=False)

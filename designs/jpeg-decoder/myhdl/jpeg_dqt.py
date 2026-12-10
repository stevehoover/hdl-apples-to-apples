# core_jpeg's jpeg_dqt (../SPEC.md), new in the decoder: the quantization tables (DQT segments' bodies, written into
# a 4 x 64-byte RAM, a list-of-signals memory) and a two-stage pipeline that dequantizes each coefficient (times its
# table's entry, read from the RAM in the first stage) and moves it from zig-zag order to its row-major position in
# the block (a tuple of ints, which MyHDL converts to a case statement: a ROM).

# BEGIN-COMPONENT
from myhdl import ConcatSignal, Signal, always, always_comb, always_seq, block, concat, intbv, modbv

from jpeg_output import CB, CR, Y

# BEGIN-CORE
# Zig-zag order (T.81 Figure 5): the k-th coefficient's row-major position is ZIGZAG[k]. The scan runs along the
# anti-diagonals (row + column = d), down-left on odd ones and up-right on even ones.
ZIGZAG = tuple(i * 8 + d - i if d % 2 else (d - i) * 8 + i for d in range(15) for i in range(8) if 0 <= d - i <= 7)


# BEGIN-STITCH
@block
def jpeg_dqt(clk, rst, img_start, table_y, table_cb, table_cr, cfg_valid, cfg_data, cfg_last, in_valid, in_data,
             in_idx, in_id, in_eob, out_accept, blk_space, out_valid, out_data, out_idx, out_id, out_eob):
    # img_start: drops the coefficients in flight. cfg_*: a DQT segment's body (per table, its number then 64
    # entries). in_*: a coefficient, its position in zig-zag order, its block's id (kind in [32:30]) and the block's
    # end (with or without a coefficient). out_accept: the IDCT can take a block. blk_space: a block may start (the
    # IDCT can take it and no block end is in flight). out_idx: row-major.
    # END-STITCH
    # The tables: a segment's bytes are numbered from its first table's number (0xFF), as the original does, so that a
    # second table in the same segment overwrites the first's.
    dqt = [Signal(intbv(0)[8:]) for _ in range(256)]
    cfg_idx = Signal(modbv(0xFF)[8:])
    cfg_table = Signal(intbv(0)[2:])
    wr_addr = ConcatSignal(cfg_table, cfg_idx(6, 0))

    @always_seq(clk.posedge, reset=rst)
    def cfg_count():
        if cfg_valid:
            cfg_idx.next = 0xFF if cfg_last else cfg_idx + 1

    @always(clk.posedge)
    def cfg_write():
        if cfg_valid and cfg_idx == 0xFF:
            cfg_table.next = cfg_data[2:]
        if cfg_valid and cfg_idx != 0xFF:
            dqt[wr_addr].next = cfg_data

    # Stage 1: the coefficient, and its table's entry (by its block's kind: Y, Cb or Cr; end-of-image blocks use table
    # 0) read from the RAM.
    kind = in_id(32, 30)
    table_sel = Signal(intbv(0)[2:])
    rd_addr = ConcatSignal(table_sel, in_idx)
    valid1 = Signal(bool(0))
    data1 = Signal(intbv(0)[16:])
    idx1 = Signal(intbv(0)[6:])
    id1 = Signal(intbv(0)[32:])
    entry1 = Signal(intbv(0)[8:])
    eob = Signal(intbv(0)[2:])  # Per stage.

    @always_comb
    def select():
        table_sel.next = table_y if kind == Y else table_cb if kind == CB else table_cr if kind == CR else 0

    @always_seq(clk.posedge, reset=rst)
    def valids():
        valid1.next = in_valid and not img_start
        out_valid.next = valid1 and not img_start
        eob.next = concat(eob[0], in_eob)

    @always(clk.posedge)
    def stages():
        if in_valid:
            data1.next = in_data
            idx1.next = in_idx
            id1.next = in_id
            entry1.next = dqt[rd_addr]
        # Stage 2: the dequantized coefficient (out_data wraps) at its position.
        if valid1:
            out_data.next = data1 * entry1
            out_idx.next = ZIGZAG[idx1]
            out_id.next = id1

    @always_comb
    def status():
        out_eob.next = eob[1]
        blk_space.next = out_accept and eob == 0
    # BEGIN-STITCH
    return cfg_count, cfg_write, select, valids, stages, status
    # END-STITCH
# END-CORE
# END-COMPONENT

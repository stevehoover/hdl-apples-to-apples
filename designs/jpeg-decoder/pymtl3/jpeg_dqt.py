# core_jpeg's jpeg_dqt in PyMTL3: the quantization tables (DQT segments' bodies, written into a 4 x 64-byte RAM) and a
# two-stage pipeline that dequantizes each coefficient (times its table's entry, read from the RAM in the first stage)
# and moves it from zig-zag order to its row-major position in the block. Registers are the SV reference's
# (../systemverilog/jpeg_dqt.sv); reset (and an image start) clears only the valids and the configuration index.
# BEGIN-COMPONENT
from pymtl3 import Component, InPort, OutPort, Wire, concat, update, update_ff, zext

from jpeg_huffman import CoeffIfc
from jpeg_output import BlockId

# BEGIN-CORE
# Zig-zag order (T.81 Figure 5): the k-th coefficient's row-major position is ZIGZAG[k]. The scan runs along the
# anti-diagonals (row + column = d), down-left on odd ones and up-right on even ones.
ZIGZAG = [i * 8 + d - i if d % 2 else (d - i) * 8 + i for d in range(15) for i in range(8) if 0 <= d - i <= 7]


# BEGIN-STITCH
class Dqt(Component):
    def construct(s):
        s.img_start_i = InPort()  # Drops the coefficients in flight.
        s.img_tables_i = [InPort(2) for _ in range(3)]  # The Y, Cb and Cr tables.
        s.cfg_valid_i = InPort()  # A DQT segment's body: per table, its number then 64 entries.
        s.cfg_data_i = InPort(8)
        s.cfg_last_i = InPort()
        s.inp = CoeffIfc(producer=False)
        s.out_accept_i = InPort()  # The IDCT can take a block.
        s.out_valid_o = OutPort()
        s.out_data_o = OutPort(16)
        s.out_idx_o = OutPort(6)  # Row-major.
        s.out_id_o = OutPort(BlockId)
        s.out_eob_o = OutPort()
        # END-STITCH

        # The tables: a segment's bytes are numbered from its first table's number (0xFF), as the original does, so
        # that a second table in the same segment overwrites the first's.
        s.dqt = [Wire(8) for _ in range(256)]
        s.cfg_idx = Wire(8)
        s.cfg_table = Wire(2)

        @update_ff
        def configure():
            if s.reset:
                s.cfg_idx <<= 0xFF
            elif s.cfg_valid_i:
                s.cfg_idx <<= 0xFF if s.cfg_last_i else s.cfg_idx + 1
            if s.cfg_valid_i & (s.cfg_idx == 0xFF):
                s.cfg_table <<= s.cfg_data_i[0:2]
            if s.cfg_valid_i & (s.cfg_idx != 0xFF):
                s.dqt[concat(s.cfg_table, s.cfg_idx[0:6])] <<= s.cfg_data_i

        # The zig-zag order, as constant wires (PyMTL3 translation takes constant scalars from Python, not lists).
        s.zigzag = [Wire(6) for _ in range(64)]
        for wire, pos in zip(s.zigzag, ZIGZAG):
            wire //= pos

        # Stage 1: the coefficient, and its table's entry (by its block's kind: Y, Cb or Cr; end-of-image blocks use
        # table 0) read from the RAM. Stage 2: the dequantized coefficient at its position.
        s.table_sel = Wire(2)
        s.valid1 = Wire()
        s.data1 = Wire(16)
        s.idx1 = Wire(6)
        s.id1 = Wire(BlockId)
        s.entry1 = Wire(8)
        s.eob = Wire(2)  # Per stage.

        @update
        def select():
            s.table_sel @= 0
            if s.inp.id.kind < 3:
                s.table_sel @= s.img_tables_i[s.inp.id.kind]
            s.inp.blk_space @= s.out_accept_i & (s.eob == 0)

        @update_ff
        def stages():
            if s.reset:
                s.valid1 <<= 0
                s.out_valid_o <<= 0
                s.eob <<= 0
            else:
                s.valid1 <<= s.inp.valid & ~s.img_start_i
                s.out_valid_o <<= s.valid1 & ~s.img_start_i
                s.eob <<= concat(s.eob[0], s.inp.eob)
            if s.inp.valid:
                s.data1 <<= s.inp.data
                s.idx1 <<= s.inp.idx
                s.id1 <<= s.inp.id
                s.entry1 <<= s.dqt[concat(s.table_sel, s.inp.idx)]
            if s.valid1:
                s.out_data_o <<= s.data1 * zext(s.entry1, 16)
                s.out_idx_o <<= s.zigzag[s.idx1]
                s.out_id_o <<= s.id1

        s.out_eob_o //= s.eob[1]
        # END-CORE
# END-COMPONENT

# core_jpeg's jpeg_dqt (../SPEC.md), new in the decoder: the quantization tables (DQT segments' bodies, written into a
# 4 x 64-byte lib.memory Memory) and a two-stage pipeline that dequantizes each coefficient (times its table's entry,
# read from the Memory's synchronous read port in the first stage) and moves it from zig-zag order to its row-major
# position in the block.

# BEGIN-COMPONENT
from amaranth import Array, Cat, Const, Module, Mux, Signal
from amaranth.lib import wiring
from amaranth.lib.memory import Memory
from amaranth.lib.wiring import In, Out

from jpeg_huffman import Coeffs
from jpeg_output import BlockId

# BEGIN-CORE
# Zig-zag order (T.81 Figure 5): the k-th coefficient's row-major position is ZIGZAG[k]. The scan runs along the
# anti-diagonals (row + column = d), down-left on odd ones and up-right on even ones.
ZIGZAG = [i * 8 + d - i if d % 2 else (d - i) * 8 + i for d in range(15) for i in range(8) if 0 <= d - i <= 7]


# BEGIN-STITCH
class Dqt(wiring.Component):
    img_start: In(1)  # Drops the coefficients in flight.
    img_tables: In(2).array(3)  # The Y, Cb and Cr components' tables.
    cfg_valid: In(1)  # A DQT segment's body: per table, its number then 64 entries.
    cfg_data: In(8)
    cfg_last: In(1)
    inp: In(Coeffs)  # (Its space: the IDCT can take a block and no block end is in flight.)
    out_accept: In(1)  # The IDCT can take a block.
    out_valid: Out(1)
    out_data: Out(16)
    out_idx: Out(6)  # Row-major.
    out_id: Out(32)
    out_eob: Out(1)

    def elaborate(self, platform):
        m = Module()
        # END-STITCH
        # The tables: a segment's bytes are numbered from its first table's number (0xFF), as the original does, so
        # that a second table in the same segment overwrites the first's.
        m.submodules.dqt = dqt = Memory(shape=8, depth=256, init=[])
        wr_port, rd_port = dqt.write_port(), dqt.read_port()
        cfg_idx = Signal(8, init=0xFF)
        cfg_table = Signal(2, reset_less=True)
        with m.If(self.cfg_valid):
            m.d.sync += cfg_idx.eq(Mux(self.cfg_last, 0xFF, cfg_idx + 1))
            with m.If(cfg_idx == 0xFF):
                m.d.sync += cfg_table.eq(self.cfg_data[:2])
        m.d.comb += [wr_port.en.eq(self.cfg_valid & (cfg_idx != 0xFF)), wr_port.addr.eq(Cat(cfg_idx[:6], cfg_table)),
                     wr_port.data.eq(self.cfg_data)]

        # Stage 1: the coefficient, and its table's entry (by its block's kind: Y, Cb or Cr; end-of-image blocks use
        # table 0) read from the Memory.
        valid1 = Signal()
        data1, idx1, id1 = Signal(16, reset_less=True), Signal(6, reset_less=True), Signal(BlockId, reset_less=True)
        eob = Signal(2)  # Per stage.
        m.d.sync += [valid1.eq(self.inp.valid & ~self.img_start), self.out_valid.eq(valid1 & ~self.img_start),
                     eob.eq(Cat(self.inp.eob, eob[0]))]
        with m.If(self.inp.valid):
            m.d.sync += [data1.eq(self.inp.data), idx1.eq(self.inp.idx), id1.eq(self.inp.id)]
        table = Array([*self.img_tables, Const(0, 2)])[self.inp.id.kind.as_value()]
        m.d.comb += [rd_port.en.eq(self.inp.valid), rd_port.addr.eq(Cat(self.inp.idx, table))]

        # Stage 2: the dequantized coefficient at its position.
        data2, idx2, id2 = Signal(16, reset_less=True), Signal(6, reset_less=True), Signal(32, reset_less=True)
        with m.If(valid1):
            m.d.sync += [data2.eq(data1 * rd_port.data), idx2.eq(Array(ZIGZAG)[idx1]), id2.eq(id1)]
        m.d.comb += [self.out_eob.eq(eob[1]), self.inp.space.eq(self.out_accept & (eob == 0))]
        # BEGIN-STITCH
        m.d.comb += [self.out_data.eq(data2), self.out_idx.eq(idx2), self.out_id.eq(id2)]
        # END-STITCH
        # END-CORE
        return m
# END-COMPONENT

# core_jpeg's 2-D IDCT, jpeg_idct (../SPEC.md), in Amaranth. Dequantized coefficients arrive one at a time, by
# position in their 8x8 block, and each block's 64 results leave in column-major order with the block's id:
#
#   coefficients -> BlockBuffer (4 blocks)  -> JpegIdct (rows)    -> BlockBuffer (2 blocks, read by column)
#                -> JpegIdct (columns)      -> results, with the block's id from a SyncFIFO of eight
#
# One BlockBuffer component class (its constructor's Python arguments: width, block count, read direction and
# whether unwritten values read as 0) serves as both the input buffer and the transpose buffer: a stream in, a
# stream of four-value rows out. Its four banks are lib.memory Memories with synchronous read ports, enabled only
# while reading a block (so they hold otherwise; an Amaranth Memory always has initial contents, here zeros).
# JpegIdct is the jpeg-idct design's (jpeg_idct.py), instantiated for rows and columns; the id FIFO is lib.fifo's
# SyncFIFO (its own structure: a level count where SystemVerilog's has wrap-bit pointers, two more flops). Memories
# and SyncFIFO come from the standard library, so there's no library code to mark. An image start resets the
# buffers and the FIFO (ResetInserter), which clears exactly their control state. Reset clears only control state:
# states, pointers, valids and the written-coefficient bits.
import sys

from amaranth import ClockDomain, ClockSignal, ResetSignal
from amaranth.back import verilog

# BEGIN-COMPONENT
from amaranth import Array, Cat, Const, Module, Mux, ResetInserter, Signal, signed
from amaranth.lib import data, stream, wiring
from amaranth.lib.fifo import SyncFIFO
from amaranth.lib.memory import Memory
from amaranth.lib.wiring import In, Out

from jpeg_idct import JpegIdct


# BEGIN-CORE
# Blocks of 64 values, written one at a time by row-major position and read four per cycle, a row (or transposed, a
# column) every eight cycles, in the order JpegIdct takes them (out.payload.idx 0-7): even-numbered values of the row
# at indexes 0, 2, 5 and 7, odd-numbered at 1, 3, 4 and 6. The blocks (a power of 2) are written and read in turn: a
# block is complete at `last`, and its read-out (two cycles after it's complete and out_ready, then 64 cycles) frees
# it. If sparse, values not written since the block was last read out read as 0.
# BEGIN-STITCH
class BlockBuffer(wiring.Component):
    def __init__(self, width, blocks, transposed=False, sparse=False):
        self.blocks, self.transposed, self.sparse = blocks, transposed, sparse
        super().__init__({
            "inp": In(stream.Signature(data.StructLayout({"data": signed(width), "idx": 6}))),  # Ready: not complete.
            "last": In(1),  # Completes the block being written, if inp.ready.
            "out_ready": In(1),  # Checked before each block's read-out.
            "out": Out(stream.Signature(data.StructLayout({"data": data.ArrayLayout(signed(width), 4), "idx": 3}),
                                        always_ready=True)),
        })

    def elaborate(self, platform):
        m = Module()
        # END-STITCH
        # Bank k holds values 2k and 2k+1 of each row (transposed: of each column), so that a cycle reads one from
        # each. A value's address in its bank: its block, then its row (column) and which of the pair it is.
        def bank(idx):
            return idx[4:6] if self.transposed else idx[1:3]

        def offset(idx):
            return idx[:4] if self.transposed else Cat(idx[0], idx[3:6])

        # The value bank k outputs at read-out position pos (row or column pos[3:6], index pos[:3]).
        def value(pos, k):
            odd = pos[0] ^ pos[2]
            return Cat(pos[3:6], odd, Const(k, 2)) if self.transposed else Cat(odd, Const(k, 2), pos[3:6])

        # Blocks complete and not yet read out, and the blocks being written and read.
        complete = Array(Signal(name=f"complete{b}") for b in range(self.blocks))
        wr_blk, rd_blk = Signal(range(self.blocks)), Signal(range(self.blocks))
        rd_pos = Signal(6)
        rd_done = Signal()
        wr = self.inp.valid & self.inp.ready
        m.d.comb += self.inp.ready.eq(~complete[wr_blk])
        with m.If(self.last & self.inp.ready):
            m.d.sync += [complete[wr_blk].eq(1), wr_blk.eq(wr_blk + 1)]
        with m.If(rd_done):
            m.d.sync += [complete[rd_blk].eq(0), rd_blk.eq(rd_blk + 1)]
        with m.FSM() as fsm:
            with m.State("IDLE"):
                with m.If(complete[rd_blk] & self.out_ready):
                    m.next = "SETUP"
            with m.State("SETUP"):
                m.next = "ACTIVE"
            with m.State("ACTIVE"):
                m.d.sync += rd_pos.eq(rd_pos + 1)
                m.d.comb += rd_done.eq(rd_pos == 63)
                with m.If(rd_done):
                    m.next = "IDLE"
        m.d.comb += [self.out.valid.eq(fsm.ongoing("ACTIVE")), self.out.payload.idx.eq(rd_pos[:3])]

        # The banks, read (while reading a block) a cycle ahead: in SETUP the first position, then each next one.
        reading = ~fsm.ongoing("IDLE")
        rd_next = (rd_pos + fsm.ongoing("ACTIVE"))[:6]
        rd_data = []
        for k in range(4):
            mem = m.submodules[f"bank{k}"] = Memory(shape=self.inp.payload.data.shape(), depth=self.blocks * 16,
                                                    init=[])
            wr_port, rd_port = mem.write_port(), mem.read_port()
            m.d.comb += [
                wr_port.en.eq(wr & (bank(self.inp.payload.idx) == k)),
                wr_port.addr.eq(Cat(offset(self.inp.payload.idx), wr_blk)),
                wr_port.data.eq(self.inp.payload.data),
                rd_port.en.eq(reading),
                rd_port.addr.eq(Cat(offset(value(rd_next, 0)), rd_blk)),
            ]
            rd_data.append(rd_port.data)

        if self.sparse:
            # Which values each block has had written since its last read-out (each block's a word), read alongside
            # the banks.
            written = Array(Signal(64, name=f"written{b}") for b in range(self.blocks))
            rd_written = Signal(4, reset_less=True)
            with m.If(rd_done):
                m.d.sync += written[rd_blk].eq(0)
            with m.If(wr):
                m.d.sync += written[wr_blk].eq(written[wr_blk] | (1 << self.inp.payload.idx))
            with m.If(reading):
                m.d.sync += rd_written.eq(Cat(written[rd_blk].bit_select(value(rd_next, k), 1) for k in range(4)))
            rd_data = [Mux(rd_written[k], d, 0) for k, d in enumerate(rd_data)]
        m.d.comb += [self.out.payload.data[k].eq(d) for k, d in enumerate(rd_data)]
        return m
# END-CORE


class JpegIdct2d(wiring.Component):
    # END-COMPONENT
    clk_i: In(1)
    rst_i: In(1)
    # BEGIN-COMPONENT
    img_start_i: In(1)  # Empties the IDCT (held for an image's header).
    img_end_i: In(1)  # (Unused, as in the original.)
    inport_valid_i: In(1)  # A coefficient, written only if inport_accept_o.
    inport_data_i: In(16)
    inport_idx_i: In(6)  # Its position in the block, row-major.
    inport_eob_i: In(1)  # Ends the block (with or without a coefficient), if inport_accept_o.
    inport_id_i: In(32)  # The block's id, taken at its end.
    outport_accept_i: In(1)  # The consumer has space for a block: checked before each block's read-out.
    inport_accept_o: Out(1)
    outport_valid_o: Out(1)
    outport_data_o: Out(32)
    outport_idx_o: Out(6)  # Of the result, row-major (results leave column by column).
    outport_id_o: Out(32)

    def elaborate(self, platform):
        m = Module()
        # END-COMPONENT
        m.domains.sync = ClockDomain()
        m.d.comb += [ClockSignal().eq(self.clk_i), ResetSignal().eq(self.rst_i)]
        # BEGIN-COMPONENT
        # BEGIN-CORE
        # The pipeline: coefficients to rows to columns.
        # BEGIN-STITCH
        flush = ResetInserter(self.img_start_i)
        m.submodules.blocks = blocks = flush(BlockBuffer(16, 4, sparse=True))
        m.submodules.rows = rows = JpegIdct(in_width=16, out_shift=11, transposed=False)
        m.submodules.transpose = transpose = flush(BlockBuffer(32, 2, transposed=True))
        m.submodules.cols = cols = JpegIdct(in_width=32, out_shift=15, transposed=True)
        m.submodules.ids = ids = flush(SyncFIFO(width=32, depth=8))

        def feed(idct, rows):  # A JpegIdct's inputs: a buffer's rows.
            m.d.comb += [idct.img_start_i.eq(self.img_start_i), idct.inport_valid_i.eq(rows.valid),
                         idct.inport_idx_i.eq(rows.payload.idx)]
            m.d.comb += [getattr(idct, f"inport_data{k}_i").eq(rows.payload.data[k]) for k in range(4)]
        feed(rows, blocks.out)
        feed(cols, transpose.out)
        m.d.comb += [
            blocks.inp.valid.eq(self.inport_valid_i), blocks.inp.payload.data.eq(self.inport_data_i),
            blocks.inp.payload.idx.eq(self.inport_idx_i), blocks.last.eq(self.inport_eob_i),
            blocks.out_ready.eq(self.outport_accept_i), self.inport_accept_o.eq(blocks.inp.ready),
            transpose.inp.valid.eq(rows.outport_valid_o), transpose.inp.payload.data.eq(rows.outport_data_o),
            transpose.inp.payload.idx.eq(rows.outport_idx_o),
            transpose.last.eq(rows.outport_valid_o & (rows.outport_idx_o == 63)),
            transpose.out_ready.eq(1),  # (Never full: it drains as fast as it fills.)
            self.outport_valid_o.eq(cols.outport_valid_o), self.outport_data_o.eq(cols.outport_data_o),
            self.outport_idx_o.eq(cols.outport_idx_o),
            ids.w_data.eq(self.inport_id_i), self.outport_id_o.eq(ids.r_data),
        ]
        # END-STITCH

        # Block ids, from each block's end of input to its last result. Ends of blocks the input buffer doesn't
        # accept are pushed too, as in the original (but none during a reset or image start, which SyncFIFO would
        # write: resets don't stop memory writes); when it's empty, its output is whatever its read pointer addresses.
        m.d.comb += [ids.w_en.eq(self.inport_eob_i & ~self.img_start_i & ~self.rst_i),
                     ids.r_en.eq(self.outport_valid_o & (self.outport_idx_o == 63))]
        # END-CORE
        return m
# END-COMPONENT


if __name__ == "__main__":
    with open(f"{sys.argv[1]}/jpeg_idct.v", "w") as f:
        f.write(verilog.convert(JpegIdct2d(), name="jpeg_idct"))

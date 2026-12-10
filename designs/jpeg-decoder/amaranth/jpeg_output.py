# core_jpeg's jpeg_output (../../jpeg-output/SPEC.md) in Amaranth: the decoder's output stage. The 2-D IDCT's samples
# (each block's 64 in column order, with the block's id: its kind and position) are written by position into three block
# buffers, Y, Cb and Cr (OutputBuffer: a lib.memory Memory, a level count and a one-sample output stage; one component
# class, its constructor's Python arguments the block count and whether it's a chroma buffer), and each Y block's id
# into lib.fifo's SyncFIFO. Once a block is buffered in all three (4:2:0: a whole MCU), its pixels are read out one per
# cycle in raster order (in 4:2:0, each chroma sample for a 2x2 of pixels), converted to RGB and registered as the
# output, with their coordinates from the id. An image start resets the buffers and the FIFO (ResetInserter), which
# clears exactly their control state, but for the 4:2:0 read address (below). Behavior is the original's, quirks
# included (noted "Original:"); reset clears only control state. The RAMs and the FIFO come from the standard library
# (lib.memory, lib.fifo), so there's no library code to mark. Memories always have initial contents in Amaranth (here
# zeros). The jpeg-output design's (../../jpeg-output/amaranth/), copied as a team reuses its own modules: here a
# sub-block of jpeg_core (jpeg_core.py), so it takes its clock and reset from the parent's sync domain (no clk_i and
# rst_i members, no __main__; the id FIFO's write mask uses ResetSignal() for rst_i), and its interface and its outputs'
# wiring are stitching (METRICS.md "Code tiers"). Its Mode, Kind and BlockId types serve the decoder's new blocks too.

# BEGIN-COMPONENT
from amaranth import Cat, Module, Mux, ResetInserter, ResetSignal, Signal, signed
from amaranth.lib import data, enum, wiring
from amaranth.lib.fifo import SyncFIFO
from amaranth.lib.memory import Memory
from amaranth.lib.wiring import In, Out


# BEGIN-CORE
# A block buffer: a RAM of `blocks` 64-sample blocks, each sample written at its position in the block that the write
# count has reached, and read out in order (raster order; for 4:2:0 chroma, an MCU's pixels in turn) through an
# output stage: the RAM's registered read and a skid register, which keeps a sample offered but not taken.
# BEGIN-STITCH
class OutputBuffer(wiring.Component):
    upsample: In(1)  # 4:2:0 chroma read order (and levels in pixels).
    push: In(1)
    push_idx: In(6)  # The sample's position in its block.
    push_data: In(32)
    pop: In(1)
    data: Out(32)  # The next sample (or, if there's none, the RAM's last read).
    level: Out(32)  # Samples written and not yet popped (4:2:0 chroma: pixels, four per sample).

    def __init__(self, blocks, chroma=False):
        self.blocks, self.chroma = blocks, chroma
        super().__init__()

    def elaborate(self, platform):
        m = Module()
        # END-STITCH
        m.submodules.ram = ram = Memory(shape=32, depth=self.blocks * 64, init=[])
        wr_port, rd_port = ram.write_port(), ram.read_port()
        wr_ptr, rd_ptr = Signal(range(self.blocks * 64)), Signal(range(self.blocks * 64))
        rd_valid, skid = Signal(), Signal()
        skid_data = Signal(32, reset_less=True)
        valid = rd_valid | skid
        taken = self.pop & valid

        # The level: 32 bits, as the original's, since after an image's last pixel a 4:2:0 chroma level grows
        # unbounded.
        with m.If(self.push | taken):
            m.d.sync += self.level.eq(self.level + Mux(self.push, Mux(self.upsample, 4, 1), 0) - taken)

        # A read is taken (the address advances) when there's a sample to read and the output stage is free or being
        # popped. (Original: a chroma buffer reads while its level counts more than one sample, including the one in
        # its output stage; the Y buffer while its write count is ahead of its reads.)
        advance = (self.level > 1 if self.chroma else wr_ptr != rd_ptr) & (~valid | self.pop)
        with m.If(self.push):
            m.d.sync += wr_ptr.eq(wr_ptr + 1)
        with m.If(advance):
            m.d.sync += rd_ptr.eq(rd_ptr + 1)
        rd_addr = rd_ptr

        if self.chroma:
            # 4:2:0: pixel p of an MCU (in Y block p[6:8], row p[3:6], column p[:3]) reads row (p[4:6], p[7]) and
            # column (p[1:3], p[6]) of the chroma block in slot `mcu`, which advances every 256 pixels. up_addr holds
            # the next read's position. (Original: an image start doesn't clear it, so an image's first read can use
            # the last's: it's reset only by the domain's reset.)
            def chroma_pos(p):
                return Cat(p[1:3], p[6], p[4:6], p[7])
            pix, mcu = Signal(8), Signal(range(self.blocks))
            up_addr = Signal(6, reset_less=True)
            with m.If(ResetSignal()):
                m.d.sync += up_addr.eq(0)
            with m.Elif(advance):
                m.d.sync += [pix.eq(pix + 1), up_addr.eq(chroma_pos(pix + 1))]
                with m.If(pix == 255):
                    m.d.sync += mcu.eq(mcu + 1)
            rd_addr = Mux(self.upsample, Cat(up_addr, mcu), rd_ptr)

        # The RAM: written whenever a sample comes (an image start doesn't stop it), and read every cycle, registered.
        # (Original: the read isn't held, and a pop with no sample shows it.)
        m.d.comb += [wr_port.en.eq(self.push), wr_port.addr.eq(Cat(self.push_idx, wr_ptr[6:])),
                     wr_port.data.eq(self.push_data), rd_port.addr.eq(rd_addr)]

        # The output stage: the sample read (if a read was taken), or the skid register's, which takes a read sample
        # that isn't popped and holds it until it is.
        m.d.sync += [rd_valid.eq(advance), skid.eq(valid & ~self.pop)]
        with m.If(rd_valid & ~skid & ~self.pop):
            m.d.sync += skid_data.eq(rd_port.data)
        m.d.comb += self.data.eq(Mux(skid, skid_data, rd_port.data))
        return m


class Mode(enum.Enum, shape=2):
    MONOCHROME = 0
    YCBCR_444 = 1
    YCBCR_420 = 2
    UNSUPPORTED = 3


class Kind(enum.Enum, shape=2):
    Y = 0
    CB = 1
    CR = 2
    EOI = 3  # The blocks after an image's last.


BlockId = data.StructLayout({"x": 16, "y": 14, "kind": Kind})  # The block's position, in blocks, and kind.


# BEGIN-STITCH
class JpegOutput(wiring.Component):
    img_start_i: In(1)
    img_end_i: In(1)
    img_width_i: In(16)
    img_height_i: In(16)
    img_mode_i: In(Mode)
    inport_valid_i: In(1)
    inport_data_i: In(32)
    inport_idx_i: In(6)
    inport_id_i: In(BlockId)
    outport_accept_i: In(1)
    inport_accept_o: Out(1)
    outport_valid_o: Out(1)
    outport_width_o: Out(16)
    outport_height_o: Out(16)
    outport_pixel_x_o: Out(16)
    outport_pixel_y_o: Out(16)
    outport_pixel_r_o: Out(8)
    outport_pixel_g_o: Out(8)
    outport_pixel_b_o: Out(8)
    idle_o: Out(1, init=1)

    def elaborate(self, platform):
        m = Module()
        # END-STITCH
        # Samples go to their kind's buffer, end-of-image blocks' to all three; each Y block's id, with its first
        # sample, to the FIFO.
        in_id = self.inport_id_i
        push = {kind: self.inport_valid_i & ((in_id.kind == kind) | (in_id.kind == Kind.EOI)) for kind in Kind}
        upsample = self.img_mode_i == Mode.YCBCR_420
        pop = Signal()

        # BEGIN-STITCH
        flush = ResetInserter(self.img_start_i)
        m.submodules.y = y = flush(OutputBuffer(8))
        m.submodules.cb = cb = flush(OutputBuffer(4, chroma=True))
        m.submodules.cr = cr = flush(OutputBuffer(4, chroma=True))
        m.submodules.ids = ids = flush(SyncFIFO(width=32, depth=8))
        for buf, kind in ((y, Kind.Y), (cb, Kind.CB), (cr, Kind.CR)):
            m.d.comb += [buf.push.eq(push[kind]), buf.push_idx.eq(self.inport_idx_i),
                         buf.push_data.eq(self.inport_data_i), buf.pop.eq(pop)]
        m.d.comb += [cb.upsample.eq(upsample), cr.upsample.eq(upsample), ids.w_data.eq(in_id)]
        id = BlockId(ids.r_data)  # The oldest Y block's: the one being output.
        # END-STITCH
        # (Masked during a reset or image start, which SyncFIFO would write: resets don't stop memory writes.)
        m.d.comb += ids.w_en.eq(push[Kind.Y] & (self.inport_idx_i == 0) & ~self.img_start_i & ~ResetSignal())

        # Blocks are taken while there's room for two more Y blocks and a chroma block's worth of 4:2:0 pixels, and
        # always once idle. (Original: the Cr level stands for both chroma buffers'.)
        m.d.comb += self.inport_accept_o.eq((y.level <= 384) & (cr.level <= 128) | self.idle_o)

        # Read-out: a block's 64 pixels (pix), one per cycle that the output register is free, from when it's
        # buffered (4:2:0: its whole MCU, for the first of the MCU's four Y blocks, counted by quad). (Original: an
        # unsupported mode waits as 4:2:0 does.)
        active, pix, quad = Signal(), Signal(6), Signal(2)
        m.d.comb += [pop.eq(active & (~self.outport_valid_o | self.outport_accept_i)),
                     ids.r_en.eq(pop & (pix == 63))]
        with m.If(self.img_start_i):
            m.d.sync += [active.eq(0), pix.eq(0), quad.eq(0)]
        with m.Elif(~active):
            with m.Switch(self.img_mode_i):
                with m.Case(Mode.MONOCHROME):
                    m.d.sync += active.eq(y.level >= 64)
                with m.Case(Mode.YCBCR_444):
                    m.d.sync += active.eq((y.level >= 64) & (cb.level >= 64) & (cr.level >= 64))
                with m.Default():
                    m.d.sync += active.eq((quad != 0) | (y.level >= 256) & (cb.level >= 256) & (cr.level >= 256))
        with m.Elif(pop):
            m.d.sync += pix.eq(pix + 1)
            with m.If(pix == 63):
                m.d.sync += active.eq(0)
                with m.If(upsample):
                    m.d.sync += quad.eq(quad + 1)

        # Color conversion (JFIF YCbCr to RGB, coefficients in 1/4096ths; samples are centered on 0), saturated, in
        # the original's 32-bit arithmetic (Amaranth's widens: products are truncated explicitly).
        def scale(v, c):  # v * c / 4096, rounded down.
            return (v.as_signed() * c)[:32].as_signed() >> 12

        def saturate(v):
            return Mux(v < 0, 0, Mux(v > 255, 255, v[:8]))
        luma, r, g, b = (Signal(signed(32), name=n) for n in ("luma", "r", "g", "b"))
        m.d.comb += luma.eq(128 + y.data.as_signed())
        with m.If(self.img_mode_i == Mode.MONOCHROME):
            m.d.comb += [r.eq(luma), g.eq(luma), b.eq(luma)]
        with m.Else():
            m.d.comb += [r.eq(luma + scale(cr.data, 5743)),  # 1.402 Cr
                         g.eq(luma - scale(cb.data, 1410) - scale(cr.data, 2925)),  # 0.34414 Cb, 0.71414 Cr
                         b.eq(luma + scale(cb.data, 7258))]  # 1.772 Cb

        # The output pixel, registered as it's popped (at its block's position x 8, plus its column and row), valid
        # unless it's an end-of-image block's.
        pixel_x, pixel_y = Signal(16, reset_less=True), Signal(16, reset_less=True)
        rgb = [Signal(8, reset_less=True, name=f"pixel_{c}") for c in "rgb"]
        with m.If(~self.outport_valid_o | self.outport_accept_i):
            m.d.sync += self.outport_valid_o.eq(active & (id.kind != Kind.EOI))
        with m.If(pop):
            m.d.sync += [pixel_x.eq(Cat(pix[:3], id.x[:13])), pixel_y.eq(Cat(pix[3:], id.y[:13]))]
            m.d.sync += [reg.eq(saturate(v)) for reg, v in zip(rgb, (r, g, b))]

        # Idle from reset, and from when an end-of-image block is the oldest, until the next image.
        with m.If(self.img_start_i):
            m.d.sync += self.idle_o.eq(0)
        with m.Elif(ids.r_rdy & (id.kind == Kind.EOI)):
            m.d.sync += self.idle_o.eq(1)
        # BEGIN-STITCH
        m.d.comb += [self.outport_width_o.eq(self.img_width_i), self.outport_height_o.eq(self.img_height_i),
                     self.outport_pixel_x_o.eq(pixel_x), self.outport_pixel_y_o.eq(pixel_y),
                     self.outport_pixel_r_o.eq(rgb[0]), self.outport_pixel_g_o.eq(rgb[1]),
                     self.outport_pixel_b_o.eq(rgb[2])]
        # END-STITCH
        # END-CORE
        return m
# END-COMPONENT

# core_jpeg's jpeg_output (../SPEC.md) in PyMTL3: the decoder's output stage. The 2-D IDCT's samples (each block's 64
# in column order, with the block's id: its kind and position, a bitstruct) are written by position into three block
# buffers, Y, Cb and Cr (OutputBuffer: a RAM, the stdlib's RegisterFile read through a register, a level count and a
# one-sample output stage), and each Y block's id into a FIFO (Fifo). Once a block is buffered in all three (4:2:0: a
# whole MCU), its pixels are read out one per cycle in raster order (in 4:2:0, each chroma sample for a 2x2 of
# pixels), converted to RGB and registered as the output, with their coordinates from the id. The two sub-blocks, and
# their instantiation, are the stitching. Behavior is the original's, quirks included (noted "Original:"); reset clears
# only control state. PyMTL3 names the clock and reset clk and reset: adapter.sv renames them.
import os
import sys

from pymtl3.passes.backends.verilog import VerilogTranslationPass

# BEGIN-COMPONENT
from pymtl3 import (Bits2, Bits14, Bits16, Bits32, Component, InPort, OutPort, Wire, bitstruct, clog2, concat, sext,
                    update, update_ff, zext)
from pymtl3.stdlib.basic_rtl import RegisterFile

# BEGIN-CORE
MONOCHROME, YCBCR_444, YCBCR_420, UNSUPPORTED = range(4)  # img_mode_i.
Y, CB, CR, EOI = range(4)  # Block kinds (EOI: the blocks after an image's last).


@bitstruct
class BlockId:
    kind: Bits2
    y: Bits14  # The block's position, in blocks.
    x: Bits16


# A block buffer: a RAM of `blocks` 64-sample blocks, each sample written at its position in the block that the write
# count has reached, and read out in order (raster order; for 4:2:0 chroma, an MCU's pixels in turn) through an output
# stage: the RAM's registered read and a skid register, which keeps a sample offered but not taken.
# BEGIN-STITCH
class OutputBuffer(Component):
    def construct(s, blocks, chroma=False):
        s.flush_i = InPort()  # (An image start.)
        if chroma:
            s.upsample_i = InPort()  # 4:2:0 read order (and levels in pixels).
        s.push_i = InPort()
        s.push_idx_i = InPort(6)  # The sample's position in its block.
        s.push_data_i = InPort(32)
        s.pop_i = InPort()
        s.data_o = OutPort(32)  # The next sample (or, if there's none, the RAM's last read).
        s.level_o = OutPort(32)  # Samples written and not yet popped (4:2:0 chroma: pixels, four per sample).
        # END-STITCH
        aw = clog2(blocks * 64)
        s.wr_ptr = Wire(aw)
        s.rd_ptr = Wire(aw)
        s.rd_addr = Wire(aw)
        s.rd_data = Wire(32)
        s.skid_data = Wire(32)
        s.rd_valid = Wire()
        s.skid = Wire()
        s.valid = Wire()
        s.read_ok = Wire()
        s.advance = Wire()
        s.step = Wire(3)  # The level's increment per sample (4:2:0 chroma: 4).
        s.added = Wire(3)

        # The level: 32 bits, as the original's, since after an image's last pixel a 4:2:0 chroma level grows unbounded.
        @update_ff
        def level():
            if s.reset | s.flush_i:
                s.level_o <<= 0
            elif s.push_i | (s.pop_i & s.valid):
                s.level_o <<= s.level_o + zext(s.added, 32) - zext(s.pop_i & s.valid, 32)

        # A read is taken (the address advances) when there's a sample to read (read_ok, below) and the output stage is
        # free or being popped.
        @update
        def status():
            s.added @= s.step if s.push_i else 0
            s.valid @= s.rd_valid | s.skid
            s.advance @= s.read_ok & (~s.valid | s.pop_i)
            s.data_o @= s.skid_data if s.skid else s.rd_data

        @update_ff
        def pointers():
            if s.reset | s.flush_i:
                s.wr_ptr <<= 0
                s.rd_ptr <<= 0
            else:
                if s.push_i:
                    s.wr_ptr <<= s.wr_ptr + 1
                if s.advance:
                    s.rd_ptr <<= s.rd_ptr + 1

        if chroma:
            # A chroma buffer reads while its level counts more than one sample (Original: including the one in its
            # output stage). 4:2:0: pixel p of an MCU (in Y block p[6:8], row p[3:6], column p[0:3]) reads row
            # {p[7], p[4:6]} and column {p[6], p[1:3]} of the chroma block in slot `mcu`, which advances every 256
            # pixels. up_addr holds the next read's position. (Original: a flush doesn't clear it, so an image's first
            # read can use the last's.)
            s.pix = Wire(8)
            s.pix_next = Wire(8)
            s.mcu = Wire(aw - 6)
            s.up_addr = Wire(6)

            @update_ff
            def upsampling():
                if s.reset | s.flush_i:
                    s.pix <<= 0
                    s.mcu <<= 0
                elif s.advance:
                    s.pix <<= s.pix_next
                    if s.pix == 255:
                        s.mcu <<= s.mcu + 1
                if s.reset:
                    s.up_addr <<= 0
                elif s.advance:
                    s.up_addr <<= concat(s.pix_next[7], s.pix_next[4:6], s.pix_next[6], s.pix_next[1:3])

            @update
            def read_address():
                s.read_ok @= s.level_o > 1
                s.step @= 4 if s.upsample_i else 1
                s.pix_next @= s.pix + 1
                s.rd_addr @= concat(s.mcu, s.up_addr) if s.upsample_i else s.rd_ptr
        else:
            # The Y buffer reads while its write count is ahead of its reads.
            s.read_ok //= lambda: s.wr_ptr != s.rd_ptr
            s.step //= 1
            s.rd_addr //= s.rd_ptr

        # The RAM: written whenever a sample comes (a flush doesn't stop it), and read every cycle, registered.
        # (Original: the read isn't held, and a pop with no sample shows it.)
        # BEGIN-STITCH
        s.ram = RegisterFile(Bits32, blocks * 64)
        s.ram.wen[0] //= s.push_i
        s.ram.waddr[0][6:aw] //= s.wr_ptr[6:aw]
        s.ram.waddr[0][0:6] //= s.push_idx_i
        s.ram.wdata[0] //= s.push_data_i
        s.ram.raddr[0] //= s.rd_addr
        # END-STITCH

        # The output stage: the sample read (if a read was taken), or the skid register's, which takes a read sample
        # that isn't popped and holds it until it is.
        @update_ff
        def output_stage():
            s.rd_data <<= s.ram.rdata[0]
            if s.reset | s.flush_i:
                s.rd_valid <<= 0
                s.skid <<= 0
            else:
                s.rd_valid <<= s.advance
                s.skid <<= s.valid & ~s.pop_i
            if s.rd_valid & ~s.skid & ~s.pop_i:
                s.skid_data <<= s.rd_data


# A FIFO of `depth` values of type Type (pushes when full are dropped), its head readable even when empty. (Not the
# stdlib's NormalQueueRTL, the same structure, which can't be flushed: a child's reset is always its parent's.)
# BEGIN-LIBRARY
class Fifo(Component):
    def construct(s, Type, depth):
        s.flush_i = InPort()
        s.push_i = InPort()
        s.data_i = InPort(Type)
        s.pop_i = InPort()
        s.valid_o = OutPort()
        s.data_o = OutPort(Type)
        s.mem = [Wire(Type) for _ in range(depth)]
        s.wr_ptr = Wire(clog2(depth))
        s.rd_ptr = Wire(clog2(depth))
        s.count = Wire(clog2(depth) + 1)
        s.push = Wire()
        s.pop = Wire()

        @update
        def status():
            s.push @= s.push_i & (s.count != depth)
            s.pop @= s.pop_i & s.valid_o
            s.valid_o @= s.count != 0
            s.data_o @= s.mem[s.rd_ptr]

        @update_ff
        def pointers():
            if s.reset | s.flush_i:
                s.wr_ptr <<= 0
                s.rd_ptr <<= 0
                s.count <<= 0
            else:
                if s.push:
                    s.mem[s.wr_ptr] <<= s.data_i
                    s.wr_ptr <<= s.wr_ptr + 1
                if s.pop:
                    s.rd_ptr <<= s.rd_ptr + 1
                if s.push != s.pop:
                    s.count <<= s.count + 1 if s.push else s.count - 1
# END-LIBRARY
# END-CORE


class JpegOutput(Component):
    def construct(s):
        s.img_start_i = InPort()
        s.img_end_i = InPort()
        s.img_width_i = InPort(16)
        s.img_height_i = InPort(16)
        s.img_mode_i = InPort(2)
        s.inport_valid_i = InPort()
        s.inport_data_i = InPort(32)
        s.inport_idx_i = InPort(6)
        s.inport_id_i = InPort(BlockId)
        s.outport_accept_i = InPort()
        s.inport_accept_o = OutPort()
        s.outport_valid_o = OutPort()
        s.outport_width_o = OutPort(16)
        s.outport_height_o = OutPort(16)
        s.outport_pixel_x_o = OutPort(16)
        s.outport_pixel_y_o = OutPort(16)
        s.outport_pixel_r_o = OutPort(8)
        s.outport_pixel_g_o = OutPort(8)
        s.outport_pixel_b_o = OutPort(8)
        s.idle_o = OutPort()

        # BEGIN-CORE
        s.upsample = Wire()  # 4:2:0.
        s.pop = Wire()  # A pixel's samples, from all three buffers.
        # BEGIN-STITCH
        s.y = OutputBuffer(8)
        s.cb = OutputBuffer(4, chroma=True)
        s.cr = OutputBuffer(4, chroma=True)
        s.ids = Fifo(BlockId, 8)
        s.id = Wire(BlockId)  # The oldest Y block's: the one being output.
        for buf in s.y, s.cb, s.cr:
            buf.flush_i //= s.img_start_i
            buf.push_idx_i //= s.inport_idx_i
            buf.push_data_i //= s.inport_data_i
            buf.pop_i //= s.pop
        s.ids.flush_i //= s.img_start_i
        s.ids.data_i //= s.inport_id_i
        s.ids.data_o //= s.id
        # END-STITCH

        # Samples go to their kind's buffer, end-of-image blocks' to all three; each Y block's id, with its first
        # sample, to the FIFO.

        @update
        def route():
            kind = s.inport_id_i.kind
            s.y.push_i @= s.inport_valid_i & ((kind == Y) | (kind == EOI))
            s.cb.push_i @= s.inport_valid_i & ((kind == CB) | (kind == EOI))
            s.cr.push_i @= s.inport_valid_i & ((kind == CR) | (kind == EOI))
            s.ids.push_i @= s.y.push_i & (s.inport_idx_i == 0)
            s.upsample @= s.img_mode_i == YCBCR_420
            s.cb.upsample_i @= s.upsample
            s.cr.upsample_i @= s.upsample

        # Blocks are taken while there's room for two more Y blocks and a chroma block's worth of 4:2:0 pixels, and
        # always once idle. (Original: the Cr level stands for both chroma buffers'.)
        @update
        def accept():
            s.inport_accept_o @= (s.y.level_o <= 384) & (s.cr.level_o <= 128) | s.idle_o

        # Read-out: a block's 64 pixels (pix), one per cycle that the output register is free, from when it's
        # buffered (4:2:0: its whole MCU, for the first of the MCU's four Y blocks, counted by quad). (Original: an
        # unsupported mode waits as 4:2:0 does.)
        s.active = Wire()
        s.pix = Wire(6)
        s.quad = Wire(2)

        @update
        def pops():
            s.pop @= s.active & (~s.outport_valid_o | s.outport_accept_i)
            s.ids.pop_i @= s.pop & (s.pix == 63)

        @update_ff
        def read_out():
            if s.reset | s.img_start_i:
                s.active <<= 0
                s.pix <<= 0
                s.quad <<= 0
            elif ~s.active:
                if s.img_mode_i == MONOCHROME:
                    s.active <<= s.y.level_o >= 64
                elif s.img_mode_i == YCBCR_444:
                    s.active <<= (s.y.level_o >= 64) & (s.cb.level_o >= 64) & (s.cr.level_o >= 64)
                else:
                    s.active <<= (s.quad != 0) | (s.y.level_o >= 256) & (s.cb.level_o >= 256) & (s.cr.level_o >= 256)
            elif s.pop:
                s.pix <<= s.pix + 1
                if s.pix == 63:
                    s.active <<= 0
                    if s.upsample:
                        s.quad <<= s.quad + 1

        # Color conversion (JFIF YCbCr to RGB, coefficients in 1/4096ths; samples are centered on 0), saturated. Signed
        # products keep their low 32 bits; >>> 12 is a sign-extended slice (PyMTL3 has no signed operations).
        s.rgb = [Wire(32) for _ in range(3)]
        s.sat = [Wire(8) for _ in range(3)]

        @update
        def convert():
            luma = s.y.data_o + 128
            if s.img_mode_i == MONOCHROME:
                for k in range(3):
                    s.rgb[k] @= luma
            else:
                r_cr = s.cr.data_o * 5743  # 1.402 Cr
                g_cb = s.cb.data_o * 1410  # 0.34414 Cb
                g_cr = s.cr.data_o * 2925  # 0.71414 Cr
                b_cb = s.cb.data_o * 7258  # 1.772 Cb
                s.rgb[0] @= luma + sext(r_cr[12:32], 32)
                s.rgb[1] @= luma - sext(g_cb[12:32], 32) - sext(g_cr[12:32], 32)
                s.rgb[2] @= luma + sext(b_cb[12:32], 32)
            for k in range(3):
                if s.rgb[k][31]:
                    s.sat[k] @= 0
                elif s.rgb[k][8:31] != 0:
                    s.sat[k] @= 255
                else:
                    s.sat[k] @= s.rgb[k][0:8]

        # The output pixel, registered as it's popped (at its block's position x 8, plus its column and row), valid
        # unless it's an end-of-image block's.
        @update_ff
        def pixel():
            if s.reset:
                s.outport_valid_o <<= 0
            elif ~s.outport_valid_o | s.outport_accept_i:
                s.outport_valid_o <<= s.active & (s.id.kind != EOI)
            if s.pop:
                s.outport_pixel_x_o <<= concat(s.id.x[0:13], s.pix[0:3])
                s.outport_pixel_y_o <<= concat(s.id.y[0:13], s.pix[3:6])
                s.outport_pixel_r_o <<= s.sat[0]
                s.outport_pixel_g_o <<= s.sat[1]
                s.outport_pixel_b_o <<= s.sat[2]

        # Idle from reset, and from when an end-of-image block is the oldest, until the next image.
        @update_ff
        def idle():
            if s.reset:
                s.idle_o <<= 1
            elif s.img_start_i:
                s.idle_o <<= 0
            elif s.ids.valid_o & (s.id.kind == EOI):
                s.idle_o <<= 1
        # END-CORE

        s.outport_width_o //= s.img_width_i
        s.outport_height_o //= s.img_height_i
# END-COMPONENT


if __name__ == "__main__":
    os.chdir(sys.argv[1])  # The translation pass writes to the working directory (JpegOutput_noparam__pickled.v).
    top = JpegOutput()
    top.set_metadata(VerilogTranslationPass.enable, True)
    top.elaborate()
    top.apply(VerilogTranslationPass())

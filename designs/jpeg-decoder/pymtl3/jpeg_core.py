# core_jpeg's jpeg_core (../SPEC.md) in PyMTL3: the whole baseline JPEG decoder, JPEG file bytes in and RGB pixels
# with their coordinates out, as a pipeline of components:
#
#   JpegInput   markers and segments: DQT bodies to Dqt, the frame header's fields to the stages, scan bytes
#               (jpeg_input.py, the jpeg-input design's)
#   BitBuffer   the scan's next 32 bits, from any bit position                                  (jpeg_huffman.py)
#   McuProc     Huffman decoding of each block's coefficients (with Dht, the standard tables generated from T.81
#               Annex K, and McuId, each block's kind and position)                             (jpeg_huffman.py)
#   Dqt         dequantization, and zig-zag order to row-major                                  (jpeg_dqt.py)
#   JpegIdct2d  the 2-D IDCT (jpeg_idct2d.py and jpeg_idct.py, the jpeg-idct2d design's)
#   JpegOutput  YCbCr to RGB (4:2:0 chroma upsampled) and the pixel output (jpeg_output.py, the jpeg-output design's)
#
# Flow control: the bit buffer holds back scan bytes when full; a block's decoding starts only when the IDCT can take
# it; the output stage holds back IDCT blocks when its buffers are full. The reused components are copied as a team
# reuses its own components, adapted only as sub-blocks (their headers say how). The new blocks' links to each other
# are interfaces, one `//=` each; the reused ones' ports are flat, the host's, joined port by port. The original's
# writable Huffman tables (SUPPORT_WRITABLE_DHT) aren't implemented: the host uses the standard ones, and DHT segments
# are accepted and ignored, as there. JpegCore only connects the stages: its core is stitching. PyMTL3 names the clock
# and reset clk and reset: adapter.sv renames them.
import os
import sys

from pymtl3.passes.backends.verilog import VerilogTranslationPass

# BEGIN-COMPONENT
from pymtl3 import Component, InPort, OutPort, connect

from jpeg_dqt import Dqt
from jpeg_huffman import BitBuffer, Dht, McuProc
from jpeg_idct2d import JpegIdct2d
from jpeg_input import JpegInput
from jpeg_output import JpegOutput


class JpegCore(Component):
    def construct(s):
        s.inport_valid_i = InPort()  # JPEG file bytes, four per word (AXI-Stream).
        s.inport_data_i = InPort(32)
        s.inport_strb_i = InPort(4)
        s.inport_last_i = InPort()
        s.outport_accept_i = InPort()
        s.inport_accept_o = OutPort()
        s.outport_valid_o = OutPort()  # A pixel.
        s.outport_width_o = OutPort(16)
        s.outport_height_o = OutPort(16)
        s.outport_pixel_x_o = OutPort(16)
        s.outport_pixel_y_o = OutPort(16)
        s.outport_pixel_r_o = OutPort(8)
        s.outport_pixel_g_o = OutPort(8)
        s.outport_pixel_b_o = OutPort(8)
        s.idle_o = OutPort()

        # BEGIN-CORE
        # BEGIN-STITCH
        s.inp = inp = JpegInput()
        s.bits = bits = BitBuffer()
        s.dht = dht = Dht()
        s.mcu = mcu = McuProc()
        s.dqt = dqt = Dqt()
        s.idct = idct = JpegIdct2d()
        s.out = out = JpegOutput()
        for name in "inport_valid_i", "inport_data_i", "inport_strb_i", "inport_last_i", "inport_accept_o":
            connect(getattr(inp, name), getattr(s, name))
        for name in ("outport_accept_i", "outport_valid_o", "outport_width_o", "outport_height_o", "outport_pixel_x_o",
                     "outport_pixel_y_o", "outport_pixel_r_o", "outport_pixel_g_o", "outport_pixel_b_o", "idle_o"):
            connect(getattr(out, name), getattr(s, name))
        inp.dqt_cfg_accept_i //= 1
        inp.dht_cfg_accept_i //= 1
        inp.data_accept_i //= bits.in_accept_o
        bits.flush_i //= inp.img_start_o
        bits.in_valid_i //= inp.data_valid_o
        bits.in_data_i //= inp.data_data_o
        bits.in_last_i //= inp.data_last_o
        mcu.bits //= bits.out
        mcu.lookup //= dht.lookup
        mcu.out //= dqt.inp
        for blk in mcu, dqt, idct, out:
            blk.img_start_i //= inp.img_start_o
        for blk in mcu, idct, out:
            blk.img_end_i //= inp.img_end_o
        for blk in mcu, out:
            blk.img_width_i //= inp.img_width_o
            blk.img_mode_i //= inp.img_mode_o
        dqt.img_tables_i[0] //= inp.img_dqt_table_y_o
        dqt.img_tables_i[1] //= inp.img_dqt_table_cb_o
        dqt.img_tables_i[2] //= inp.img_dqt_table_cr_o
        dqt.cfg_valid_i //= inp.dqt_cfg_valid_o
        dqt.cfg_data_i //= inp.dqt_cfg_data_o
        dqt.cfg_last_i //= inp.dqt_cfg_last_o
        dqt.out_accept_i //= idct.inport_accept_o
        idct.inport_valid_i //= dqt.out_valid_o
        idct.inport_data_i //= dqt.out_data_o
        idct.inport_idx_i //= dqt.out_idx_o
        idct.inport_eob_i //= dqt.out_eob_o
        idct.inport_id_i //= lambda: s.dqt.out_id_o
        idct.outport_accept_i //= out.inport_accept_o
        out.img_height_i //= inp.img_height_o
        out.inport_valid_i //= idct.outport_valid_o
        out.inport_data_i //= idct.outport_data_o
        out.inport_idx_i //= idct.outport_idx_o
        out.inport_id_i //= lambda: s.idct.outport_id_o
        # END-STITCH
        # END-CORE
# END-COMPONENT


if __name__ == "__main__":
    os.chdir(sys.argv[1])  # The translation pass writes to the working directory (JpegCore_noparam__pickled.v).
    top = JpegCore()
    top.set_metadata(VerilogTranslationPass.enable, True)
    top.elaborate()
    top.apply(VerilogTranslationPass())

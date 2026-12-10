# core_jpeg's jpeg_core (../SPEC.md) in Amaranth: the whole baseline JPEG decoder, JPEG file bytes in and RGB pixels
# with their coordinates out, as a pipeline of components, each a submodule in the sync domain clocked and reset from
# clk_i and rst_i:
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
# reuses its own modules, adapted only as submodules (their headers say how). The new blocks' interfaces to each other
# are signatures, joined by wiring.connect; the reused ones' are flat, the hosts' ports, joined field by field. The
# original's writable Huffman tables (SUPPORT_WRITABLE_DHT) aren't implemented: the host uses the standard ones, and
# DHT segments are accepted and ignored, as there. JpegCore only connects the stages: its core is stitching.
import sys

from amaranth import ClockDomain, ClockSignal, ResetSignal
from amaranth.back import verilog

# BEGIN-COMPONENT
from amaranth import Module
from amaranth.lib import wiring
from amaranth.lib.wiring import In, Out

from jpeg_dqt import Dqt
from jpeg_huffman import BitBuffer, Dht, McuProc
from jpeg_idct2d import JpegIdct2d
from jpeg_input import JpegInput
from jpeg_output import JpegOutput


class JpegCore(wiring.Component):
    # END-COMPONENT
    clk_i: In(1)
    rst_i: In(1)
    # BEGIN-COMPONENT
    inport_valid_i: In(1)  # JPEG file bytes, four per word (AXI-Stream).
    inport_data_i: In(32)
    inport_strb_i: In(4)
    inport_last_i: In(1)
    outport_accept_i: In(1)
    inport_accept_o: Out(1)
    outport_valid_o: Out(1)  # A pixel.
    outport_width_o: Out(16)
    outport_height_o: Out(16)
    outport_pixel_x_o: Out(16)
    outport_pixel_y_o: Out(16)
    outport_pixel_r_o: Out(8)
    outport_pixel_g_o: Out(8)
    outport_pixel_b_o: Out(8)
    idle_o: Out(1)

    def elaborate(self, platform):
        m = Module()
        # END-COMPONENT
        m.domains.sync = ClockDomain()
        m.d.comb += [ClockSignal().eq(self.clk_i), ResetSignal().eq(self.rst_i)]
        # BEGIN-COMPONENT
        # BEGIN-CORE
        # BEGIN-STITCH
        m.submodules.input = inp = JpegInput()
        m.submodules.bits = bits = BitBuffer()
        m.submodules.dht = dht = Dht()
        m.submodules.mcu = mcu = McuProc()
        m.submodules.dqt = dqt = Dqt()
        m.submodules.idct = idct = JpegIdct2d()
        m.submodules.output = out = JpegOutput()
        wiring.connect(m, bits.out, mcu.bits)
        wiring.connect(m, mcu.lookup, dht.lookup)
        wiring.connect(m, mcu.coeffs, dqt.inp)
        start, end = inp.img_start_o, inp.img_end_o
        m.d.comb += [
            inp.inport_valid_i.eq(self.inport_valid_i), inp.inport_data_i.eq(self.inport_data_i),
            inp.inport_strb_i.eq(self.inport_strb_i), inp.inport_last_i.eq(self.inport_last_i),
            inp.dqt_cfg_accept_i.eq(1), inp.dht_cfg_accept_i.eq(1), inp.data_accept_i.eq(bits.in_accept),
            self.inport_accept_o.eq(inp.inport_accept_o),
            bits.flush.eq(start), bits.in_valid.eq(inp.data_valid_o), bits.in_data.eq(inp.data_data_o),
            bits.in_last.eq(inp.data_last_o),
            mcu.img_start.eq(start), mcu.img_end.eq(end), mcu.img_width.eq(inp.img_width_o),
            mcu.img_mode.eq(inp.img_mode_o),
            dqt.img_start.eq(start), dqt.img_tables[0].eq(inp.img_dqt_table_y_o),
            dqt.img_tables[1].eq(inp.img_dqt_table_cb_o), dqt.img_tables[2].eq(inp.img_dqt_table_cr_o),
            dqt.cfg_valid.eq(inp.dqt_cfg_valid_o), dqt.cfg_data.eq(inp.dqt_cfg_data_o),
            dqt.cfg_last.eq(inp.dqt_cfg_last_o), dqt.out_accept.eq(idct.inport_accept_o),
            idct.img_start_i.eq(start), idct.img_end_i.eq(end), idct.inport_valid_i.eq(dqt.out_valid),
            idct.inport_data_i.eq(dqt.out_data), idct.inport_idx_i.eq(dqt.out_idx), idct.inport_eob_i.eq(dqt.out_eob),
            idct.inport_id_i.eq(dqt.out_id), idct.outport_accept_i.eq(out.inport_accept_o),
            out.img_start_i.eq(start), out.img_end_i.eq(end), out.img_width_i.eq(inp.img_width_o),
            out.img_height_i.eq(inp.img_height_o), out.img_mode_i.eq(inp.img_mode_o),
            out.inport_valid_i.eq(idct.outport_valid_o), out.inport_data_i.eq(idct.outport_data_o),
            out.inport_idx_i.eq(idct.outport_idx_o), out.inport_id_i.eq(idct.outport_id_o),
            out.outport_accept_i.eq(self.outport_accept_i),
            self.outport_valid_o.eq(out.outport_valid_o), self.outport_width_o.eq(out.outport_width_o),
            self.outport_height_o.eq(out.outport_height_o), self.outport_pixel_x_o.eq(out.outport_pixel_x_o),
            self.outport_pixel_y_o.eq(out.outport_pixel_y_o), self.outport_pixel_r_o.eq(out.outport_pixel_r_o),
            self.outport_pixel_g_o.eq(out.outport_pixel_g_o), self.outport_pixel_b_o.eq(out.outport_pixel_b_o),
            self.idle_o.eq(out.idle_o),
        ]
        # END-STITCH
        # END-CORE
        return m
# END-COMPONENT


if __name__ == "__main__":
    with open(f"{sys.argv[1]}/jpeg_core.v", "w") as f:
        f.write(verilog.convert(JpegCore(), name="jpeg_core"))

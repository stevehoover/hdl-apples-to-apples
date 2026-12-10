# core_jpeg's jpeg_core (../SPEC.md) in MyHDL: the whole baseline JPEG decoder, JPEG file bytes in and RGB pixels with
# their coordinates out, as a pipeline of @block sub-blocks, which MyHDL flattens into one Verilog module:
#
#   jpeg_input   markers and segments: DQT bodies to jpeg_dqt, the frame header's fields to the stages, scan bytes
#                (jpeg_input.py, the jpeg-input design's)
#   bit_buffer   the scan's next 32 bits, from any bit position                                    (jpeg_huffman.py)
#   mcu_proc     Huffman decoding of each block's coefficients (with jpeg_dht, the standard tables generated from
#                T.81 Annex K, and mcu_id, each block's kind and position)                         (jpeg_huffman.py)
#   jpeg_dqt     dequantization, and zig-zag order to row-major                                    (jpeg_dqt.py)
#   jpeg_idct2d  the 2-D IDCT (jpeg_idct2d.py and jpeg_idct.py, the jpeg-idct2d design's)
#   jpeg_output  YCbCr to RGB (4:2:0 chroma upsampled) and the pixel output (jpeg_output.py, the jpeg-output design's)
#
# Flow control: the bit buffer holds back scan bytes when full; a block's decoding starts only when the IDCT can take
# it; the output stage holds back IDCT blocks when its buffers are full. The reused blocks are copied as a team reuses
# its own modules, with their logic unchanged (their headers say how they differ). The top block's arguments are
# jpeg_core's ports (their widths the signals' that __main__ converts it with); signals between the stages are
# declared here and passed positionally. The original's writable Huffman tables (SUPPORT_WRITABLE_DHT) aren't
# implemented: the host uses the standard ones, and DHT segments are accepted and ignored, as there. jpeg_core only
# connects the stages: its core is stitching.
import sys

from myhdl import ResetSignal

# BEGIN-COMPONENT
from myhdl import Signal, block, intbv, modbv

from jpeg_dqt import jpeg_dqt
from jpeg_huffman import bit_buffer, jpeg_dht, mcu_proc
from jpeg_idct import word
from jpeg_idct2d import jpeg_idct2d
from jpeg_input import jpeg_input
from jpeg_output import jpeg_output


@block
def jpeg_core(clk_i, rst_i, inport_valid_i, inport_data_i, inport_strb_i, inport_last_i, outport_accept_i,
              inport_accept_o, outport_valid_o, outport_width_o, outport_height_o, outport_pixel_x_o,
              outport_pixel_y_o, outport_pixel_r_o, outport_pixel_g_o, outport_pixel_b_o, idle_o):
    # BEGIN-CORE
    # BEGIN-STITCH
    bit = lambda: Signal(bool(0))
    bits = lambda width: Signal(intbv(0)[width:])
    img_start, img_end, dqt_valid, dqt_last, dht_valid, dht_last, scan_valid, scan_accept, scan_last = (
        bit() for _ in range(9))
    img_width, img_height = bits(16), bits(16)
    img_mode, dqt_table_y, dqt_table_cb, dqt_table_cr = (bits(2) for _ in range(4))
    dqt_data, dht_data, scan_data = bits(8), bits(8), bits(8)
    inp = jpeg_input(clk_i, rst_i, inport_valid_i, inport_data_i, inport_strb_i, inport_last_i, True, True,
                     scan_accept, inport_accept_o, img_start, img_end, img_width, img_height, img_mode, dqt_table_y,
                     dqt_table_cb, dqt_table_cr, dqt_valid, dqt_data, dqt_last, dht_valid, dht_data, dht_last,
                     scan_valid, scan_data, scan_last)

    stream_valid, stream_pop = bit(), bits(6)
    stream = bits(32)
    buf = bit_buffer(clk_i, rst_i, img_start, scan_valid, scan_data, scan_last, stream_pop, scan_accept, stream_valid,
                     stream)

    lookup_req, lookup_valid = bit(), bit()
    lookup_table, lookup_input, lookup_width, lookup_value = bits(2), bits(16), bits(5), bits(8)
    dht = jpeg_dht(clk_i, rst_i, lookup_req, lookup_table, lookup_input, lookup_valid, lookup_width, lookup_value)

    coeff_valid, coeff_eob, blk_space = bit(), bit(), bit()
    coeff_data, coeff_idx, coeff_id = bits(16), bits(6), bits(32)
    mcu = mcu_proc(clk_i, rst_i, img_start, img_end, img_width, img_mode, stream_valid, stream, lookup_valid,
                   lookup_width, lookup_value, blk_space, stream_pop, lookup_req, lookup_table, lookup_input,
                   coeff_valid, coeff_data, coeff_idx, coeff_id, coeff_eob)

    dq_valid, dq_eob, idct_accept = bit(), bit(), bit()
    dq_data = Signal(modbv(0, min=-2**15, max=2**15))  # (Signed: the IDCT sign-extends it.)
    dq_idx, dq_id = bits(6), bits(32)
    dqt = jpeg_dqt(clk_i, rst_i, img_start, dqt_table_y, dqt_table_cb, dqt_table_cr, dqt_valid, dqt_data, dqt_last,
                   coeff_valid, coeff_data, coeff_idx, coeff_id, coeff_eob, idct_accept, blk_space, dq_valid, dq_data,
                   dq_idx, dq_id, dq_eob)

    sample_valid, output_accept = bit(), bit()
    sample_data, sample_idx, sample_id = word(), bits(6), bits(32)
    idct = jpeg_idct2d(clk_i, rst_i, img_start, img_end, dq_valid, dq_data, dq_idx, dq_eob, dq_id, output_accept,
                       idct_accept, sample_valid, sample_data, sample_idx, sample_id)

    out = jpeg_output(clk_i, rst_i, img_start, img_end, img_width, img_height, img_mode, sample_valid, sample_data,
                      sample_idx, sample_id, outport_accept_i, output_accept, outport_valid_o, outport_width_o,
                      outport_height_o, outport_pixel_x_o, outport_pixel_y_o, outport_pixel_r_o, outport_pixel_g_o,
                      outport_pixel_b_o, idle_o)
    return inp, buf, dht, mcu, dqt, idct, out
    # END-STITCH
    # END-CORE
# END-COMPONENT


if __name__ == "__main__":
    bit = lambda: Signal(bool(0))
    bits = lambda width: Signal(intbv(0)[width:])
    jpeg_core(bit(), ResetSignal(0, active=1, isasync=False), bit(), bits(32), bits(4), bit(), bit(), bit(), bit(),
              bits(16), bits(16), bits(16), bits(16), bits(8), bits(8), bits(8), bit()).convert(
        hdl="Verilog", path=sys.argv[1], testbench=False)

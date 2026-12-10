# core_jpeg's jpeg_input (../SPEC.md) in PyMTL3: the component's port attributes are the ports, but every component
# also has the ports clk and reset (synchronous, active high), so adapter.sv renames them. A state machine over the
# byte stream (state constants, @update_ff), with the segment kind in its own register, and the handshake logic in
# @update blocks.
import os
import sys

from pymtl3.passes.backends.verilog import VerilogTranslationPass

# BEGIN-COMPONENT
from pymtl3 import Bits3, Bits8, Component, InPort, OutPort, Wire, concat, update, update_ff, zext

# BEGIN-CORE
SOI, EOI, SOF0, DHT, DQT, SOS = 0xD8, 0xD9, 0xC0, 0xC4, 0xDB, 0xDA  # Marker codes (after 0xFF).
# IDLE: waiting for SOI; MARKERS: between segments; LEN_HI, LEN_LO: a segment's length; BODY: the rest of it; SCAN:
# entropy-coded data, after SOS, until EOI.
IDLE, MARKERS, LEN_HI, LEN_LO, BODY, SCAN = (Bits3(x) for x in range(6))
SEG_SKIP, SEG_DQT, SEG_DHT, SEG_SOF, SEG_SOS = (Bits3(x) for x in range(5))  # Segment kinds.
MONOCHROME, YCBCR_444, YCBCR_420, UNSUPPORTED = range(4)  # img_mode_o.
# END-CORE


class JpegInput(Component):
    def construct(s):
        s.inport_valid_i = InPort()
        s.inport_data_i = InPort(32)
        s.inport_strb_i = InPort(4)
        s.inport_last_i = InPort()
        s.dqt_cfg_accept_i = InPort()
        s.dht_cfg_accept_i = InPort()
        s.data_accept_i = InPort()
        s.inport_accept_o = OutPort()
        s.img_start_o = OutPort()
        s.img_end_o = OutPort()
        s.img_width_o = OutPort(16)
        s.img_height_o = OutPort(16)
        s.img_mode_o = OutPort(2)
        s.img_dqt_table_y_o = OutPort(2)
        s.img_dqt_table_cb_o = OutPort(2)
        s.img_dqt_table_cr_o = OutPort(2)
        s.dqt_cfg_valid_o = OutPort()
        s.dqt_cfg_data_o = OutPort(8)
        s.dqt_cfg_last_o = OutPort()
        s.dht_cfg_valid_o = OutPort()
        s.dht_cfg_data_o = OutPort(8)
        s.dht_cfg_last_o = OutPort()
        s.data_valid_o = OutPort()
        s.data_data_o = OutPort(8)
        s.data_last_o = OutPort()

        # BEGIN-CORE
        # The input word's bytes, one per cycle; a word is accepted with its last byte.
        s.byte_idx = Wire(2)
        s.in_byte = Wire(8)  # The current byte (0 where its strobe is off; not "byte", an SV keyword).
        s.prev = Wire(8)  # The byte taken before (0 after a word with inport_last_i).
        s.marker = Wire()  # The current byte is a marker code.
        s.eoi = Wire()
        s.pad = Wire()  # The stuffed 0 after an 0xFF data byte.
        s.accept = Wire()  # The current byte is taken, if valid.
        s.take = Wire()

        s.state = Wire(3)
        s.kind = Wire(3)
        s.length = Wire(16)  # The segment's bytes left (its length's low byte, less 2; wraps).
        s.idx = Wire(6)  # The byte's index in the segment.

        # The frame header (SOF0), captured by byte index, and cleared by any SOF0 marker.
        s.ncomp = Wire(8)
        s.y_factor = Wire(8)  # Sampling factors (horizontal, vertical).
        s.cb_factor = Wire(8)
        s.cr_factor = Wire(8)
        s.eof = Wire()  # The image has ended (or not started).
        s.scan_valid = Wire()  # data_data_o holds a byte of the scan.

        @update
        def select():
            word = s.inport_data_i >> zext(concat(s.byte_idx, Bits3(0)), 32)
            s.in_byte @= word[0:8] if s.inport_strb_i[s.byte_idx] else Bits8(0)
            s.marker @= s.prev == 0xFF
            s.eoi @= s.marker & (s.in_byte == EOI)
            s.pad @= s.marker & (s.in_byte == 0)

        @update
        def handshake():
            s.accept @= 1
            s.dqt_cfg_valid_o @= 0
            s.dht_cfg_valid_o @= 0
            if (s.state == BODY) & (s.kind == SEG_DQT):
                s.accept @= s.dqt_cfg_accept_i
                s.dqt_cfg_valid_o @= s.inport_valid_i
            elif (s.state == BODY) & (s.kind == SEG_DHT):
                s.accept @= s.dht_cfg_accept_i
                s.dht_cfg_valid_o @= s.inport_valid_i
            elif s.state == SCAN:
                s.accept @= s.data_accept_i | s.pad
            s.take @= s.inport_valid_i & s.accept
            s.inport_accept_o @= s.accept & ((s.byte_idx == 3) | s.inport_last_i)

        @update
        def outputs():
            s.img_end_o @= s.eof | s.eoi
            s.dqt_cfg_last_o @= s.inport_last_i | (s.length == 1)
            s.dht_cfg_last_o @= s.inport_last_i | (s.length == 1)
            # Each scan byte is output with the next, so EOI can mark the last.
            s.data_valid_o @= s.scan_valid & s.inport_valid_i & ~s.eoi
            s.data_last_o @= s.scan_valid & s.inport_valid_i & s.eoi

        @update_ff
        def parse():
            if s.reset:
                s.byte_idx <<= 0
                s.prev <<= 0
                s.state <<= IDLE
            else:
                if s.take:
                    if s.inport_last_i:
                        s.byte_idx <<= 0
                        s.prev <<= 0
                    else:
                        s.byte_idx <<= s.byte_idx + 1
                        s.prev <<= s.in_byte
                if s.state == IDLE:
                    if s.marker & (s.in_byte == SOI):
                        s.state <<= MARKERS
                elif s.state == MARKERS:
                    if s.eoi:
                        s.state <<= IDLE
                    elif s.marker & (s.in_byte == DQT):
                        s.state <<= LEN_HI
                        s.kind <<= SEG_DQT
                    elif s.marker & (s.in_byte == DHT):
                        s.state <<= LEN_HI
                        s.kind <<= SEG_DHT
                    elif s.marker & (s.in_byte == SOF0):
                        s.state <<= LEN_HI
                        s.kind <<= SEG_SOF
                    elif s.marker & (s.in_byte == SOS):
                        s.state <<= LEN_HI
                        s.kind <<= SEG_SOS
                    # Unsupported: SOF2, DRI, COM, RSTn, APPn.
                    elif s.marker & ((s.in_byte == 0xC2) | (s.in_byte == 0xDD) | (s.in_byte == 0xFE) |
                                     (s.in_byte[3:8] == 0b11010) | (s.in_byte[4:8] == 0xE)):
                        s.state <<= LEN_HI
                        s.kind <<= SEG_SKIP
                elif s.state == LEN_HI:
                    if s.inport_valid_i:
                        s.state <<= LEN_LO
                elif s.state == LEN_LO:
                    if s.inport_valid_i:
                        s.state <<= BODY
                        s.length <<= zext(s.in_byte, 16) - 2
                        s.idx <<= 0
                elif s.state == BODY:
                    if s.take:
                        s.length <<= s.length - 1
                        s.idx <<= s.idx + 1
                        if (s.length <= 1) & (s.kind == SEG_SOS):
                            s.state <<= SCAN
                        elif s.length <= 1:
                            s.state <<= MARKERS
                elif s.state == SCAN:
                    if s.eoi:
                        s.state <<= IDLE
                if s.take & s.inport_last_i:  # The end of the stream.
                    s.state <<= IDLE

        @update_ff
        def header():
            if s.reset | s.marker & (s.in_byte == SOF0):  # (Anywhere.)
                s.img_height_o <<= 0
                s.img_width_o <<= 0
                s.ncomp <<= 0
                s.y_factor <<= 0
                s.cb_factor <<= 0
                s.cr_factor <<= 0
                s.img_dqt_table_y_o <<= 0
                s.img_dqt_table_cb_o <<= 0
                s.img_dqt_table_cr_o <<= 0
                s.img_mode_o <<= UNSUPPORTED
            elif (s.state == BODY) & (s.kind == SEG_SOF):
                # Each byte, ignoring strobes and valid, as the original.
                if s.idx == 1:
                    s.img_height_o <<= concat(s.in_byte, Bits8(0))
                elif s.idx == 2:
                    s.img_height_o <<= concat(s.img_height_o[8:16], s.in_byte)
                elif s.idx == 3:
                    s.img_width_o <<= concat(s.in_byte, Bits8(0))
                elif s.idx == 4:
                    s.img_width_o <<= concat(s.img_width_o[8:16], s.in_byte)
                elif s.idx == 5:
                    s.ncomp <<= s.in_byte
                # Each component's ID, sampling factors and table.
                elif s.idx == 7:
                    s.y_factor <<= s.in_byte
                elif s.idx == 8:
                    s.img_dqt_table_y_o <<= s.in_byte[0:2]
                elif s.idx == 10:
                    s.cb_factor <<= s.in_byte
                elif s.idx == 11:
                    s.img_dqt_table_cb_o <<= s.in_byte[0:2]
                elif s.idx == 13:
                    s.cr_factor <<= s.in_byte
                elif s.idx == 14:
                    s.img_dqt_table_cr_o <<= s.in_byte[0:2]
                # The end of the segment (and not of the stream).
                if s.take & (s.length <= 1) & ~s.inport_last_i:
                    if s.ncomp == 1:
                        s.img_mode_o <<= MONOCHROME
                    elif (s.ncomp == 3) & (s.cb_factor == 0x11) & (s.cr_factor == 0x11):
                        if s.y_factor == 0x11:
                            s.img_mode_o <<= YCBCR_444
                        elif s.y_factor == 0x22:
                            s.img_mode_o <<= YCBCR_420

        @update_ff
        def image():
            if s.reset:
                s.img_start_o <<= 0
                s.eof <<= 1
                s.scan_valid <<= 0
            else:
                if (s.state == IDLE) & s.marker & (s.in_byte == SOI):
                    s.img_start_o <<= 1
                    s.eof <<= 0
                elif s.marker & (s.in_byte == SOS):
                    s.img_start_o <<= 0
                elif s.eoi:
                    s.eof <<= 1
                if s.inport_valid_i & s.data_accept_i:
                    s.scan_valid <<= (s.state == SCAN) & ~s.pad & ~s.eoi
                    s.data_data_o <<= s.in_byte
                elif s.state != SCAN:
                    s.scan_valid <<= 0
        # END-CORE

        s.dqt_cfg_data_o //= s.in_byte
        s.dht_cfg_data_o //= s.in_byte
# END-COMPONENT


if __name__ == "__main__":
    os.chdir(sys.argv[1])  # The translation pass writes to the working directory (JpegInput_noparam__pickled.v).
    top = JpegInput()
    top.set_metadata(VerilogTranslationPass.enable, True)
    top.elaborate()
    top.apply(VerilogTranslationPass())

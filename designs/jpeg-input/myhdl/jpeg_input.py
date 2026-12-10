# core_jpeg's jpeg_input (../SPEC.md) in MyHDL: the top-level block's arguments are the ports, their widths are those
# of the signals it's converted with, and a port's direction is inferred (an output must be driven). A state machine
# over the byte stream (enum states, @always_seq), with the segment kind in its own register, and the handshake
# logic in @always_comb blocks.
import sys

from myhdl import ResetSignal

# BEGIN-COMPONENT
from myhdl import Signal, always_comb, always_seq, block, concat, enum, intbv, modbv

# BEGIN-CORE
SOI, EOI, SOF0, DHT, DQT, SOS = 0xD8, 0xD9, 0xC0, 0xC4, 0xDB, 0xDA  # Marker codes (after 0xFF).
MONOCHROME, YCBCR_444, YCBCR_420, UNSUPPORTED = range(4)  # img_mode_o.
# IDLE: waiting for SOI; MARKERS: between segments; LEN_HI, LEN_LO: a segment's length; BODY: the rest of it; SCAN:
# entropy-coded data, after SOS, until EOI.
State = enum('IDLE', 'MARKERS', 'LEN_HI', 'LEN_LO', 'BODY', 'SCAN')
Segment = enum('SKIP', 'DQT', 'DHT', 'SOF', 'SOS')
# END-CORE


@block
def jpeg_input(clk_i, rst_i, inport_valid_i, inport_data_i, inport_strb_i, inport_last_i, dqt_cfg_accept_i,
               dht_cfg_accept_i, data_accept_i, inport_accept_o, img_start_o, img_end_o, img_width_o, img_height_o,
               img_mode_o, img_dqt_table_y_o, img_dqt_table_cb_o, img_dqt_table_cr_o, dqt_cfg_valid_o, dqt_cfg_data_o,
               dqt_cfg_last_o, dht_cfg_valid_o, dht_cfg_data_o, dht_cfg_last_o, data_valid_o, data_data_o,
               data_last_o):
    # BEGIN-CORE
    # The input word's bytes, one per cycle; a word is accepted with its last byte.
    byte_idx = Signal(modbv(0)[2:])
    in_byte = Signal(intbv(0)[8:])  # The current byte (0 where its strobe is off; not "byte", an SV keyword).
    prev = Signal(intbv(0)[8:])  # The byte taken before (0 after a word with inport_last_i).
    marker, eoi, pad = Signal(bool(0)), Signal(bool(0)), Signal(bool(0))  # (pad: the stuffed 0 after an 0xFF.)
    accept = Signal(bool(0))  # The current byte is taken, if valid.

    state = Signal(State.IDLE)
    kind = Signal(Segment.SKIP)
    length = Signal(modbv(0)[16:])  # The segment's bytes left (its length's low byte, less 2; wraps).
    idx = Signal(modbv(0)[6:])  # The byte's index in the segment.

    # The frame header (SOF0), captured by byte index, and cleared by any SOF0 marker.
    mode = Signal(intbv(UNSUPPORTED)[2:])
    ncomp, y_factor, cb_factor, cr_factor = (Signal(intbv(0)[8:]) for _ in range(4))
    eof = Signal(bool(1))  # The image has ended (or not started).
    scan_valid = Signal(bool(0))  # data_data_o holds a byte of the scan.

    @always_comb
    def select():
        in_byte.next = 0
        if inport_strb_i[byte_idx]:
            in_byte.next = (inport_data_i >> (8 * byte_idx)) & 0xFF

    @always_comb
    def markers():
        marker.next = prev == 0xFF
        eoi.next = prev == 0xFF and in_byte == EOI
        pad.next = prev == 0xFF and in_byte == 0

    @always_comb
    def handshake():
        accept.next = 1
        dqt_cfg_valid_o.next = 0
        dht_cfg_valid_o.next = 0
        if state == State.BODY and kind == Segment.DQT:
            accept.next = dqt_cfg_accept_i
            dqt_cfg_valid_o.next = inport_valid_i
        elif state == State.BODY and kind == Segment.DHT:
            accept.next = dht_cfg_accept_i
            dht_cfg_valid_o.next = inport_valid_i
        elif state == State.SCAN:
            accept.next = data_accept_i or pad

    @always_comb
    def outputs():
        inport_accept_o.next = accept and (byte_idx == 3 or inport_last_i)
        img_end_o.next = eof or eoi
        dqt_cfg_last_o.next = inport_last_i or length == 1
        dht_cfg_last_o.next = inport_last_i or length == 1
        # Each scan byte is output with the next, so EOI can mark the last.
        data_valid_o.next = scan_valid and inport_valid_i and not eoi
        data_last_o.next = scan_valid and inport_valid_i and eoi

    @always_seq(clk_i.posedge, reset=rst_i)
    def parse():
        if inport_valid_i and accept:
            if inport_last_i:
                byte_idx.next = 0
                prev.next = 0
            else:
                byte_idx.next = byte_idx + 1
                prev.next = in_byte
        if state == State.IDLE:
            if marker and in_byte == SOI:
                state.next = State.MARKERS
        elif state == State.MARKERS:
            if eoi:
                state.next = State.IDLE
            elif marker and in_byte == DQT:
                state.next = State.LEN_HI
                kind.next = Segment.DQT
            elif marker and in_byte == DHT:
                state.next = State.LEN_HI
                kind.next = Segment.DHT
            elif marker and in_byte == SOF0:
                state.next = State.LEN_HI
                kind.next = Segment.SOF
            elif marker and in_byte == SOS:
                state.next = State.LEN_HI
                kind.next = Segment.SOS
            # Unsupported: SOF2, DRI, COM, RSTn, APPn.
            elif marker and (in_byte == 0xC2 or in_byte == 0xDD or in_byte == 0xFE or in_byte[8:3] == 0x1A or
                             in_byte[8:4] == 0xE):
                state.next = State.LEN_HI
                kind.next = Segment.SKIP
        elif state == State.LEN_HI:
            if inport_valid_i:
                state.next = State.LEN_LO
        elif state == State.LEN_LO:
            if inport_valid_i:
                state.next = State.BODY
                length.next = in_byte - 2
                idx.next = 0
        elif state == State.BODY:
            if inport_valid_i and accept:
                length.next = length - 1
                idx.next = idx + 1
                if length <= 1 and kind == Segment.SOS:
                    state.next = State.SCAN
                elif length <= 1:
                    state.next = State.MARKERS
        elif state == State.SCAN:
            if eoi:
                state.next = State.IDLE
        if inport_valid_i and accept and inport_last_i:  # The end of the stream.
            state.next = State.IDLE

    @always_seq(clk_i.posedge, reset=rst_i)
    def header():
        if marker and in_byte == SOF0:  # (Anywhere.)
            img_height_o.next = 0
            img_width_o.next = 0
            ncomp.next = 0
            y_factor.next = 0
            cb_factor.next = 0
            cr_factor.next = 0
            img_dqt_table_y_o.next = 0
            img_dqt_table_cb_o.next = 0
            img_dqt_table_cr_o.next = 0
            mode.next = UNSUPPORTED
        elif state == State.BODY and kind == Segment.SOF:
            # Each byte, ignoring strobes and valid, as the original.
            if idx == 1:
                img_height_o.next = concat(in_byte, intbv(0)[8:])
            elif idx == 2:
                img_height_o.next[8:] = in_byte
            elif idx == 3:
                img_width_o.next = concat(in_byte, intbv(0)[8:])
            elif idx == 4:
                img_width_o.next[8:] = in_byte
            elif idx == 5:
                ncomp.next = in_byte
            # Each component's ID, sampling factors (horizontal, vertical) and table.
            elif idx == 7:
                y_factor.next = in_byte
            elif idx == 8:
                img_dqt_table_y_o.next = in_byte[2:]
            elif idx == 10:
                cb_factor.next = in_byte
            elif idx == 11:
                img_dqt_table_cb_o.next = in_byte[2:]
            elif idx == 13:
                cr_factor.next = in_byte
            elif idx == 14:
                img_dqt_table_cr_o.next = in_byte[2:]
            # The end of the segment (and not of the stream).
            if inport_valid_i and length <= 1 and not inport_last_i:
                if ncomp == 1:
                    mode.next = MONOCHROME
                elif ncomp == 3 and cb_factor == 0x11 and cr_factor == 0x11:
                    if y_factor == 0x11:
                        mode.next = YCBCR_444
                    elif y_factor == 0x22:
                        mode.next = YCBCR_420

    @always_seq(clk_i.posedge, reset=rst_i)
    def image():
        if state == State.IDLE and marker and in_byte == SOI:
            img_start_o.next = 1
            eof.next = 0
        elif marker and in_byte == SOS:
            img_start_o.next = 0
        elif eoi:
            eof.next = 1
        if inport_valid_i and data_accept_i:
            scan_valid.next = state == State.SCAN and not pad and not eoi
            data_data_o.next = in_byte
        elif state != State.SCAN:
            scan_valid.next = 0
    # END-CORE

    @always_comb
    def wiring():
        img_mode_o.next = mode
        dqt_cfg_data_o.next = in_byte
        dht_cfg_data_o.next = in_byte

    return select, markers, handshake, outputs, parse, header, image, wiring
# END-COMPONENT

if __name__ == "__main__":
    bit = lambda: Signal(bool(0))
    bits = lambda width: Signal(intbv(0)[width:])
    jpeg_input(bit(), ResetSignal(0, active=1, isasync=False), bit(), bits(32), bits(4), bit(), bit(), bit(), bit(),
               bit(), bit(), bit(), bits(16), bits(16), bits(2), bits(2), bits(2), bits(2), bit(), bits(8), bit(),
               bit(), bits(8), bit(), bit(), bits(8), bit()).convert(hdl="Verilog", path=sys.argv[1], testbench=False)

# core_jpeg's jpeg_input (../SPEC.md) in Amaranth: the component's signature gives the ports, and the sync domain is
# clocked and reset from clk_i and rst_i. A state machine over the byte stream (an enum state and m.Switch, so a
# word with inport_last_i can end the stream from any state), with the segment kind in its own register.
import sys

from amaranth import ClockDomain, ClockSignal, ResetSignal
from amaranth.back import verilog

# BEGIN-COMPONENT (Without the clock and reset, which the component would take from the default sync domain.)
from amaranth import Module, Mux, Signal
from amaranth.lib import enum, wiring
from amaranth.lib.wiring import In, Out

# BEGIN-CORE
SOI, EOI, SOF0, DHT, DQT, SOS = 0xD8, 0xD9, 0xC0, 0xC4, 0xDB, 0xDA  # Marker codes (after 0xFF).


class State(enum.Enum):
    IDLE = 0  # Waiting for SOI.
    MARKERS = 1  # Between segments.
    LEN_HI = 2  # A segment's length.
    LEN_LO = 3
    BODY = 4  # The rest of a segment.
    SCAN = 5  # Entropy-coded data, after SOS, until EOI.


class Segment(enum.Enum):
    SKIP = 0
    DQT = 1
    DHT = 2
    SOF = 3
    SOS = 4


# Each segment's markers (SKIP: SOF2, DRI, COM, RSTn and APPn, unsupported).
MARKERS = {Segment.DQT: [DQT], Segment.DHT: [DHT], Segment.SOF: [SOF0], Segment.SOS: [SOS],
           Segment.SKIP: [0xC2, 0xDD, 0xFE, "11010---", "1110----"]}


class Mode(enum.Enum, shape=2):
    MONOCHROME = 0
    YCBCR_444 = 1
    YCBCR_420 = 2
    UNSUPPORTED = 3
# END-CORE


class JpegInput(wiring.Component):
    # END-COMPONENT
    clk_i: In(1)
    rst_i: In(1)
    # BEGIN-COMPONENT
    inport_valid_i: In(1)
    inport_data_i: In(32)
    inport_strb_i: In(4)
    inport_last_i: In(1)
    dqt_cfg_accept_i: In(1)
    dht_cfg_accept_i: In(1)
    data_accept_i: In(1)
    inport_accept_o: Out(1)
    img_start_o: Out(1)
    img_end_o: Out(1)
    img_width_o: Out(16)
    img_height_o: Out(16)
    img_mode_o: Out(2)
    img_dqt_table_y_o: Out(2)
    img_dqt_table_cb_o: Out(2)
    img_dqt_table_cr_o: Out(2)
    dqt_cfg_valid_o: Out(1)
    dqt_cfg_data_o: Out(8)
    dqt_cfg_last_o: Out(1)
    dht_cfg_valid_o: Out(1)
    dht_cfg_data_o: Out(8)
    dht_cfg_last_o: Out(1)
    data_valid_o: Out(1)
    data_data_o: Out(8)
    data_last_o: Out(1)

    def elaborate(self, platform):
        m = Module()
        # END-COMPONENT
        m.domains.sync = ClockDomain()
        m.d.comb += [ClockSignal().eq(self.clk_i), ResetSignal().eq(self.rst_i)]
        # BEGIN-COMPONENT
        # BEGIN-CORE
        valid, last = self.inport_valid_i, self.inport_last_i
        # The input word's bytes, one per cycle; a word is accepted with its last byte.
        byte_idx = Signal(2)
        byte = Signal(8)  # The current byte (0 where its strobe is off).
        m.d.comb += byte.eq(Mux(self.inport_strb_i.bit_select(byte_idx, 1),
                                self.inport_data_i.word_select(byte_idx, 8), 0))
        accept = Signal()  # The current byte is taken, if valid.
        take = valid & accept
        prev = Signal(8)  # The byte taken before (0 after a word with inport_last_i).
        with m.If(take):
            m.d.sync += [byte_idx.eq(Mux(last, 0, byte_idx + 1)), prev.eq(Mux(last, 0, byte))]
        m.d.comb += self.inport_accept_o.eq(accept & ((byte_idx == 3) | last))
        marker = prev == 0xFF  # The current byte is a marker code.
        eoi = marker & (byte == EOI)
        pad = marker & (byte == 0x00)  # The stuffed 0 after an 0xFF data byte.

        # The frame header (SOF0), captured by byte index, and cleared by any SOF0 marker.
        mode = Signal(Mode, init=Mode.UNSUPPORTED)
        ncomp = Signal(8)
        factors = [Signal(8, name=f"{c}_factor") for c in ("y", "cb", "cr")]  # Sampling factors (horizontal, vertical).
        tables = [self.img_dqt_table_y_o, self.img_dqt_table_cb_o, self.img_dqt_table_cr_o]
        header = [self.img_height_o, self.img_width_o, ncomp, *factors, *tables]
        eof = Signal(init=1)  # The image has ended (or not started).

        state = Signal(State)
        kind = Signal(Segment)
        length = Signal(16)  # The segment's bytes left (its length's low byte, less 2; wraps).
        idx = Signal(6)  # The byte's index in the segment.
        m.d.comb += accept.eq(1)
        with m.Switch(state):
            with m.Case(State.IDLE):
                with m.If(marker & (byte == SOI)):
                    m.d.sync += [state.eq(State.MARKERS), self.img_start_o.eq(1), eof.eq(0)]
            with m.Case(State.MARKERS):
                with m.If(eoi):
                    m.d.sync += state.eq(State.IDLE)
                with m.Elif(marker):
                    with m.Switch(byte):
                        for segment, codes in MARKERS.items():
                            with m.Case(*codes):
                                m.d.sync += [state.eq(State.LEN_HI), kind.eq(segment)]
            with m.Case(State.LEN_HI):
                with m.If(valid):
                    m.d.sync += state.eq(State.LEN_LO)
            with m.Case(State.LEN_LO):
                with m.If(valid):
                    m.d.sync += [state.eq(State.BODY), length.eq(byte - 2), idx.eq(0)]
            with m.Case(State.BODY):
                end = take & (length <= 1)
                with m.If(take):
                    m.d.sync += [length.eq(length - 1), idx.eq(idx + 1)]
                with m.If(end):
                    m.d.sync += state.eq(Mux(kind == Segment.SOS, State.SCAN, State.MARKERS))
                with m.Switch(kind):
                    with m.Case(Segment.DQT):
                        m.d.comb += [accept.eq(self.dqt_cfg_accept_i), self.dqt_cfg_valid_o.eq(valid)]
                    with m.Case(Segment.DHT):
                        m.d.comb += [accept.eq(self.dht_cfg_accept_i), self.dht_cfg_valid_o.eq(valid)]
                    with m.Case(Segment.SOF):
                        with m.Switch(idx):  # (Each byte, ignoring strobes and valid, as the original.)
                            with m.Case(1):
                                m.d.sync += self.img_height_o.eq(byte << 8)
                            with m.Case(2):
                                m.d.sync += self.img_height_o[:8].eq(byte)
                            with m.Case(3):
                                m.d.sync += self.img_width_o.eq(byte << 8)
                            with m.Case(4):
                                m.d.sync += self.img_width_o[:8].eq(byte)
                            with m.Case(5):
                                m.d.sync += ncomp.eq(byte)
                            for i in range(3):  # Each component's ID, sampling factors and table.
                                with m.Case(7 + 3 * i):
                                    m.d.sync += factors[i].eq(byte)
                                with m.Case(8 + 3 * i):
                                    m.d.sync += tables[i].eq(byte)
                        with m.If(end & ~last):
                            with m.If(ncomp == 1):
                                m.d.sync += mode.eq(Mode.MONOCHROME)
                            with m.Elif((ncomp == 3) & (factors[1] == 0x11) & (factors[2] == 0x11)):
                                with m.If(factors[0] == 0x11):
                                    m.d.sync += mode.eq(Mode.YCBCR_444)
                                with m.Elif(factors[0] == 0x22):
                                    m.d.sync += mode.eq(Mode.YCBCR_420)
            with m.Case(State.SCAN):
                m.d.comb += accept.eq(self.data_accept_i | pad)
                with m.If(eoi):
                    m.d.sync += state.eq(State.IDLE)
        with m.If(take & last):  # The end of the stream.
            m.d.sync += state.eq(State.IDLE)
        with m.If(marker & (byte == SOF0)):  # (Anywhere.)
            m.d.sync += [*(reg.eq(0) for reg in header), mode.eq(Mode.UNSUPPORTED)]

        # Image start and end.
        with m.If(marker & (byte == SOS)):
            m.d.sync += self.img_start_o.eq(0)
        with m.If(eoi):
            m.d.sync += eof.eq(1)
        m.d.comb += self.img_end_o.eq(eof | eoi)

        # The tables' streams, and the scan's: each scan byte is output with the next, so EOI can mark the last.
        table_last = last | (length == 1)
        m.d.comb += [self.dqt_cfg_last_o.eq(table_last), self.dht_cfg_last_o.eq(table_last)]
        scan_valid = Signal()
        with m.If(valid & self.data_accept_i):
            m.d.sync += [scan_valid.eq((state == State.SCAN) & ~pad & ~eoi), self.data_data_o.eq(byte)]
        with m.Elif(state != State.SCAN):
            m.d.sync += scan_valid.eq(0)
        m.d.comb += [self.data_valid_o.eq(scan_valid & valid & ~eoi), self.data_last_o.eq(scan_valid & valid & eoi)]
        # END-CORE
        m.d.comb += [self.img_mode_o.eq(mode), self.dqt_cfg_data_o.eq(byte), self.dht_cfg_data_o.eq(byte)]
        return m
# END-COMPONENT


if __name__ == "__main__":
    with open(f"{sys.argv[1]}/jpeg_input.v", "w") as f:
        f.write(verilog.convert(JpegInput(), name="jpeg_input"))

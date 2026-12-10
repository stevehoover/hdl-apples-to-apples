# The UART (../SPEC.md) in Amaranth: a frame FSM per direction (m.FSM) around the standard library's SyncFIFO, in a
# component with a configuration struct and streams, wrapped as uart_dut, whose sync domain is clocked and reset from
# its clk and reset ports.
import sys

from amaranth import ClockDomain, ClockSignal, ResetSignal
from amaranth.back import verilog

# BEGIN-COMPONENT
from amaranth import Cat, Module, Mux, Signal
from amaranth.lib import data, enum, stream, wiring
from amaranth.lib.fifo import SyncFIFO
from amaranth.lib.wiring import In, Out


# BEGIN-CORE
class Parity(enum.Enum, shape=2):
    NONE = 0
    EVEN = 1
    ODD = 2


class Config(data.Struct):
    divisor: 16
    data_bits: 4  # 5-9.
    parity: Parity
    stop_bits: 1  # 0: one, 1: two.


class RxFrame(data.Struct):
    data: 9
    parity_error: 1
    framing_error: 1
# END-CORE


class UART(wiring.Component):
    cfg: In(Config)  # Constant outside reset.
    tx: In(stream.Signature(9))
    txd: Out(1, init=1)
    rxd: In(1)
    rx: Out(stream.Signature(RxFrame))
    rx_overrun: Out(1)

    def elaborate(self, platform):
        m = Module()
        cfg = self.cfg
        # BEGIN-CORE
        # Baud ticks: one every divisor cycles; each bit lasts 16 ticks.
        presc = Signal(16)
        tick = Signal()
        m.d.comb += tick.eq(presc == cfg.divisor - 1)
        m.d.sync += presc.eq(Mux(tick, 0, presc + 1))
        odd = cfg.parity == Parity.ODD

        # Transmitter: the FIFO, and a frame FSM that moves on at the tick ending each bit.
        m.submodules.tx_fifo = tx_fifo = SyncFIFO(width=9, depth=8)
        # END-CORE
        m.d.comb += [tx_fifo.w_en.eq(self.tx.valid), tx_fifo.w_data.eq(self.tx.payload),
                     self.tx.ready.eq(tx_fifo.w_rdy)]
        # BEGIN-CORE
        tx_tick = Signal(4)  # Ticks into the current bit (0 in IDLE).
        tx_shift = Signal(9, reset_less=True)  # The data bits still to send, from bit 0.
        tx_count = Signal(4, reset_less=True)  # Data bits started.
        tx_parity = Signal(reset_less=True)  # The parity bit, over the data bits started.
        bit_end = tick & (tx_tick == 15)

        def send(bit, state):
            m.d.sync += self.txd.eq(bit)
            m.next = state

        def send_data_bit():
            m.d.sync += [tx_shift.eq(tx_shift >> 1), tx_count.eq(tx_count + 1), tx_parity.eq(tx_parity ^ tx_shift[0])]
            send(tx_shift[0], "DATA")

        def start_frame():  # (The FIFO isn't empty.)
            m.d.comb += tx_fifo.r_en.eq(1)
            m.d.sync += [tx_shift.eq(tx_fifo.r_data), tx_count.eq(0), tx_parity.eq(odd)]
            send(0, "START")

        def end_frame():  # Back to back, or idle (txd is already 1).
            with m.If(tx_fifo.r_rdy):
                start_frame()
            with m.Else():
                m.next = "IDLE"

        with m.FSM(name="tx") as tx_fsm:
            with m.State("IDLE"):
                with m.If(tick & tx_fifo.r_rdy):
                    start_frame()
            with m.State("START"):
                with m.If(bit_end):
                    send_data_bit()
            with m.State("DATA"):
                with m.If(bit_end):
                    with m.If(tx_count != cfg.data_bits):
                        send_data_bit()
                    with m.Elif(cfg.parity != Parity.NONE):
                        send(tx_parity, "PARITY")
                    with m.Else():
                        send(1, "STOP")
            with m.State("PARITY"):
                with m.If(bit_end):
                    send(1, "STOP")
            with m.State("STOP"):
                with m.If(bit_end):
                    with m.If(cfg.stop_bits):
                        m.next = "STOP2"
                    with m.Else():
                        end_frame()
            with m.State("STOP2"):
                with m.If(bit_end):
                    end_frame()
        with m.If(tick & ~tx_fsm.ongoing("IDLE")):
            m.d.sync += tx_tick.eq(tx_tick + 1)

        # Receiver: a synchronizer, and a frame FSM that takes each bit as the majority of its samples 7-9 (of 16, one
        # per tick), deciding at sample 9.
        rxd_sync = Signal(2, init=0b11)
        m.d.sync += rxd_sync.eq(Cat(self.rxd, rxd_sync[0]))
        line = rxd_sync[1]
        sample = Signal(4, reset_less=True)  # The sample number of the next tick.
        history = Signal(2, reset_less=True)  # The line at samples 7 and 8.
        bit = Signal()
        m.d.comb += bit.eq((history[0] & history[1]) | (line & (history[0] | history[1])))
        decide = tick & (sample == 9)
        rx_count = Signal(4, reset_less=True)  # Data bits received.
        frame = Signal(RxFrame, reset_less=True)  # Its data and parity_error (its framing_error is decided at the end).

        m.submodules.rx_fifo = rx_fifo = SyncFIFO(width=RxFrame.as_shape().size, depth=8)
        m.d.sync += self.rx_overrun.eq(0)
        with m.FSM(name="rx") as rx_fsm:
            with m.State("IDLE"):
                with m.If(tick & ~line):
                    m.d.sync += [sample.eq(1), frame.eq(0), rx_count.eq(0)]
                    m.next = "START"
            with m.State("START"):
                with m.If(decide):
                    with m.If(bit):  # A glitch, not a start bit.
                        m.next = "IDLE"
                    with m.Else():
                        m.next = "DATA"
            with m.State("DATA"):
                with m.If(decide):
                    # (Word-wide, for one enable: bit_select(rx_count, 1).eq(bit) gives each bit its own.)
                    m.d.sync += [frame.data.eq(frame.data | (bit << rx_count)), rx_count.eq(rx_count + 1)]
                    with m.If(rx_count == cfg.data_bits - 1):
                        with m.If(cfg.parity != Parity.NONE):
                            m.next = "PARITY"
                        with m.Else():
                            m.next = "STOP"
            with m.State("PARITY"):
                with m.If(decide):
                    m.d.sync += frame.parity_error.eq(bit ^ frame.data.xor() ^ odd)
                    m.next = "STOP"
            with m.State("STOP"):  # The first stop bit completes the frame.
                with m.If(decide):
                    m.d.comb += [rx_fifo.w_en.eq(1), rx_fifo.w_data.eq(Cat(frame.data, frame.parity_error, ~bit))]
                    m.d.sync += self.rx_overrun.eq(~rx_fifo.w_rdy)
                    m.next = "IDLE"
        with m.If(tick & ~rx_fsm.ongoing("IDLE")):
            m.d.sync += sample.eq(sample + 1)
            with m.If((sample == 7) | (sample == 8)):
                m.d.sync += history.eq(Cat(line, history[0]))
        # END-CORE
        m.d.comb += [self.rx.valid.eq(rx_fifo.r_rdy), self.rx.payload.eq(rx_fifo.r_data),
                     rx_fifo.r_en.eq(self.rx.ready)]
        return m
# END-COMPONENT


class UartDut(wiring.Component):
    """The UART with the testbench's flat ports."""
    clk: In(1)
    reset: In(1)
    divisor: In(16)
    data_bits: In(4)
    parity: In(2)
    stop_bits: In(1)
    tx_valid: In(1)
    tx_data: In(9)
    tx_ready: Out(1)
    txd: Out(1)
    rxd: In(1)
    rx_valid: Out(1)
    rx_data: Out(9)
    rx_parity_error: Out(1)
    rx_framing_error: Out(1)
    rx_ready: In(1)
    rx_overrun: Out(1)

    def elaborate(self, platform):
        m = Module()
        m.domains.sync = ClockDomain()
        m.d.comb += [ClockSignal().eq(self.clk), ResetSignal().eq(self.reset)]
        m.submodules.uart = uart = UART()
        m.d.comb += [
            uart.cfg.divisor.eq(self.divisor), uart.cfg.data_bits.eq(self.data_bits), uart.cfg.parity.eq(self.parity),
            uart.cfg.stop_bits.eq(self.stop_bits),
            uart.tx.valid.eq(self.tx_valid), uart.tx.payload.eq(self.tx_data), self.tx_ready.eq(uart.tx.ready),
            self.txd.eq(uart.txd), uart.rxd.eq(self.rxd),
            self.rx_valid.eq(uart.rx.valid), self.rx_data.eq(uart.rx.payload.data),
            self.rx_parity_error.eq(uart.rx.payload.parity_error),
            self.rx_framing_error.eq(uart.rx.payload.framing_error), uart.rx.ready.eq(self.rx_ready),
            self.rx_overrun.eq(uart.rx_overrun),
        ]
        return m


if __name__ == "__main__":
    with open(f"{sys.argv[1]}/uart.v", "w") as f:
        f.write(verilog.convert(UartDut(), name="uart_dut"))

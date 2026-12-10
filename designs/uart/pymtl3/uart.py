# The UART (../SPEC.md) in PyMTL3: a frame FSM per direction (state constants, @update_ff) around the stdlib's
# NormalQueueRTL, in a component with a configuration bitstruct and stream interfaces, wrapped as uart_dut, a component
# with the testbench's flat ports (PyMTL3's implicit clk and reset have the spec's names).
import os
import sys

from pymtl3.passes.backends.verilog import VerilogTranslationPass

# BEGIN-COMPONENT
from pymtl3 import (Bits1, Bits2, Bits3, Bits4, Bits9, Bits16, Component, InPort, OutPort, Wire, bitstruct, concat,
                    update, update_ff)
from pymtl3.stdlib.stream import NormalQueueRTL
from pymtl3.stdlib.stream.ifcs import RecvIfcRTL, SendIfcRTL

# BEGIN-CORE
NONE, EVEN, ODD = (Bits2(x) for x in range(3))  # Parity.
IDLE, START, DATA, PARITY, STOP, STOP2 = (Bits3(x) for x in range(6))  # Frame FSM states.


@bitstruct
class Config:
    divisor: Bits16
    data_bits: Bits4  # 5-9.
    parity: Bits2
    stop_bits: Bits1  # 0: one, 1: two.


@bitstruct
class RxFrame:
    data: Bits9
    parity_error: Bits1
    framing_error: Bits1
# END-CORE


class Uart(Component):
    def construct(s):
        s.cfg = InPort(Config)  # Constant outside reset.
        s.tx = RecvIfcRTL(Bits9)
        s.txd = OutPort()
        s.rxd = InPort()
        s.rx = SendIfcRTL(RxFrame)
        s.rx_overrun = OutPort()

        # BEGIN-CORE
        # Baud ticks: one every divisor cycles; each bit lasts 16 ticks.
        s.presc = Wire(Bits16)
        s.tick = Wire()

        @update
        def baud():
            s.tick @= s.presc == s.cfg.divisor - 1

        @update_ff
        def prescale():
            if s.reset | s.tick:
                s.presc <<= 0
            else:
                s.presc <<= s.presc + 1

        # Transmitter: the queue, and a frame FSM that moves on at the tick ending each bit.
        s.tx_q = NormalQueueRTL(Bits9, 8)
        # END-CORE
        s.tx_q.recv //= s.tx
        # BEGIN-CORE
        s.tx_state = Wire(Bits3)
        s.tx_tick = Wire(Bits4)  # Ticks into the current bit.
        s.tx_shift = Wire(Bits9)  # The data bits still to send, from bit 0.
        s.tx_count = Wire(Bits4)  # Data bits started.
        s.tx_parity = Wire()  # The parity bit, over the data bits started.

        @update
        def tx_control():
            # Take the next entry when idle, or back to back at the end of the last stop bit.
            s.tx_q.send.rdy @= s.tick & s.tx_q.send.val & (
                (s.tx_state == IDLE) |
                (s.tx_tick == 15) & ((s.tx_state == STOP2) | (s.tx_state == STOP) & ~s.cfg.stop_bits))

        @update_ff
        def transmit():
            if s.reset:
                s.tx_state <<= IDLE
                s.txd <<= 1
            elif s.tx_q.send.rdy:
                s.tx_state <<= START
                s.txd <<= 0
                s.tx_tick <<= 0
                s.tx_shift <<= s.tx_q.send.msg
                s.tx_count <<= 0
                s.tx_parity <<= s.cfg.parity == ODD
            elif s.tick & (s.tx_state != IDLE):
                s.tx_tick <<= s.tx_tick + 1
                if s.tx_tick == 15:
                    if (s.tx_state == START) | (s.tx_state == DATA) & (s.tx_count != s.cfg.data_bits):
                        s.tx_state <<= DATA
                        s.txd <<= s.tx_shift[0]
                        s.tx_shift <<= s.tx_shift >> 1
                        s.tx_count <<= s.tx_count + 1
                        s.tx_parity <<= s.tx_parity ^ s.tx_shift[0]
                    elif (s.tx_state == DATA) & (s.cfg.parity != NONE):
                        s.tx_state <<= PARITY
                        s.txd <<= s.tx_parity
                    elif (s.tx_state == DATA) | (s.tx_state == PARITY):
                        s.tx_state <<= STOP
                        s.txd <<= 1
                    elif (s.tx_state == STOP) & s.cfg.stop_bits:
                        s.tx_state <<= STOP2
                    else:  # The last stop bit ended, with the queue empty.
                        s.tx_state <<= IDLE

        # Receiver: a synchronizer, and a frame FSM that takes each bit as the majority of its samples 7-9 (of 16, one
        # per tick), deciding at sample 9.
        s.sync = Wire(Bits2)
        s.line = Wire()
        s.line //= s.sync[1]
        s.rx_state = Wire(Bits3)
        s.sample = Wire(Bits4)  # The sample number of the next tick.
        s.history = Wire(Bits2)  # The line at samples 7 and 8.
        s.majority = Wire()
        s.decide = Wire()
        s.rx_count = Wire(Bits4)  # Data bits received.
        s.rx_data = Wire(Bits9)
        s.rx_parity = Wire()  # The expected parity bit, over the data bits received.
        s.rx_perr = Wire()
        s.rx_q = NormalQueueRTL(RxFrame, 8)

        @update
        def rx_control():
            s.majority @= s.history[0] & s.history[1] | s.line & (s.history[0] | s.history[1])
            s.decide @= s.tick & (s.sample == 9)
            # The first stop bit completes the frame.
            s.rx_q.recv.val @= s.decide & (s.rx_state == STOP)
            s.rx_q.recv.msg @= RxFrame(s.rx_data, s.rx_perr, ~s.majority)

        @update_ff
        def receive():
            if s.reset:
                s.sync <<= 0b11
                s.rx_state <<= IDLE
                s.rx_overrun <<= 0
            else:
                s.sync <<= concat(s.sync[0], s.rxd)
                s.rx_overrun <<= 0
                if s.tick & (s.rx_state != IDLE):
                    s.sample <<= s.sample + 1
                    if (s.sample == 7) | (s.sample == 8):
                        s.history <<= concat(s.history[0], s.line)
                if s.rx_state == IDLE:
                    if s.tick & ~s.line:  # Sample 0 of the start bit.
                        s.rx_state <<= START
                        s.sample <<= 1
                        s.rx_count <<= 0
                        s.rx_data <<= 0
                        s.rx_parity <<= s.cfg.parity == ODD
                        s.rx_perr <<= 0
                elif s.decide:
                    if s.rx_state == START:
                        if s.majority:  # A glitch, not a start bit.
                            s.rx_state <<= IDLE
                        else:
                            s.rx_state <<= DATA
                    elif s.rx_state == DATA:
                        s.rx_data[s.rx_count] <<= s.majority
                        s.rx_count <<= s.rx_count + 1
                        s.rx_parity <<= s.rx_parity ^ s.majority
                        if s.rx_count == s.cfg.data_bits - 1:
                            if s.cfg.parity != NONE:
                                s.rx_state <<= PARITY
                            else:
                                s.rx_state <<= STOP
                    elif s.rx_state == PARITY:
                        s.rx_perr <<= s.majority != s.rx_parity
                        s.rx_state <<= STOP
                    else:
                        s.rx_overrun <<= ~s.rx_q.recv.rdy
                        s.rx_state <<= IDLE
        # END-CORE
        s.rx //= s.rx_q.send
# END-COMPONENT


class UartDut(Component):
    """The UART with the testbench's flat ports."""
    def construct(s):
        s.divisor = InPort(16)
        s.data_bits = InPort(4)
        s.parity = InPort(2)
        s.stop_bits = InPort()
        s.tx_valid = InPort()
        s.tx_data = InPort(9)
        s.tx_ready = OutPort()
        s.txd = OutPort()
        s.rxd = InPort()
        s.rx_valid = OutPort()
        s.rx_data = OutPort(9)
        s.rx_parity_error = OutPort()
        s.rx_framing_error = OutPort()
        s.rx_ready = InPort()
        s.rx_overrun = OutPort()
        s.uart = Uart()
        s.uart.cfg.divisor //= s.divisor
        s.uart.cfg.data_bits //= s.data_bits
        s.uart.cfg.parity //= s.parity
        s.uart.cfg.stop_bits //= s.stop_bits
        s.uart.tx.val //= s.tx_valid
        s.uart.tx.msg //= s.tx_data
        s.tx_ready //= s.uart.tx.rdy
        s.txd //= s.uart.txd
        s.uart.rxd //= s.rxd
        s.rx_valid //= s.uart.rx.val
        s.rx_data //= s.uart.rx.msg.data
        s.rx_parity_error //= s.uart.rx.msg.parity_error
        s.rx_framing_error //= s.uart.rx.msg.framing_error
        s.uart.rx.rdy //= s.rx_ready
        s.rx_overrun //= s.uart.rx_overrun


if __name__ == "__main__":
    os.chdir(sys.argv[1])  # The translation pass writes to the working directory.
    uart = UartDut()
    uart.set_metadata(VerilogTranslationPass.enable, True)
    uart.set_metadata(VerilogTranslationPass.explicit_module_name, "uart_dut")
    uart.set_metadata(VerilogTranslationPass.explicit_file_name, "uart.v")
    uart.elaborate()
    uart.apply(VerilogTranslationPass())

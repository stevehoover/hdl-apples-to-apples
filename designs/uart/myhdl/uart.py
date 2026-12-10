# The UART (../SPEC.md) in MyHDL: a frame FSM per direction (enum states, @always_seq), and a FIFO block (MyHDL has
# no library FIFO).
import sys

from myhdl import ResetSignal

# BEGIN-COMPONENT
from myhdl import ConcatSignal, Signal, always, always_comb, always_seq, block, concat, enum, intbv, modbv

# BEGIN-CORE
NONE, EVEN, ODD = range(3)  # parity
TxState = enum('IDLE', 'START', 'DATA', 'PARITY', 'STOP', 'STOP2')
RxState = enum('IDLE', 'START', 'DATA', 'PARITY', 'STOP')


@block
def fifo(clk, reset, din, push, ready, dout, valid, pop, depth=8):
    """A FIFO: ready while not full; valid while not empty, with the oldest entry on dout. A push while ready and a
    pop while valid take effect at the end of the cycle."""
    mem = [Signal(intbv(0)[len(din):]) for _ in range(depth)]
    wr, rd = Signal(modbv(0, min=0, max=2 * depth)), Signal(modbv(0, min=0, max=2 * depth))  # With a wrap bit.
    aw = depth.bit_length() - 1
    wr_addr, rd_addr = wr(aw, 0), rd(aw, 0)

    @always_comb
    def status():
        ready.next = wr != rd ^ depth
        valid.next = wr != rd
        dout.next = mem[rd_addr]

    @always_seq(clk.posedge, reset=reset)
    def pointers():
        if push and ready:
            wr.next = wr + 1
        if pop and valid:
            rd.next = rd + 1

    @always(clk.posedge)
    def write():
        if push and ready:
            mem[wr_addr].next = din

    return status, pointers, write
# END-CORE


@block
def uart_dut(clk, reset, divisor, data_bits, parity, stop_bits, tx_valid, tx_data, tx_ready, txd, rxd, rx_valid,
             rx_data, rx_parity_error, rx_framing_error, rx_ready, rx_overrun):
    """txd's initial value must be 1 (its reset value)."""
    # BEGIN-CORE
    # Baud ticks: one every divisor cycles; each bit lasts 16 ticks.
    presc = Signal(intbv(0)[16:])
    tick = Signal(bool(0))

    @always_comb
    def baud():
        tick.next = presc == divisor - 1

    @always_seq(clk.posedge, reset=reset)
    def prescale():
        if tick:
            presc.next = 0
        else:
            presc.next = presc + 1

    # Transmitter: the FIFO, and a frame FSM that moves on at the tick ending each bit.
    tx_head, tx_nonempty, tx_take = Signal(intbv(0)[9:]), Signal(bool(0)), Signal(bool(0))
    tx_state = Signal(TxState.IDLE)
    tx_tick = Signal(modbv(0)[4:])  # Ticks into the current bit.
    tx_shift = Signal(intbv(0)[9:])  # The data bits still to send, from bit 0.
    tx_count = Signal(intbv(0)[4:])  # Data bits started.
    tx_parity = Signal(bool(0))  # The parity bit, over the data bits started.

    @always_comb
    def tx_control():
        # Take the next entry when idle, or back to back at the end of the last stop bit.
        tx_take.next = tick and tx_nonempty and (
            tx_state == TxState.IDLE or
            tx_tick == 15 and (tx_state == TxState.STOP2 or tx_state == TxState.STOP and not stop_bits))

    @always(clk.posedge)
    def transmit():  # Resets only the state and txd.
        if reset:
            tx_state.next = TxState.IDLE
            txd.next = 1
        elif tx_take:
            tx_state.next = TxState.START
            txd.next = 0
            tx_tick.next = 0
            tx_shift.next = tx_head
            tx_count.next = 0
            tx_parity.next = parity == ODD
        elif tick and tx_state != TxState.IDLE:
            tx_tick.next = tx_tick + 1
            if tx_tick == 15:
                if tx_state == TxState.START or tx_state == TxState.DATA and tx_count != data_bits:
                    tx_state.next = TxState.DATA
                    txd.next = tx_shift[0]
                    tx_shift.next = tx_shift >> 1
                    tx_count.next = tx_count + 1
                    tx_parity.next = tx_parity ^ tx_shift[0]
                elif tx_state == TxState.DATA and parity != NONE:
                    tx_state.next = TxState.PARITY
                    txd.next = tx_parity
                elif tx_state == TxState.DATA or tx_state == TxState.PARITY:
                    tx_state.next = TxState.STOP
                    txd.next = 1
                elif tx_state == TxState.STOP and stop_bits:
                    tx_state.next = TxState.STOP2
                else:  # The last stop bit ended, with the FIFO empty.
                    tx_state.next = TxState.IDLE

    # Receiver: a synchronizer, and a frame FSM that takes each bit as the majority of its samples 7-9 (of 16, one
    # per tick), deciding at sample 9.
    sync = Signal(intbv(0b11)[2:])
    line = sync(1)
    rx_state = Signal(RxState.IDLE)
    sample = Signal(modbv(0)[4:])  # The sample number of the next tick.
    history = Signal(intbv(0)[2:])  # The line at samples 7 and 8.
    majority, decide, framing_error = Signal(bool(0)), Signal(bool(0)), Signal(bool(0))
    rx_count = Signal(intbv(0)[4:])  # Data bits received.
    rx_bits = Signal(intbv(0)[9:])
    rx_parity = Signal(bool(0))  # The expected parity bit, over the data bits received.
    rx_perr = Signal(bool(0))
    rx_push, rx_nonfull = Signal(bool(0)), Signal(bool(0))
    rx_entry = ConcatSignal(framing_error, rx_perr, rx_bits)
    rx_head = Signal(intbv(0)[len(rx_entry):])

    @always_seq(clk.posedge, reset=reset)
    def synchronize():
        sync.next = concat(sync[0], rxd)

    @always_comb
    def vote():
        majority.next = history[0] and history[1] or line and (history[0] or history[1])
        decide.next = tick and sample == 9

    @always_comb
    def complete():  # The first stop bit completes the frame.
        rx_push.next = decide and rx_state == RxState.STOP
        framing_error.next = not majority

    @always(clk.posedge)
    def receive():  # Resets only the state and rx_overrun.
        rx_overrun.next = 0
        if reset:
            rx_state.next = RxState.IDLE
        elif rx_state == RxState.IDLE:
            if tick and not line:  # Sample 0 of the start bit.
                rx_state.next = RxState.START
                sample.next = 1
                rx_count.next = 0
                rx_bits.next = 0
                rx_parity.next = parity == ODD
                rx_perr.next = 0
        elif tick:
            sample.next = sample + 1
            if sample == 7 or sample == 8:
                history.next = concat(history[0], line)
            if sample == 9:
                if rx_state == RxState.START:
                    if majority:  # A glitch, not a start bit.
                        rx_state.next = RxState.IDLE
                    else:
                        rx_state.next = RxState.DATA
                elif rx_state == RxState.DATA:
                    rx_bits.next[rx_count] = majority
                    rx_count.next = rx_count + 1
                    rx_parity.next = rx_parity ^ majority
                    if rx_count == data_bits - 1:
                        if parity != NONE:
                            rx_state.next = RxState.PARITY
                        else:
                            rx_state.next = RxState.STOP
                elif rx_state == RxState.PARITY:
                    rx_perr.next = majority != rx_parity
                    rx_state.next = RxState.STOP
                else:
                    rx_overrun.next = not rx_nonfull
                    rx_state.next = RxState.IDLE
    # END-CORE

    @always_comb
    def unpack():
        rx_data.next = rx_head[9:]
        rx_parity_error.next = rx_head[9]
        rx_framing_error.next = rx_head[10]

    return (baud, prescale, tx_control, transmit, synchronize, vote, complete, receive, unpack,
            fifo(clk, reset, tx_data, tx_valid, tx_ready, tx_head, tx_nonempty, tx_take),
            fifo(clk, reset, rx_entry, rx_push, rx_nonfull, rx_head, rx_valid, rx_ready))
# END-COMPONENT

if __name__ == "__main__":
    bits = lambda width: Signal(intbv(0)[width:])
    flag = lambda init=0: Signal(bool(init))
    uart_dut(flag(), ResetSignal(0, active=1, isasync=False), bits(16), bits(4), bits(2), flag(), flag(), bits(9),
             flag(), flag(1), flag(), flag(), bits(9), flag(), flag(), flag(), flag()).convert(
                 hdl="Verilog", path=sys.argv[1], testbench=False)

# The ring (../SPEC.md) in MyHDL. The ring carries any payload signal type (it copies the inputs' types).
import sys

from myhdl import ConcatSignal, ResetSignal, intbv

# BEGIN-COMPONENT
from myhdl import Signal, always, always_comb, always_seq, block


class Bundle:
    """A MyHDL interface: an object whose attributes are signals."""
    def __init__(self, **signals):
        self.__dict__.update(signals)


@block
def stop(i, clk, reset, up, inp, out, dn):
    """Stop i. up/dn (valid, dest, payload): the ring registers this stop reads/writes; inp: (valid, dest, payload,
    ready); out: (valid, payload)."""
    # BEGIN-CORE
    valid, dest = Signal(bool(0)), Signal(up.dest.val)

    @always_comb
    def select():
        inp.ready.next = not up.valid
        valid.next = up.valid or inp.valid
        if up.valid:
            dest.next = up.dest
            out.payload.next = up.payload
        else:
            dest.next = inp.dest
            out.payload.next = inp.payload

    @always_comb
    def exit_():
        out.valid.next = valid and dest == i

    @always_seq(clk.posedge, reset=reset)
    def valid_reg():
        dn.valid.next = valid and not out.valid

    @always(clk.posedge)
    def pkt_reg():
        dn.dest.next = dest
        dn.payload.next = out.payload
    # END-CORE

    return select, exit_, valid_reg, pkt_reg


@block
def ring(clk, reset, inp, out):
    """A ring with a stop per element of inp/out (see stop())."""
    # BEGIN-CORE
    regs = [Bundle(valid=Signal(bool(0)), dest=Signal(p.dest.val), payload=Signal(p.payload.val))
            for p in inp]  # The ring register each stop writes.
    return [stop(i, clk, reset, regs[i - 1], inp[i], out[i], regs[i]) for i in range(len(inp))]
    # END-CORE
# END-COMPONENT


@block
def ring_dut(clk, reset, in_valid, in_dest, in_data, in_ready, out_valid, out_data, n=4):
    """The ring with flat ports (stop i uses bit i and field i of each), as MyHDL's converter needs at the top."""
    dw, w = len(in_dest) // n, len(in_data) // n
    ready, out_v, out_d = ([Signal(proto) for _ in range(n)] for proto in (bool(0), bool(0), intbv(0)[w:]))
    inp = [Bundle(valid=in_valid(i), dest=in_dest(dw * (i + 1), dw * i), payload=in_data(w * (i + 1), w * i),
                  ready=ready[i]) for i in range(n)]
    out = [Bundle(valid=out_v[i], payload=out_d[i]) for i in range(n)]
    ready_bus, out_v_bus, out_d_bus = (ConcatSignal(*reversed(s)) for s in (ready, out_v, out_d))

    @always_comb
    def pack():
        in_ready.next = ready_bus
        out_valid.next = out_v_bus
        out_data.next = out_d_bus

    return ring(clk, reset, inp, out), pack


if __name__ == "__main__":
    n, dw, w = 4, 2, 16
    bits = lambda width: Signal(intbv(0)[width:])
    ring_dut(Signal(bool(0)), ResetSignal(0, active=1, isasync=False), bits(n), bits(n * dw), bits(n * w), bits(n),
             bits(n), bits(n * w), n=n).convert(hdl="Verilog", path=sys.argv[1], testbench=False)

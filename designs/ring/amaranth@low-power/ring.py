# The ring (../SPEC.md) in Amaranth, low-power (@low-power): each stop's packet register is in a module whose sync
# domain EnableInserter enables only when the stop forwards a packet (a clock enable, which synthesis may gate).
# Wrapped as ring_dut as in ../amaranth/ring.py.
import sys

from amaranth import ClockDomain, ClockSignal, ResetSignal
from amaranth.back import verilog

# BEGIN-COMPONENT
from amaranth import EnableInserter, Module, Mux, Signal
from amaranth.lib import data, stream, wiring
from amaranth.lib.wiring import In, Out


class Ring(wiring.Component):
    def __init__(self, n=4, w=16):
        self.n = n
        # BEGIN-CORE
        self.packet = data.StructLayout({"dest": range(n), "data": w})
        # END-CORE
        super().__init__({
            "inp": In(stream.Signature(self.packet)).array(n),
            "out": Out(wiring.Signature({"valid": Out(1), "data": Out(w)})).array(n),
        })

    def elaborate(self, platform):
        m = Module()
        n = self.n
        # BEGIN-CORE
        ring_valid = Signal(n)  # Written by each stop, for the next.
        ring_pkt = [Signal(self.packet, reset_less=True) for _ in range(n)]
        for i in range(n):
            up = (i - 1) % n
            pkt = Signal(self.packet)
            valid = ring_valid[up] | self.inp[i].valid
            exits = valid & (pkt.dest == i)
            forward = Signal()  # (A signal, so the register module's enable is one port, not a copy of the logic.)
            m.d.comb += [
                pkt.eq(Mux(ring_valid[up], ring_pkt[up], self.inp[i].payload)),
                forward.eq(valid & ~exits),
                self.inp[i].ready.eq(~ring_valid[up]),
            ]
            m.d.sync += ring_valid[i].eq(forward)
            regs = Module()
            regs.d.sync += ring_pkt[i].eq(pkt)
            m.submodules[f"pkt{i}"] = EnableInserter(forward)(regs)
            # END-CORE
            m.d.comb += [self.out[i].valid.eq(exits), self.out[i].data.eq(pkt.data)]
        return m
# END-COMPONENT


class RingDut(wiring.Component):
    """The ring at N=4, W=16, with the testbench's flat ports (stop i uses bit i and field i of each)."""
    clk: In(1)
    reset: In(1)
    in_valid: In(4)
    in_dest: In(8)
    in_data: In(64)
    in_ready: Out(4)
    out_valid: Out(4)
    out_data: Out(64)

    def elaborate(self, platform):
        m = Module()
        m.domains.sync = ClockDomain()
        m.d.comb += [ClockSignal().eq(self.clk), ResetSignal().eq(self.reset)]
        m.submodules.ring = ring = Ring()
        for i in range(4):
            m.d.comb += [
                ring.inp[i].valid.eq(self.in_valid[i]),
                ring.inp[i].payload.dest.eq(self.in_dest.word_select(i, 2)),
                ring.inp[i].payload.data.eq(self.in_data.word_select(i, 16)),
                self.in_ready[i].eq(ring.inp[i].ready),
                self.out_valid[i].eq(ring.out[i].valid),
                self.out_data.word_select(i, 16).eq(ring.out[i].data),
            ]
        return m


if __name__ == "__main__":
    with open(f"{sys.argv[1]}/ring.v", "w") as f:
        f.write(verilog.convert(RingDut(), name="ring_dut"))

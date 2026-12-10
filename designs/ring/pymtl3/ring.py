# The ring (../SPEC.md) in PyMTL3. The ring is generic over its payload type (PayloadType), and wrapped as
# ring_dut, a component with the testbench's flat ports (PyMTL3's implicit clk and reset have the spec's names).
import os
import sys

from pymtl3 import Bits16
from pymtl3.passes.backends.verilog import VerilogTranslationPass

# BEGIN-COMPONENT
from pymtl3 import Component, InPort, OutPort, Wire, clog2, mk_bitstruct, mk_bits, update, update_ff
from pymtl3.stdlib.stream.ifcs import RecvIfcRTL


class Ring(Component):
    def construct(s, PayloadType, n=4):
        # BEGIN-CORE
        Packet = mk_bitstruct("RingPacket", {"dest": mk_bits(clog2(n)), "payload": PayloadType})
        # END-CORE
        s.recv = [RecvIfcRTL(Packet) for _ in range(n)]
        s.out_val = [OutPort() for _ in range(n)]
        s.out_msg = [OutPort(PayloadType) for _ in range(n)]
        # BEGIN-CORE
        s.ring_val = [Wire() for _ in range(n)]  # The ring register each stop writes, for the next.
        s.ring_pkt = [Wire(Packet) for _ in range(n)]
        s.up_val = [Wire() for _ in range(n)]  # The ring register each stop reads.
        s.up_pkt = [Wire(Packet) for _ in range(n)]
        for i in range(n):
            s.up_val[i] //= s.ring_val[i - 1]
            s.up_pkt[i] //= s.ring_pkt[i - 1]
        s.val = [Wire() for _ in range(n)]  # The packet at each stop.
        s.pkt = [Wire(Packet) for _ in range(n)]

        @update
        def stops():
            for i in range(n):
                s.recv[i].rdy @= ~s.up_val[i]
                s.val[i] @= s.up_val[i] | s.recv[i].val
                if s.up_val[i]:
                    s.pkt[i] @= s.up_pkt[i]
                else:
                    s.pkt[i] @= s.recv[i].msg
                s.out_val[i] @= s.val[i] & (s.pkt[i].dest == i)
                # END-CORE
                s.out_msg[i] @= s.pkt[i].payload

        # BEGIN-CORE
        @update_ff
        def regs():
            for i in range(n):
                s.ring_val[i] <<= ~s.reset & s.val[i] & ~s.out_val[i]
                s.ring_pkt[i] <<= s.pkt[i]
        # END-CORE
# END-COMPONENT


class RingDut(Component):
    """The ring at N=4, W=16, with the testbench's flat ports (stop i uses bit i and field i of each)."""
    def construct(s):
        s.in_valid = InPort(4)
        s.in_dest = InPort(8)
        s.in_data = InPort(64)
        s.in_ready = OutPort(4)
        s.out_valid = OutPort(4)
        s.out_data = OutPort(64)
        s.ring = Ring(Bits16, 4)
        for i in range(4):
            s.ring.recv[i].val //= s.in_valid[i]
            s.ring.recv[i].msg.dest //= s.in_dest[2 * i:2 * i + 2]
            s.ring.recv[i].msg.payload //= s.in_data[16 * i:16 * i + 16]
            s.in_ready[i] //= s.ring.recv[i].rdy
            s.out_valid[i] //= s.ring.out_val[i]
            s.out_data[16 * i:16 * i + 16] //= s.ring.out_msg[i]


if __name__ == "__main__":
    os.chdir(sys.argv[1])  # The translation pass writes to the working directory.
    ring = RingDut()
    ring.set_metadata(VerilogTranslationPass.enable, True)
    ring.set_metadata(VerilogTranslationPass.explicit_module_name, "ring_dut")
    ring.set_metadata(VerilogTranslationPass.explicit_file_name, "ring.v")  # (It writes .v regardless.)
    ring.elaborate()
    ring.apply(VerilogTranslationPass())

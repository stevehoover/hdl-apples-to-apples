// The ring (../SPEC.md) in DSLX (XLS), low-power (@low-power): the base ring, with each stop's
// packet register keeping its value unless the stop forwards a packet (a load enable in the
// generated Verilog, which synthesis can turn into a clock gate; see the "tool-gated" results).
// XLS derives load enables from validity only for pipeline registers, and the ring's registers
// are proc state (see ../../../toolchains/xls/README.md).
// BEGIN-COMPONENT
#![feature(explicit_state_access)]

import std;

// BEGIN-CORE
struct Packet<DW: u32, W: u32> { dest: uN[DW], data: uN[W] }

// A ring register, written by each stop for the next.
struct Slot<DW: u32, W: u32> { valid: bool, pkt: Packet<DW, W> }

// END-CORE
proc Ring<N: u32, W: u32, DW: u32 = {std::clog2(N)}> {
    ins: chan<Packet<DW, W>>[N] in,
    outs: chan<uN[W]>[N] out,
    // BEGIN-CORE
    regs: Slot<DW, W>[N],
    // END-CORE
}

impl Ring<N, W, DW> {
    fn new(ins: chan<Packet<DW, W>>[N] in, outs: chan<uN[W]>[N] out) -> Self {
        // BEGIN-CORE
        Self { ins, outs, regs: zero!<Slot<DW, W>[N]>() }
        // END-CORE
    }

    // BEGIN-CORE
    fn next(self) {
        let regs = read(self.regs);
        let next = unroll_for! (i, next): (u32, Slot<DW, W>[N]) in u32:0..N {
            let up = regs[(i + N - u32:1) % N];
            // The ring has priority: the local input is received (in_ready) iff nothing arrives.
            let (tok, input, in_valid) =
                recv_if_non_blocking(join(), self.ins[i], !up.valid, zero!<Packet<DW, W>>());
            let pkt = if up.valid { up.pkt } else { input };
            let valid = up.valid || in_valid;
            let exits = valid && pkt.dest == i as uN[DW];
            // END-CORE
            send_if(tok, self.outs[i], exits, pkt.data);
            // BEGIN-CORE
            let fwd = valid && !exits;
            update(
                next, i,
                if fwd { Slot { valid: true, pkt } } else { Slot { valid: false, ..regs[i] } })
        }(regs);
        write(self.regs, next);
    }
    // END-CORE
}
// END-COMPONENT

// The top, instantiating the parametric proc (codegen needs a concrete top).
pub proc ring {}

impl ring {
    fn new(ins: chan<Packet<2, 16>>[4] in, outs: chan<u16>[4] out) -> Self {
        Ring<u32:4, u32:16>::new(ins, outs).spawn();
        Self {}
    }

    fn next(self) {}
}

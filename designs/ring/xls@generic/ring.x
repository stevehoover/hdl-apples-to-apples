// The ring (../SPEC.md), payload-generic (@generic): as ../xls/ring.x, but the ring is
// parameterized by a payload type T (DSLX's experimental `generics` feature), so it never names the
// payload's type or fields.
// BEGIN-COMPONENT
#![feature(explicit_state_access)]
#![feature(generics)]

import std;

// BEGIN-CORE
pub struct Packet<DW: u32, T: type> { dest: uN[DW], payload: T }

// A ring register, written by each stop for the next.
struct Slot<DW: u32, T: type> { valid: bool, pkt: Packet<DW, T> }

// END-CORE
pub proc Ring<T: type, N: u32, DW: u32 = {std::clog2(N)}> {
    ins: chan<Packet<DW, T>>[N] in,
    outs: chan<T>[N] out,
    // BEGIN-CORE
    regs: Slot<DW, T>[N],
    // END-CORE
}

impl Ring<T, N, DW> {
    pub fn new(ins: chan<Packet<DW, T>>[N] in, outs: chan<T>[N] out) -> Self {
        // BEGIN-CORE
        Self { ins, outs, regs: zero!<Slot<DW, T>[N]>() }
        // END-CORE
    }

    // BEGIN-CORE
    fn next(self) {
        let regs = read(self.regs);
        let next = unroll_for! (i, next): (u32, Slot<DW, T>[N]) in u32:0..N {
            let up = regs[(i + N - u32:1) % N];
            // The ring has priority: the local input is received (in_ready) iff nothing arrives.
            let (tok, input, in_valid) =
                recv_if_non_blocking(join(), self.ins[i], !up.valid, zero!<Packet<DW, T>>());
            let pkt = if up.valid { up.pkt } else { input };
            let valid = up.valid || in_valid;
            let exits = valid && pkt.dest == i as uN[DW];
            // END-CORE
            send_if(tok, self.outs[i], exits, pkt.payload);
            // BEGIN-CORE
            update(next, i, Slot { valid: valid && !exits, pkt })
        }(regs);
        write(self.regs, next);
    }
    // END-CORE
}
// END-COMPONENT

// The top: the ring carrying the spec's 16-bit data.
pub proc ring {}

impl ring {
    fn new(ins: chan<Packet<2, u16>>[4] in, outs: chan<u16>[4] out) -> Self {
        Ring<u16, u32:4>::new(ins, outs).spawn();
        Self {}
    }

    fn next(self) {}
}

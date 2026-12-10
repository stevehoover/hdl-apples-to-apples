// The ring (../SPEC.md) in DFHDL's dataflow (DF) domain. Question: can the timing-agnostic DF domain, whose only
// state is a value's previous token (`.prev`), express the cycle-exact ring? Yes: DFHDL 0.23 lowers DF to RT by
// making each `.prev` a register and every value one token per cycle (no valid/ready/stall handling yet), so this
// is the RT ring with `.prev` in place of `.din`. N and W are Scala Ints here: as `Int <> CONST` (../dfhdl), the
// compiler crashes creating the bubble (`?`) initial values. The payload registers aren't taken out of the reset (as
// in ../dfhdl), so they hold during reset (72 enable flops).
//> using scala 3.8.4
//> using dep io.github.dfianthdl::dfhdl::0.23.3
//> using plugin io.github.dfianthdl:::dfhdl-plugin:0.23.3
//> using mainClass RingDut

// BEGIN-COMPONENT
import dfhdl.*

class Ring(val N: Int = 4, val W: Int = 16) extends DFDesign:
  val in_valid  = Bit X N           <> IN
  val in_dest   = UInt.until(N) X N <> IN
  val in_data   = Bits(W) X N       <> IN
  val in_ready  = Bit X N           <> OUT
  val out_valid = Bit X N           <> OUT
  val out_data  = Bits(W) X N       <> OUT
  // BEGIN-CORE
  // What each stop passes on; the next stop reads its previous token. Only the valid bits are initialized.
  val ring_valid = Bit X N           <> VAR init all(0)
  val ring_dest  = UInt.until(N) X N <> VAR init all(?)
  val ring_data  = Bits(W) X N       <> VAR init all(?)
  val prev_valid = ring_valid.prev
  val prev_dest  = ring_dest.prev
  val prev_data  = ring_data.prev
  for (i <- 0 until N)
    val up       = (i + N - 1) % N
    val up_valid = prev_valid(up)
    val valid = up_valid || in_valid(i)
    val dest  = if (up_valid) prev_dest(up) else in_dest(i)
    val data  = if (up_valid) prev_data(up) else in_data(i)
    val exits = valid && dest == i
    in_ready(i)   := !up_valid
    ring_valid(i) := valid && !exits
    ring_dest(i)  := dest
    ring_data(i)  := data
    // END-CORE
    out_valid(i) := exits
    out_data(i)  := data
end Ring
// END-COMPONENT

import dfhdl.hw.constraints.timing

/** ring_dut (../SPEC.md "Interface"): the ring, its reset port named `reset`. */
@hw.annotation.top @hw.annotation.setName("ring_dut") @timing.reset(portName = "reset")
class RingDut extends Ring()

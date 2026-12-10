// The ring (../SPEC.md) in DFHDL, in its register-transfer (RT) domain.
//> using scala 3.8.4
//> using dep io.github.dfianthdl::dfhdl::0.23.3
//> using plugin io.github.dfianthdl:::dfhdl-plugin:0.23.3
//> using mainClass RingDut

// BEGIN-COMPONENT
import dfhdl.*
import dfhdl.hw.constraints.timing

class Ring(val N: Int <> CONST = 4, val W: Int <> CONST = 16) extends RTDesign:
  val in_valid  = Bit X N           <> IN
  val in_dest   = UInt.until(N) X N <> IN
  val in_data   = Bits(W) X N       <> IN
  val in_ready  = Bit X N           <> OUT
  val out_valid = Bit X N           <> OUT
  val out_data  = Bits(W) X N       <> OUT
  // BEGIN-CORE
  // Written by each stop, for the next. Only the valid bits are reset. (Registers without `init` would still hold
  // during reset, an enable on every flop, so the payload registers are in a domain outside the reset, and are
  // written from regions of it.)
  val ring_valid = Bit X N <> VAR.REG init all(0)
  @timing.related(this, includeReset = false) @hw.annotation.flattenMode.transparent
  val noReset = new RTDomain:
    val ring_dest = UInt.until(N) X N <> VAR.REG
    val ring_data = Bits(W) X N       <> VAR.REG
  import noReset.*
  for (i <- 0 until N)
    val up    = (i + N.toScalaInt - 1) % N.toScalaInt
    val valid = ring_valid(up) || in_valid(i)
    val dest  = if (ring_valid(up)) ring_dest(up) else in_dest(i)
    val data  = if (ring_valid(up)) ring_data(up) else in_data(i)
    val exits = valid && dest == i
    in_ready(i)      := !ring_valid(up)
    ring_valid(i).din := valid && !exits
    val payload = new noReset.RTRegion:
      ring_dest(i).din := dest
      ring_data(i).din := data
    // END-CORE
    out_valid(i) := exits
    out_data(i)  := data
end Ring
// END-COMPONENT

/** ring_dut (../SPEC.md "Interface"): the ring, its reset port named `reset`. */
@hw.annotation.top @hw.annotation.setName("ring_dut") @timing.reset(portName = "reset")
class RingDut extends Ring()

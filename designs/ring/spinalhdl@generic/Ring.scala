// The ring (../SPEC.md) in SpinalHDL, generic in its payload (the @generic variant).
//> using scala 2.13.16
//> using dep com.github.spinalhdl::spinalhdl-core:1.15.1
//> using dep com.github.spinalhdl::spinalhdl-lib:1.15.1
//> using plugin com.github.spinalhdl::spinalhdl-idsl-plugin:1.15.1

// BEGIN-COMPONENT
import spinal.core._
import spinal.lib._

/** A payload of type `dataType` with the stop it's routed to. */
// BEGIN-CORE
case class Routed[T <: Data](n: Int, dataType: HardType[T]) extends Bundle {
  val dest = UInt(log2Up(n) bits)
  val data = dataType()
}
// END-CORE

/** An `n`-stop ring carrying payloads of type `dataType`. */
case class Ring[T <: Data](n: Int, dataType: HardType[T]) extends Component {
  val io = new Bundle {
    val in = Vec.fill(n)(slave(Stream(Routed(n, dataType))))
    val out = Vec.fill(n)(master(Flow(dataType)))
  }
  // BEGIN-CORE
  val ringValid = Vec.fill(n)(Reg(Bool()) init False) // Written by each stop, for the next.
  val ringPkt = Vec.fill(n)(Reg(Routed(n, dataType)))
  for (i <- 0 until n) {
    val up = (i + n - 1) % n
    val pkt = ringValid(up) ? ringPkt(up) | io.in(i).payload
    val valid = ringValid(up) || io.in(i).valid
    val exit = valid && pkt.dest === i
    io.in(i).ready := !ringValid(up)
    ringValid(i) := valid && !exit
    ringPkt(i) := pkt
    // END-CORE
    io.out(i).valid := exit
    io.out(i).payload := pkt.data
  // BEGIN-CORE
  }
  // END-CORE
}
// END-COMPONENT

/** ring_dut (../SPEC.md "Interface"): the ring with each field's ports packed into one vector, stop 0 lowest. */
case class RingDut() extends Component {
  setDefinitionName("ring_dut")
  val in_valid = in(Bits(4 bits))
  val in_dest = in(Bits(8 bits))
  val in_data = in(Bits(64 bits))
  val in_ready, out_valid = out(Bits(4 bits))
  val out_data = out(Bits(64 bits))
  val ring = Ring(4, Bits(16 bits))
  for ((port, i) <- ring.io.in.zipWithIndex) {
    port.valid := in_valid(i)
    port.payload.dest := in_dest.subdivideIn(2 bits)(i).asUInt
    port.payload.data := in_data.subdivideIn(16 bits)(i)
  }
  in_ready := Vec(ring.io.in.map(_.ready)).asBits
  out_valid := Vec(ring.io.out.map(_.valid)).asBits
  out_data := Vec(ring.io.out.map(_.payload)).asBits
}

object Main extends App {
  SpinalConfig(targetDirectory = args(0), genLineComments = true, defaultConfigForClockDomains = ClockDomainConfig(resetKind = SYNC))
    .generateVerilog(RingDut())
}

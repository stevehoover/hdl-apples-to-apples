// The ring (../SPEC.md) in SpinalHDL, low-power (@low-power): each stop's packet register is in a gated clock
// domain, enabled only when the stop forwards a packet. The gate is a BlackBox with inline Verilog: spinal.lib's
// ClockGating(en) gates with a plain AND, which glitches (and misbehaves in simulation) when en changes while the
// clock is high.
//> using scala 2.13.16
//> using dep com.github.spinalhdl::spinalhdl-core:1.15.1
//> using dep com.github.spinalhdl::spinalhdl-lib:1.15.1
//> using plugin com.github.spinalhdl::spinalhdl-idsl-plugin:1.15.1

// BEGIN-COMPONENT
import spinal.core._
import spinal.lib._

// BEGIN-CORE
case class Packet(n: Int, w: Int) extends Bundle {
  val dest = UInt(log2Up(n) bits)
  val data = Bits(w bits)
}
// END-CORE

/** An integrated clock gate for the current clock domain: sky130's ICG cell for synthesis, or its behavior. */
case class ClockGate() extends BlackBox {
  val io = new Bundle {
    val clk = in Bool()
    val en = in Bool()
    val gclk = out Bool()
  }
  noIoPrefix()
  mapCurrentClockDomain(io.clk)
  setInlineVerilog(
    """module ClockGate (input wire clk, en, output wire gclk);
      |`ifdef SYNTHESIS
      |   sky130_fd_sc_hd__dlclkp_1 icg (.GCLK(gclk), .CLK(clk), .GATE(en));
      |`else
      |   reg en_latched;
      |   always @(*) if (!clk) en_latched = en;
      |   assign gclk = clk && en_latched;
      |`endif
      |endmodule
      |""".stripMargin)
}

object ClockGate {
  /** The current clock domain, clocked only in cycles when en is set (and synchronous with it). */
  def domain(en: Bool): ClockDomain = {
    val gate = ClockGate()
    gate.io.en := en
    ClockDomain.current.copy(clock = gate.io.gclk).setSynchronousWith(ClockDomain.current)
  }
}

case class Ring(n: Int = 4, w: Int = 16) extends Component {
  val io = new Bundle {
    val in = Vec.fill(n)(slave(Stream(Packet(n, w))))
    val out = Vec.fill(n)(master(Flow(Bits(w bits))))
  }
  // BEGIN-CORE
  val ringValid = Vec.fill(n)(Reg(Bool()) init False) // Written by each stop, for the next.
  val ringPkt = Vec.fill(n)(Packet(n, w))
  for (i <- 0 until n) {
    val up = (i + n - 1) % n
    val pkt = ringValid(up) ? ringPkt(up) | io.in(i).payload
    val valid = ringValid(up) || io.in(i).valid
    val exit = valid && pkt.dest === i
    val forward = valid && !exit
    io.in(i).ready := !ringValid(up)
    ringValid(i) := forward
    ringPkt(i) := ClockGate.domain(forward)(RegNext(pkt))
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
  val ring = Ring()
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

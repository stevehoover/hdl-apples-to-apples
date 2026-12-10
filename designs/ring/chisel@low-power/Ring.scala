// The ring (../SPEC.md) in Chisel, low-power (@low-power): each stop's packet register is in a gated clock domain
// (withClock), enabled only when the stop forwards a packet. The clock gate is an ExtModule with inline Verilog: the
// ClockGate intrinsic (chisel3.util.circt) lowers to an instance of an EICG_wrapper module that the user must
// supply, and Chisel can only emit a module definition through an ExtModule (black box) instance (see the README).
//> using scala 2.13.18
//> using dep org.chipsalliance::chisel:7.17.0
//> using plugin org.chipsalliance:::chisel-plugin:7.17.0
//> using options -language:reflectiveCalls -Ymacro-annotations

// BEGIN-COMPONENT
import chisel3._
import chisel3.util._

// BEGIN-CORE
class Packet(n: Int, w: Int) extends Bundle {
  val dest = UInt(log2Ceil(n).W)
  val data = UInt(w.W)
}
// END-CORE

/** An integrated clock gate: sky130's ICG cell for synthesis, or its behavior. */
class ClockGate extends ExtModule {
  val in = IO(Input(Clock()))
  val en = IO(Input(Bool()))
  val out = IO(Output(Clock()))
  setInline("ClockGate.sv",
    """module ClockGate (input wire in, en, output wire out);
      |`ifdef SYNTHESIS
      |   sky130_fd_sc_hd__dlclkp_1 icg (.GCLK(out), .CLK(in), .GATE(en));
      |`else
      |   reg en_latched;
      |   always_latch if (!in) en_latched = en;
      |   assign out = in && en_latched;
      |`endif
      |endmodule
      |""".stripMargin)
}

object ClockGate {
  def apply(in: Clock, en: Bool): Clock = {
    val gate = Module(new ClockGate)
    gate.in := in
    gate.en := en
    gate.out
  }
}

class Ring(n: Int = 4, w: Int = 16) extends Module {
  val io = IO(new Bundle {
    val in = Vec(n, Flipped(Decoupled(new Packet(n, w))))
    val out = Vec(n, Valid(UInt(w.W)))
  })
  // BEGIN-CORE
  val ringValid = RegInit(VecInit(Seq.fill(n)(false.B))) // Written by each stop, for the next.
  val ringPkt = Wire(Vec(n, new Packet(n, w)))
  for (i <- 0 until n) {
    val up = (i + n - 1) % n
    val pkt = Mux(ringValid(up), ringPkt(up), io.in(i).bits)
    val valid = ringValid(up) || io.in(i).valid
    val exit = valid && pkt.dest === i.U
    val forward = valid && !exit
    io.in(i).ready := !ringValid(up)
    ringValid(i) := forward
    ringPkt(i) := withClock(ClockGate(clock, forward)) { RegNext(pkt) }
    // END-CORE
    io.out(i).valid := exit
    io.out(i).bits := pkt.data
  // BEGIN-CORE
  }
  // END-CORE
}
// END-COMPONENT

/** ring_dut (../SPEC.md "Interface"): the ring with each field's ports packed into one vector, stop 0 lowest. */
class RingDut extends RawModule {
  override def desiredName = "ring_dut"
  val clk = IO(Input(Clock()))
  val reset = IO(Input(Bool()))
  val in_valid = IO(Input(UInt(4.W)))
  val in_dest = IO(Input(UInt(8.W)))
  val in_data = IO(Input(UInt(64.W)))
  val in_ready, out_valid = IO(Output(UInt(4.W)))
  val out_data = IO(Output(UInt(64.W)))
  val ring = withClockAndReset(clk, reset)(Module(new Ring(4, 16)))
  for ((port, i) <- ring.io.in.zipWithIndex) {
    port.valid := in_valid(i)
    port.bits.dest := in_dest(2 * i + 1, 2 * i)
    port.bits.data := in_data(16 * i + 15, 16 * i)
  }
  in_ready := VecInit(ring.io.in.map(_.ready)).asUInt
  out_valid := VecInit(ring.io.out.map(_.valid)).asUInt
  out_data := VecInit(ring.io.out.map(_.bits)).asUInt
}

object Main extends App {
  _root_.circt.stage.ChiselStage.emitSystemVerilogFile(new RingDut, Array("--target-dir", args(0)),
    Array("-disable-all-randomization", "-default-layer-specialization=enable"))
}

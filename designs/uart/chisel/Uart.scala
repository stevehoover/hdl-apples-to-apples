// The UART (../SPEC.md) in Chisel: a ChiselEnum state machine (switch/is) per direction, and chisel3.util.Queue
// FIFOs, whose default timing (pipe = flow = false) is the spec's: enq.ready = !full, deq.valid = !empty, and a
// combinational read of the oldest entry.
//> using scala 2.13.18
//> using dep org.chipsalliance::chisel:7.17.0
//> using plugin org.chipsalliance:::chisel-plugin:7.17.0
//> using options -language:reflectiveCalls -Ymacro-annotations

// BEGIN-COMPONENT
import chisel3._
import chisel3.util._

// BEGIN-CORE
object Parity extends ChiselEnum { val None, Even, Odd = Value }
// The position in a frame.
object Phase extends ChiselEnum { val Idle, StartBit, DataBit, ParityBit, StopBit, StopBit2 = Value }
import Phase._

class RxFrame extends Bundle {
  val data = UInt(9.W)
  val parityError, framingError = Bool()
}
// END-CORE

class UartConfig extends Bundle {
  val divisor = UInt(16.W)
  val dataBits = UInt(4.W)
  val parity = Parity()
  val twoStopBits = Bool()
}

class Uart extends Module {
  val io = IO(new Bundle {
    val cfg = Input(new UartConfig)
    val tx = Flipped(Decoupled(UInt(9.W)))
    val txd = Output(Bool())
    val rxd = Input(Bool())
    val rx = Decoupled(new RxFrame)
    val rxOverrun = Output(Bool())
  })
  // BEGIN-CORE
  val parityOn = io.cfg.parity =/= Parity.None
  val oddParity = io.cfg.parity === Parity.Odd
  val lastDataBit = io.cfg.dataBits - 1.U

  // Baud ticks, every `divisor` cycles; a bit lasts 16 ticks.
  val prescaler = RegInit(0.U(16.W))
  val tick = prescaler === io.cfg.divisor - 1.U
  prescaler := Mux(tick, 0.U, prescaler + 1.U)

  // Transmitter.
  val txQueue = Queue(io.tx, 8)
  val txPhase = RegInit(Idle)
  val txd = RegInit(true.B)
  val txTicks = Reg(UInt(4.W))  // Ticks into the current bit.
  val txShift = Reg(UInt(9.W))  // Data bits, the next to send in bit 0.
  val txBits = Reg(UInt(4.W))   // Data bits sent.
  val txParity = Reg(Bool())    // Parity of the data bits sent (complemented for odd parity).
  val txBitDone = txTicks === 15.U
  txQueue.ready := false.B
  def send(phase: Phase.Type, bit: Bool): Unit = { txPhase := phase; txd := bit }
  def nextFrame(): Unit = {
    when(txQueue.valid) {
      txQueue.ready := true.B
      txShift := txQueue.bits
      txBits := 0.U
      txParity := oddParity
      txTicks := 0.U
      send(StartBit, false.B)
    }.otherwise { send(Idle, true.B) }
  }
  when(tick) {
    when(txPhase =/= Idle) { txTicks := txTicks + 1.U }
    switch(txPhase) {
      is(Idle) { nextFrame() }
      is(StartBit) { when(txBitDone) { send(DataBit, txShift(0)) } }
      is(DataBit) {
        when(txBitDone) {
          txShift := txShift >> 1
          txParity := txParity ^ txShift(0)
          txBits := txBits + 1.U
          when(txBits =/= lastDataBit) { txd := txShift(1) }
            .elsewhen(parityOn) { send(ParityBit, txParity ^ txShift(0)) }
            .otherwise { send(StopBit, true.B) }
        }
      }
      is(ParityBit) { when(txBitDone) { send(StopBit, true.B) } }
      is(StopBit) { when(txBitDone) { when(io.cfg.twoStopBits) { txPhase := StopBit2 }.otherwise { nextFrame() } } }
      is(StopBit2) { when(txBitDone) { nextFrame() } }
    }
  }
  // END-CORE
  io.txd := txd
  // BEGIN-CORE

  // Receiver. Each bit is decided at its sample 9, by majority with samples 7 and 8; the phase is the bit being
  // decided.
  val line = ShiftRegister(io.rxd, 2, true.B, true.B) // Synchronizer.
  val rxPhase = RegInit(Idle)
  val rxTicks = Reg(UInt(4.W))   // The next tick's sample number within the bit.
  val samples = Reg(UInt(2.W))   // Samples 7 and 8.
  val rxData = Reg(UInt(9.W))
  val rxBits = Reg(UInt(4.W))    // Data bits received.
  val rxParity = Reg(Bool())     // The parity bit expected for the data bits received.
  val parityError = Reg(Bool())
  val vote = PopCount(Cat(samples, line)) >= 2.U
  val decide = rxTicks === 9.U
  val rxFrame = Wire(Decoupled(new RxFrame))
  rxFrame.valid := false.B
  rxFrame.bits.data := rxData
  rxFrame.bits.parityError := parityError
  rxFrame.bits.framingError := !vote
  when(tick) {
    when(rxPhase =/= Idle) {
      rxTicks := rxTicks + 1.U
      when(rxTicks === 7.U || rxTicks === 8.U) { samples := Cat(samples(0), line) }
    }
    switch(rxPhase) {
      is(Idle) {
        when(!line) { // Sample 0 of a start bit.
          rxPhase := StartBit
          rxTicks := 1.U
          rxBits := 0.U
          rxData := 0.U
          rxParity := oddParity
          parityError := false.B
        }
      }
      is(StartBit) { when(decide) { rxPhase := Mux(vote, Idle, DataBit) } } // A 1 is a glitch.
      is(DataBit) {
        when(decide) {
          rxData := rxData.bitSet(rxBits, vote)
          rxParity := rxParity ^ vote
          rxBits := rxBits + 1.U
          when(rxBits === lastDataBit) { rxPhase := Mux(parityOn, ParityBit, StopBit) }
        }
      }
      is(ParityBit) {
        when(decide) {
          parityError := vote =/= rxParity
          rxPhase := StopBit
        }
      }
      is(StopBit) { // The first stop bit completes the frame.
        when(decide) {
          rxFrame.valid := true.B
          rxPhase := Idle
        }
      }
    }
  }
  io.rx <> Queue(rxFrame, 8)
  io.rxOverrun := RegNext(rxFrame.valid && !rxFrame.ready, false.B)
  // END-CORE
}
// END-COMPONENT

/** uart_dut (../SPEC.md "Interface"): the UART with a port per field. */
class UartDut extends RawModule {
  override def desiredName = "uart_dut"
  val clk = IO(Input(Clock()))
  val reset, stop_bits, tx_valid, rxd, rx_ready = IO(Input(Bool()))
  val divisor = IO(Input(UInt(16.W)))
  val data_bits = IO(Input(UInt(4.W)))
  val parity = IO(Input(Parity()))
  val tx_data = IO(Input(UInt(9.W)))
  val tx_ready, txd, rx_valid, rx_parity_error, rx_framing_error, rx_overrun = IO(Output(Bool()))
  val rx_data = IO(Output(UInt(9.W)))
  val uart = withClockAndReset(clk, reset)(Module(new Uart))
  uart.io.cfg.divisor := divisor
  uart.io.cfg.dataBits := data_bits
  uart.io.cfg.parity := parity
  uart.io.cfg.twoStopBits := stop_bits
  uart.io.tx.valid := tx_valid
  uart.io.tx.bits := tx_data
  tx_ready := uart.io.tx.ready
  txd := uart.io.txd
  uart.io.rxd := rxd
  rx_valid := uart.io.rx.valid
  rx_data := uart.io.rx.bits.data
  rx_parity_error := uart.io.rx.bits.parityError
  rx_framing_error := uart.io.rx.bits.framingError
  uart.io.rx.ready := rx_ready
  rx_overrun := uart.io.rxOverrun
}

object Main extends App {
  _root_.circt.stage.ChiselStage.emitSystemVerilogFile(new UartDut, Array("--target-dir", args(0)),
    Array("-disable-all-randomization", "-default-layer-specialization=enable"))
}

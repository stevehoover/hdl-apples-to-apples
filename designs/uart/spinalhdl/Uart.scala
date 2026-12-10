// The UART (../SPEC.md) in SpinalHDL: a spinal.lib.fsm StateMachine per direction, StreamFifos (Stream.queue) and
// spinal.lib's UART framing enums, BufferCC synchronizer and MajorityVote. The FIFOs need `latency = 1` (an async
// read, no bypass) for the spec's timing; the default (2, a sync read) delays `valid` a cycle and holds 9 entries.
//> using scala 2.13.16
//> using dep com.github.spinalhdl::spinalhdl-core:1.15.1
//> using dep com.github.spinalhdl::spinalhdl-lib:1.15.1
//> using plugin com.github.spinalhdl::spinalhdl-idsl-plugin:1.15.1

// BEGIN-COMPONENT
import spinal.core._
import spinal.lib._
import spinal.lib.fsm._
import spinal.lib.com.uart.{UartParityType, UartStopType}

case class UartConfig() extends Bundle {
  val divisor = UInt(16 bits)
  val dataBits = UInt(4 bits)
  val parity = UartParityType()
  val stop = UartStopType()
}

// BEGIN-CORE
case class RxFrame() extends Bundle {
  val data = Bits(9 bits)
  val parityError, framingError = Bool()
}
// END-CORE

case class Uart() extends Component {
  val io = new Bundle {
    val config = in(UartConfig())
    val tx = slave(Stream(Bits(9 bits)))
    val txd = out(Bool())
    val rxd = in(Bool())
    val rx = master(Stream(RxFrame()))
    val rxOverrun = out(Bool())
  }
  // BEGIN-CORE
  val parityOn = io.config.parity =/= UartParityType.NONE
  val oddParity = io.config.parity === UartParityType.ODD
  val lastDataBit = io.config.dataBits - 1
  // The parity bit for data d (its bits above dataBits are ignored).
  def parityBit(d: Bits) = (d & ~(B(0x1ff, 9 bits) |<< io.config.dataBits)).xorR ^ oddParity

  // Baud ticks, every `divisor` cycles; a bit lasts 16 ticks.
  val prescaler = Reg(UInt(16 bits)) init 0
  val tick = prescaler === io.config.divisor - 1
  prescaler := tick ? U(0) | prescaler + 1

  // Transmitter.
  val txFifo = io.tx.queue(8, latency = 1)
  val txd = Reg(Bool()) init True
  val txTicks = Reg(UInt(4 bits))  // Ticks into the current bit.
  val txShift = Reg(Bits(9 bits))  // Data bits, the next to send in bit 0.
  val txBits = Reg(UInt(4 bits))   // Data bits sent.
  val txParity = Reg(Bool())       // The parity bit.
  val txBitDone = tick && txTicks === 15
  txFifo.ready := False
  val txFsm = new StateMachine {
    val idle = makeInstantEntry()
    val start, data, parity, stop, stop2 = new State
    def nextFrame(): Unit = {
      when(txFifo.valid) {
        txFifo.ready := True
        txShift := txFifo.payload
        txBits := 0
        txParity := parityBit(txFifo.payload)
        txTicks := 0
        txd := False
        goto(start)
      } otherwise {
        txd := True
        goto(idle)
      }
    }
    idle.whenIsActive { when(tick) { nextFrame() } }
    start.whenIsActive {
      when(txBitDone) {
        txd := txShift(0)
        goto(data)
      }
    }
    data.whenIsActive {
      when(txBitDone) {
        txShift := txShift |>> 1
        txBits := txBits + 1
        when(txBits =/= lastDataBit) {
          txd := txShift(1)
        } elsewhen (parityOn) {
          txd := txParity
          goto(parity)
        } otherwise {
          txd := True
          goto(stop)
        }
      }
    }
    parity.whenIsActive {
      when(txBitDone) {
        txd := True
        goto(stop)
      }
    }
    stop.whenIsActive {
      when(txBitDone) {
        when(io.config.stop === UartStopType.TWO) { goto(stop2) } otherwise { nextFrame() }
      }
    }
    stop2.whenIsActive { when(txBitDone) { nextFrame() } }
  }
  when(tick && !txFsm.isActive(txFsm.idle)) { txTicks := txTicks + 1 }
  // END-CORE
  io.txd := txd
  // BEGIN-CORE

  // Receiver. Each bit is decided at its sample 9, by majority with samples 7 and 8; the state is the bit being
  // decided.
  val line = BufferCC(io.rxd, init = True, bufferDepth = 2)
  val rxTicks = Reg(UInt(4 bits))  // The next tick's sample number within the bit.
  val samples = Reg(Bits(2 bits))  // Samples 7 and 8.
  val rxData = Reg(Bits(9 bits))
  val rxBits = Reg(UInt(4 bits))   // Data bits received.
  val parityError = Reg(Bool())
  val vote = MajorityVote(samples ## line)
  val decide = tick && rxTicks === 9
  val rxFrame = Stream(RxFrame())
  rxFrame.valid := False
  rxFrame.payload.data := rxData
  rxFrame.payload.parityError := parityError
  rxFrame.payload.framingError := !vote
  val rxFsm = new StateMachine {
    val idle = makeInstantEntry()
    val start, data, parity, stop = new State
    idle.whenIsActive {
      when(tick && !line) { // Sample 0 of a start bit.
        rxTicks := 1
        rxBits := 0
        rxData := 0
        parityError := False
        goto(start)
      }
    }
    start.whenIsActive {
      when(decide) { when(vote) { goto(idle) } otherwise { goto(data) } } // A 1 is a glitch.
    }
    data.whenIsActive {
      when(decide) {
        rxData(rxBits) := vote
        rxBits := rxBits + 1
        when(rxBits === lastDataBit) { when(parityOn) { goto(parity) } otherwise { goto(stop) } }
      }
    }
    parity.whenIsActive {
      when(decide) {
        parityError := vote =/= parityBit(rxData)
        goto(stop)
      }
    }
    stop.whenIsActive { // The first stop bit completes the frame.
      when(decide) {
        rxFrame.valid := True
        goto(idle)
      }
    }
  }
  when(tick && !rxFsm.isActive(rxFsm.idle)) {
    rxTicks := rxTicks + 1
    when(rxTicks === 7 || rxTicks === 8) { samples := samples(0) ## line }
  }
  io.rx << rxFrame.queue(8, latency = 1)
  io.rxOverrun := RegNext(rxFrame.isStall) init False
  // END-CORE
}
// END-COMPONENT

/** uart_dut (../SPEC.md "Interface"): the UART with a port per field. */
case class UartDut() extends Component {
  setDefinitionName("uart_dut")
  val divisor = in(UInt(16 bits))
  val data_bits = in(UInt(4 bits))
  val parity = in(UartParityType())
  val stop_bits = in(UartStopType())
  val tx_valid, rxd, rx_ready = in(Bool())
  val tx_data = in(Bits(9 bits))
  val tx_ready, txd, rx_valid, rx_parity_error, rx_framing_error, rx_overrun = out(Bool())
  val rx_data = out(Bits(9 bits))
  val uart = Uart()
  uart.io.config.divisor := divisor
  uart.io.config.dataBits := data_bits
  uart.io.config.parity := parity
  uart.io.config.stop := stop_bits
  uart.io.tx.valid := tx_valid
  uart.io.tx.payload := tx_data
  tx_ready := uart.io.tx.ready
  txd := uart.io.txd
  uart.io.rxd := rxd
  rx_valid := uart.io.rx.valid
  rx_data := uart.io.rx.payload.data
  rx_parity_error := uart.io.rx.payload.parityError
  rx_framing_error := uart.io.rx.payload.framingError
  uart.io.rx.ready := rx_ready
  rx_overrun := uart.io.rxOverrun
}

object Main extends App {
  // Device.NONE: the default device marks async-read memories `ram_style = "distributed"` (for Vivado), which
  // makes Yosys's iCE40 mapping (no distributed RAM) fail.
  SpinalConfig(targetDirectory = args(0), genLineComments = true, device = Device.NONE,
    defaultConfigForClockDomains = ClockDomainConfig(resetKind = SYNC))
    .withoutEnumString()  // (Enum-name registers are for simulation only.)
    .generateVerilog(UartDut())
}

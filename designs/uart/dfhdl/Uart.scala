// The UART (../SPEC.md) in DFHDL, in its register-transfer (RT) domain: each direction is an RT `process` whose
// steps (`def Name: Step`) form a state machine; `onEntry` blocks act on the transition into a step, and the
// transmitter's idle step falls through to the next frame's start bit when a frame ends with the FIFO not empty.
// DFHDL has no FIFO library, so the FIFOs are a design of our own.
//> using scala 3.8.4
//> using dep io.github.dfianthdl::dfhdl::0.23.3
//> using plugin io.github.dfianthdl:::dfhdl-plugin:0.23.3
//> using mainClass UartDut

// BEGIN-COMPONENT
import dfhdl.*

class Fifo[T <: DFType](val entry: T, val DEPTH: Int <> CONST = 8) extends RTDesign:
  val push_valid = Bit   <> IN
  val push_ready = Bit   <> OUT
  val push_data  = entry <> IN
  val pop_valid  = Bit   <> OUT
  val pop_ready  = Bit   <> IN
  val pop_data   = entry <> OUT
  // BEGIN-CORE
  val AW     = clog2(DEPTH) // (DEPTH a power of 2.)
  val mem    = entry X DEPTH    <> VAR.REG
  val wr, rd = UInt(AW + 1)     <> VAR.REG init 0 // With a wrap bit, to tell full from empty.
  val empty  = wr == rd
  val full   = wr == (!rd(AW), rd(AW - 1, 0)).toBits.uint
  val push   = push_valid && !full
  val pop    = pop_ready && !empty
  push_ready := !full
  pop_valid  := !empty
  pop_data   := mem(rd(AW - 1, 0))
  if (push)
    mem(wr(AW - 1, 0)).din := push_data
    wr.din := wr + 1
  if (pop) rd.din := rd + 1
  // END-CORE
end Fifo

// BEGIN-CORE
case class RxFrame(data: Bits[9] <> VAL, parity_error: Bit <> VAL, framing_error: Bit <> VAL) extends Struct
// END-CORE

class Uart extends RTDesign:
  val divisor          = UInt(16) <> IN
  val data_bits        = UInt(4)  <> IN
  val parity           = UInt(2)  <> IN // 0: none, 1: even, 2: odd.
  val stop_bits        = Bit      <> IN
  val tx_valid         = Bit      <> IN
  val tx_data          = Bits(9)  <> IN
  val tx_ready         = Bit      <> OUT
  val txd              = Bit      <> OUT.REG init 1
  val rxd              = Bit      <> IN
  val rx_valid         = Bit      <> OUT
  val rx_data          = Bits(9)  <> OUT
  val rx_parity_error  = Bit      <> OUT
  val rx_framing_error = Bit      <> OUT
  val rx_ready         = Bit      <> IN
  val rx_overrun       = Bit      <> OUT.REG init 0
  // BEGIN-CORE
  val parity_on     = parity != 0
  val odd_parity    = parity == 2
  val last_data_bit = data_bits - 1

  // Baud ticks, every `divisor` cycles; a bit lasts 16 ticks.
  val prescaler = UInt(16) <> VAR.REG init 0
  val tick      = prescaler == divisor - 1
  if (tick) prescaler.din := 0
  else prescaler.din := prescaler + 1

  // Transmitter.
  val tx_fifo   = new Fifo(Bits(9))
  val tx_take   = Bit     <> VAR
  tx_take := 0
  val tx_ticks  = UInt(4) <> VAR.REG // Ticks into the current bit.
  val tx_shift  = Bits(9) <> VAR.REG // Data bits, the next to send in bit 0.
  val tx_bits   = UInt(4) <> VAR.REG // Data bits sent.
  val tx_parity = Bit     <> VAR.REG // Parity of the data bits sent (complemented for odd parity).
  val tx_bit_done = tick && tx_ticks == 15
  // END-CORE
  tx_fifo.push_valid <> tx_valid
  tx_fifo.push_data  <> tx_data
  tx_fifo.push_ready <> tx_ready
  tx_fifo.pop_ready  <> tx_take
  // BEGIN-CORE
  if (tick) tx_ticks.din := tx_ticks + 1
  val tx_fsm = process:
    def Idle: Step =
      def onEntry = txd.din := 1
      def fallThrough = tx_fifo.pop_valid // (Entered at a tick: the next frame starts back to back.)
      tx_ticks.din := tx_ticks // Held while idle (overriding the count above).
      if (tick && tx_fifo.pop_valid) NextStep else ThisStep
    def Start: Step =
      def onEntry = // Take the oldest entry.
        tx_take        := 1
        tx_shift.din   := tx_fifo.pop_data
        tx_bits.din    := 0
        tx_parity.din  := odd_parity
        tx_ticks.din   := 0
        txd.din        := 0
      if (tx_bit_done) NextStep else ThisStep
    def Data: Step =
      def onEntry = txd.din := tx_shift(0)
      if (tx_bit_done)
        tx_shift.din  := tx_shift >> 1
        tx_parity.din := tx_parity ^ tx_shift(0)
        tx_bits.din   := tx_bits + 1
        if (tx_bits != last_data_bit)
          txd.din := tx_shift(1)
          ThisStep
        else if (parity_on) NextStep
        else Stop
      else ThisStep
    def Parity: Step =
      def onEntry = txd.din := tx_parity ^ tx_shift(0)
      if (tx_bit_done) NextStep else ThisStep
    def Stop: Step =
      def onEntry = txd.din := 1
      if (tx_bit_done)
        if (stop_bits) NextStep else Idle
      else ThisStep
    def Stop2: Step =
      if (tx_bit_done) Idle else ThisStep
  end tx_fsm

  // Receiver. Each bit is decided at its sample 9, by majority with samples 7 and 8; the step is the bit being
  // decided.
  val line         = rxd.reg(2, init = 1) // Synchronizer.
  val rx_fifo      = new Fifo(RxFrame)
  val rx_put       = Bit     <> VAR
  rx_put := 0
  val rx_ticks     = UInt(4) <> VAR.REG // The next tick's sample number within the bit.
  val samples      = Bits(2) <> VAR.REG // Samples 7 and 8.
  val rx_word      = Bits(9) <> VAR.REG // Data bits.
  val rx_bits      = UInt(4) <> VAR.REG // Data bits received.
  val rx_parity    = Bit     <> VAR.REG // The parity bit expected for the data bits received.
  val parity_error = Bit     <> VAR.REG
  val vote   = samples(1) && samples(0) || samples(1) && line || samples(0) && line
  val decide = tick && rx_ticks == 9
  // END-CORE
  rx_fifo.push_valid <> rx_put
  rx_fifo.pop_ready  <> rx_ready
  rx_valid           <> rx_fifo.pop_valid
  rx_data            <> rx_fifo.pop_data.data
  rx_parity_error    <> rx_fifo.pop_data.parity_error
  rx_framing_error   <> rx_fifo.pop_data.framing_error
  // BEGIN-CORE
  rx_fifo.push_data <> RxFrame(rx_word, parity_error, !vote)
  if (tick)
    rx_ticks.din := rx_ticks + 1
    if (rx_ticks == 7 || rx_ticks == 8) samples.din := (samples(0), line).toBits
  val rx_fsm = process:
    def Idle: Step =
      rx_ticks.din := rx_ticks // Held while idle (overriding the count above).
      if (tick && !line) NextStep else ThisStep // Sample 0 of a start bit.
    def Start: Step =
      def onEntry =
        rx_ticks.din     := 1
        rx_word.din      := all(0)
        rx_bits.din      := 0
        rx_parity.din    := odd_parity
        parity_error.din := 0
      if (decide)
        if (!vote) NextStep else Idle // A 1 is a glitch. (`if (vote) Idle else NextStep` crashes the compiler.)
      else ThisStep
    def Data: Step =
      if (decide)
        rx_word(rx_bits).din := vote
        rx_parity.din := rx_parity ^ vote
        rx_bits.din   := rx_bits + 1
        if (rx_bits != last_data_bit) ThisStep
        else if (parity_on) NextStep
        else Stop
      else ThisStep
    def Parity: Step =
      if (decide)
        parity_error.din := vote != rx_parity
        NextStep
      else ThisStep
    def Stop: Step = // The first stop bit completes the frame.
      if (decide)
        rx_put := 1
        Idle
      else ThisStep
  end rx_fsm
  rx_overrun.din := rx_put && !rx_fifo.push_ready
  // END-CORE
end Uart
// END-COMPONENT

import dfhdl.hw.constraints.timing

/** uart_dut (../SPEC.md "Interface"): the UART, its reset port named `reset`. */
@hw.annotation.top @hw.annotation.setName("uart_dut") @timing.reset(portName = "reset")
class UartDut extends Uart

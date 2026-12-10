// The UART (../SPEC.md) in Bluespec SystemVerilog: library FIFOs (mkSizedFIFOF) exposed as Put/GetS, and a state
// machine per direction (a Phase register) stepped by rules guarded by the prescaler's tick, the style of Bluespec's
// own RS232 library (bsc-contrib). (StmtFSM, the sequential alternative: see the toolchain README.)
package Uart;

import Clocks::*;
// BEGIN-COMPONENT
import FIFO::*;
import FIFOF::*;
import GetPut::*;
import DReg::*;

// BEGIN-CORE
typedef enum {NoParity, Even, Odd} Parity deriving (Bits, Eq);
typedef struct {UInt#(16) divisor; UInt#(4) dataBits; Parity parity; Bool twoStopBits;} Config deriving (Bits);
typedef struct {Bool framingError; Bool parityError; Bit#(9) data;} RxFrame deriving (Bits);
typedef enum {Idle, Start, Data, ParityBit, Stop} Phase deriving (Bits, Eq);  // The frame bit being sent/received.
// END-CORE

interface Uart;
   interface Put#(Bit#(9)) tx;  // Ready (RDY) when the FIFO isn't full.
   (* always_ready *) method Bit#(1) txd;
   (* always_ready, always_enabled *) method Action rxd(Bit#(1) b);
   interface GetS#(RxFrame) rx;  // Valid (first's RDY) when the FIFO isn't empty.
   (* always_ready *) method Bool rxOverrun;
endinterface

(* synthesize *)
module mkUart#(Config cfg)(Uart);
   // BEGIN-CORE
   Reg#(UInt#(16)) prescaler <- mkReg(0);
   Bool tick = prescaler == cfg.divisor - 1;

   rule count;
      prescaler <= tick ? 0 : prescaler + 1;
   endrule

   function Bit#(1) parityOf(Bit#(9) d) = reduceXor(d & ~('1 << cfg.dataBits)) ^ pack(cfg.parity == Odd);

   // Transmitter.
   FIFOF#(Bit#(9)) txq <- mkSizedFIFOF(8);
   Reg#(Phase) txPhase <- mkReg(Idle);
   Reg#(Bit#(1)) txBit <- mkReg(1);
   Reg#(UInt#(4)) txTicks <- mkRegU;  // Ticks into the bit, less 1.
   Reg#(UInt#(4)) txLeft <- mkRegU;  // Data or stop bits left after this one.
   Reg#(Bit#(9)) txShift <- mkRegU;  // Data bits not yet sent.
   Reg#(Bit#(1)) txParity <- mkRegU;
   Bool bitEnd = txTicks == 15;

   // Start a frame when idle, or back to back at the end of the last stop bit (taking priority over txStep).
   (* descending_urgency = "txLoad, txStep" *)
   rule txLoad (tick && (txPhase == Idle || txPhase == Stop && txLeft == 0 && bitEnd));
      let d = txq.first;
      txq.deq;
      txPhase <= Start;
      txBit <= 0;
      txTicks <= 0;
      txShift <= d;
      txParity <= parityOf(d);
   endrule

   rule txStep (tick && txPhase != Idle);
      Action stop = action
         txPhase <= Stop;
         txBit <= 1;
         txLeft <= cfg.twoStopBits ? 1 : 0;
      endaction;
      Action sendData = action
         txBit <= txShift[0];
         txShift <= txShift >> 1;
      endaction;
      txTicks <= txTicks + 1;
      if (bitEnd) case (txPhase)
         Start: begin
            txPhase <= Data;
            txLeft <= cfg.dataBits - 1;
            sendData;
         end
         Data:
            if (txLeft != 0) begin
               txLeft <= txLeft - 1;
               sendData;
            end else if (cfg.parity != NoParity) begin
               txPhase <= ParityBit;
               txBit <= txParity;
            end else stop;
         ParityBit: stop;
         Stop:
            if (txLeft != 0) txLeft <= txLeft - 1;
            else txPhase <= Idle;
      endcase
   endrule

   // Receiver.
   Reg#(Bit#(1)) rxSync <- mkReg(1);
   Reg#(Bit#(1)) line <- mkReg(1);
   FIFOF#(RxFrame) rxq <- mkSizedFIFOF(8);
   Reg#(Phase) rxPhase <- mkReg(Idle);
   Reg#(UInt#(4)) rxSample <- mkRegU;  // The last tick's sample of the bit.
   Reg#(Bit#(2)) rxVotes <- mkRegU;  // The line at samples 7 and 8.
   Reg#(UInt#(4)) rxCount <- mkRegU;  // Data bits received.
   Reg#(Bit#(9)) rxData <- mkRegU;
   Reg#(Bool) rxParityError <- mkRegU;
   Reg#(Bool) overrun <- mkDReg(False);
   UInt#(4) sample = rxSample + 1;
   Bit#(1) vote = rxVotes[1] & rxVotes[0] | rxVotes[1] & line | rxVotes[0] & line;  // Samples 7, 8 and 9.
   Bool rxDone = tick && rxPhase == Stop && sample == 9;

   rule synchronize;
      line <= rxSync;
   endrule

   rule rxStep (tick);
      rxSample <= rxPhase == Idle ? 0 : sample;
      if (sample == 7 || sample == 8) rxVotes <= {rxVotes[0], line};
      if (rxPhase == Idle) begin
         if (line == 0) rxPhase <= Start;
      end else if (sample == 9) case (rxPhase)
         Start:
            if (vote == 1) rxPhase <= Idle;  // A glitch.
            else begin
               rxPhase <= Data;
               rxCount <= 0;
               rxData <= 0;
               rxParityError <= False;
            end
         Data: begin
            rxData[rxCount] <= vote;
            rxCount <= rxCount + 1;
            if (rxCount + 1 == cfg.dataBits) rxPhase <= cfg.parity == NoParity ? Stop : ParityBit;
         end
         ParityBit: begin
            rxParityError <= vote != parityOf(rxData);
            rxPhase <= Stop;
         end
         Stop: rxPhase <= Idle;
      endcase
   endrule

   rule rxStore (rxDone);  // (Only if the FIFO isn't full: enq's implicit condition.)
      rxq.enq(RxFrame {framingError: vote == 0, parityError: rxParityError, data: rxData});
   endrule

   rule rxDrop (rxDone && !rxq.notFull);
      overrun <= True;
   endrule
   // END-CORE

   interface tx = toPut(txq);
   method txd = txBit;
   method Action rxd(Bit#(1) b);
      rxSync <= b;
   endmethod
   interface rx = fifoToGetS(fifofToFifo(rxq));
   method rxOverrun = overrun;
endmodule
// END-COMPONENT

// The spec's ports: always-enabled methods, and the configuration as module arguments (each becomes an input port).
interface UartDut;
   (* prefix = "" *) method Action put(Bool tx_valid, Bit#(9) tx_data, Bool rx_ready);
   (* prefix = "" *) method Action line(Bit#(1) rxd);  // (Not put's: the UART runs rx's deq before rxd.)
   method Bool tx_ready;
   method Bit#(1) txd;
   method Bool rx_valid;
   method Bit#(9) rx_data;
   method Bool rx_parity_error;
   method Bool rx_framing_error;
   method Bool rx_overrun;
endinterface

// reset is active high, and BSV's resets active low (unless the Verilog defines BSV_POSITIVE_RESET): invert it.
// (-no-aggressive-conditions: see mkUartDut.)
(* synthesize, always_ready, always_enabled, default_clock_osc = "clk", default_reset = "reset",
   options = "-no-aggressive-conditions" *)
module uart_dut#(UInt#(16) divisor, UInt#(4) data_bits, Parity parity, Bool stop_bits)(UartDut);
   Reset reset <- exposeCurrentReset;
   Reset rst <- mkResetInverter(reset);
   Config cfg = Config {divisor: divisor, dataBits: data_bits, parity: parity, twoStopBits: stop_bits};
   UartDut dut <- mkUartDut(cfg, reset_by rst);
   return dut;
endmodule

// The UART's guarded methods as valid/ready signals, from rules that fire when the methods are ready. (send calls put
// conditionally, so put's implicit condition guards the whole rule only with -no-aggressive-conditions: bsc's
// default, -aggressive-conditions, would fire it whenever ! txValid too.)
module mkUartDut#(Config cfg)(UartDut);
   Uart uart <- mkUart(cfg);
   Wire#(Bool) txValid <- mkBypassWire;
   Wire#(Bit#(9)) txData <- mkBypassWire;
   Wire#(Bool) rxReady <- mkBypassWire;
   PulseWire txReady <- mkPulseWire;
   RWire#(RxFrame) rxFrame <- mkRWire;

   rule send;
      txReady.send;
      if (txValid) uart.tx.put(txData);
   endrule
   rule peek;
      rxFrame.wset(uart.rx.first);
   endrule
   rule receive (rxReady);
      uart.rx.deq;
   endrule
   RxFrame frame = validValue(rxFrame.wget);

   method Action put(Bool tx_valid, Bit#(9) tx_data, Bool rx_ready);
      txValid <= tx_valid;
      txData <= tx_data;
      rxReady <= rx_ready;
   endmethod
   method Action line(Bit#(1) rxd) = uart.rxd(rxd);
   method tx_ready = txReady;
   method txd = uart.txd;
   method rx_valid = isValid(rxFrame.wget);
   method rx_data = frame.data;
   method rx_parity_error = frame.parityError;
   method rx_framing_error = frame.framingError;
   method rx_overrun = uart.rxOverrun;
endmodule

endpackage

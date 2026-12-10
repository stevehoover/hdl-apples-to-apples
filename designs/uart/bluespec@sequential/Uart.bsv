// The UART (../SPEC.md, "Variants": @sequential) in Bluespec SystemVerilog's sequential style: each direction is a
// StmtFSM (seq, while, if, and actions guarded by await(tick)) looping forever in mkAutoFSM, with library FIFOs
// (mkSizedFIFOF) exposed as Put/GetS. Rules remain for what runs every cycle beside the FSMs: the prescaler (the time
// base both FSMs await) and the receiver's synchronizer.
package Uart;

import Clocks::*;
// BEGIN-COMPONENT
import FIFOF::*;
import GetPut::*;
import DReg::*;
import StmtFSM::*;

// BEGIN-CORE
typedef enum {NoParity, Even, Odd} Parity deriving (Bits, Eq);
typedef struct {UInt#(16) divisor; UInt#(4) dataBits; Parity parity; Bool twoStopBits;} Config deriving (Bits);
typedef struct {Bool framingError; Bool parityError; Bit#(9) data;} RxFrame deriving (Bits);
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

   // Every FSM action awaits a tick, so each takes one tick (loops and branches take none). The waits count ticks in
   // registers (not repeat: see the toolchain README).
   function Bit#(1) parityOf(Bit#(9) d) = reduceXor(d & ~('1 << cfg.dataBits)) ^ pack(cfg.parity == Odd);

   // Transmitter.
   FIFOF#(Bit#(9)) txq <- mkSizedFIFOF(8);
   Reg#(Bit#(1)) txBit <- mkReg(1);
   Reg#(Bit#(9)) txData <- mkRegU;  // Data bits not yet sent.
   Reg#(UInt#(4)) txCount <- mkRegU;  // Data bits sent.
   Reg#(Bit#(1)) txParity <- mkRegU;
   Reg#(UInt#(4)) txTicks <- mkRegU;  // Ticks left in the bit.

   // A bit, for 16 ticks from the tick at which `a` starts it.
   function Stmt send(Action a) = seq
      action await(tick); a; txTicks <= 15; endaction
      while (txTicks != 0) action await(tick); txTicks <= txTicks - 1; endaction
   endseq;

   mkAutoFSM(seq while (True) seq
      send(action  // The start bit, once there's an entry to send.
         txq.deq;
         txBit <= 0;
         txData <= txq.first;
         txCount <= 0;
         txParity <= parityOf(txq.first);
      endaction);
      while (txCount != cfg.dataBits) send(action
         txBit <= txData[0];
         txData <= txData >> 1;
         txCount <= txCount + 1;
      endaction);
      if (cfg.parity != NoParity) send(action txBit <= txParity; endaction);
      send(action txBit <= 1; endaction);
      if (cfg.twoStopBits) send(noAction);
   endseq endseq);

   // Receiver.
   Reg#(Bit#(1)) rxSync <- mkReg(1);
   Reg#(Bit#(1)) line <- mkReg(1);
   FIFOF#(RxFrame) rxq <- mkSizedFIFOF(8);
   Reg#(UInt#(4)) rxTicks <- mkRegU;  // Ticks to the bit's sample 9.
   Reg#(Bit#(2)) rxVotes <- mkRegU;  // The line at the last two ticks (samples 7 and 8, at sample 9).
   Reg#(Bool) rxGlitch <- mkRegU;
   Reg#(UInt#(4)) rxCount <- mkRegU;  // Data bits received.
   Reg#(Bit#(9)) rxData <- mkRegU;
   Reg#(Bool) rxParityError <- mkRegU;
   Reg#(Bool) overrun <- mkDReg(False);
   Bit#(1) vote = rxVotes[1] & rxVotes[0] | rxVotes[1] & line | rxVotes[0] & line;  // Samples 7, 8 and 9.

   rule synchronize;
      line <= rxSync;
   endrule

   // A bit: `got` decides it at its sample 9 (with `vote`).
   function Stmt receive(Action got) = seq
      while (rxTicks != 0) action await(tick); rxTicks <= rxTicks - 1; rxVotes <= {rxVotes[0], line}; endaction
      action await(tick); got; rxTicks <= 15; endaction
   endseq;

   mkAutoFSM(seq while (True) seq
      action await(tick && line == 0); rxTicks <= 8; endaction  // Sample 0 of a start bit.
      receive(action
         rxGlitch <= vote == 1;
         rxCount <= 0;
         rxData <= 0;
         rxParityError <= False;
      endaction);
      if (!rxGlitch) seq
         while (rxCount != cfg.dataBits) receive(action
            rxData[rxCount] <= vote;
            rxCount <= rxCount + 1;
         endaction);
         if (cfg.parity != NoParity) receive(action rxParityError <= vote != parityOf(rxData); endaction);
         receive(action  // The first stop bit: the frame is complete.
            let frame = RxFrame {framingError: vote == 0, parityError: rxParityError, data: rxData};
            if (rxq.notFull) rxq.enq(frame);
            else overrun <= True;
         endaction);
      endseq
   endseq endseq);
   // END-CORE

   interface tx = toPut(txq);
   method txd = txBit;
   method Action rxd(Bit#(1) b);
      rxSync <= b;
   endmethod
   interface GetS rx;  // (Not fifoToGetS(fifofToFifo(rxq)): its deq conflicts with the FSM's enq when not full.)
      method first = rxq.first;
      method deq = rxq.deq;
   endinterface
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

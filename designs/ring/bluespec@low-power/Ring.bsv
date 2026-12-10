// The ring (../SPEC.md) in Bluespec SystemVerilog, low-power (@low-power): each packet register is clocked by its own
// gated clock (a Clock in the default clock's family), enabled only when the stop forwards a packet. The library's
// mkGatedClock can't do this: its gate condition is registered, so setGateCond takes effect the next cycle. So the
// gate is a clock-gate cell (ClockGate.v), imported with import "BVI" as a clock-producing module.
package Ring;

import Clocks::*;
// BEGIN-COMPONENT
import Vector::*;
import GetPut::*;

// BEGIN-CORE
typedef struct {UInt#(TLog#(n)) dest; Bit#(w) data;} Packet#(numeric type n, numeric type w) deriving (Bits);
// END-CORE

interface Ring#(numeric type n, numeric type w);
   interface Vector#(n, Put#(Packet#(n, w))) in;  // Ready (RDY) when the ring leaves a slot free.
   interface Vector#(n, ReadOnly#(Bit#(w))) out;  // Valid (RDY) when a packet exits.
endinterface

// A clock gate: new_clk is the current clock, gated this cycle by the condition set this cycle (which must be set
// every cycle). Like the library's GatedClockIfc, but with a same-cycle gate.
interface ClockGate;
   method Action setGateCond(Bool gate);
   interface Clock new_clk;
endinterface

import "BVI" ClockGate =
module mkClockGate(ClockGate);
   default_clock clk(CLK, (*unused*) CLK_GATE);
   default_reset no_reset;
   method setGateCond(EN) enable((*inhigh*) EN_setGateCond);
   // The gate isn't exported (so bsc takes it as always on, and doesn't gate rules writing registers on new_clk):
   // registers on new_clk just miss the writes of cycles the gate is off.
   output_clock new_clk(GCLK);
   ancestor(new_clk, clk);
   schedule setGateCond C setGateCond;
endmodule

module mkRing(Ring#(n, w));
   // BEGIN-CORE
   Vector#(n, Reg#(Bool)) ringValid <- replicateM(mkReg(False));  // Written by each stop, for the next.
   Vector#(n, ClockGate) gate <- replicateM(mkClockGate);
   Vector#(n, Reg#(Packet#(n, w))) ringPkt = newVector;
   for (Integer i = 0; i < valueOf(n); i = i + 1)
      ringPkt[i] <- mkRegU(clocked_by gate[i].new_clk);
   Vector#(n, RWire#(Packet#(n, w))) inPkt <- replicateM(mkRWire);

   function Integer up(Integer i) = (i + valueOf(n) - 1) % valueOf(n);
   // The packet at stop i this cycle, if any: from upstream, else from the input.
   function Maybe#(Packet#(n, w)) here(Integer i) = ringValid[up(i)] ? tagged Valid ringPkt[up(i)] : inPkt[i].wget;
   function Bool exits(Integer i) = isValid(here(i)) && validValue(here(i)).dest == fromInteger(i);

   rule advance;
      for (Integer i = 0; i < valueOf(n); i = i + 1) begin
         ringValid[i] <= isValid(here(i)) && !exits(i);
         gate[i].setGateCond(isValid(here(i)) && !exits(i));
         ringPkt[i] <= validValue(here(i));
      end
   endrule

   function Put#(Packet#(n, w)) inPort(Integer i) = (interface Put;
      method Action put(Packet#(n, w) p) if (!ringValid[up(i)]);
         inPkt[i].wset(p);
      endmethod
   endinterface);
   // END-CORE
   function ReadOnly#(Bit#(w)) outPort(Integer i) = (interface ReadOnly;
      method Bit#(w) _read if (exits(i)) = validValue(here(i)).data;
   endinterface);
   interface in = genWith(inPort);
   interface out = genWith(outPort);
endmodule

// END-COMPONENT

// The spec's ports, as always-enabled methods (vectors pack element 0 in the LSBs).
interface RingDut;
   (* prefix = "" *)
   method Action put(Vector#(4, Bool) in_valid, Vector#(4, UInt#(2)) in_dest, Vector#(4, Bit#(16)) in_data);
   method Vector#(4, Bool) in_ready;
   method Vector#(4, Bool) out_valid;
   method Vector#(4, Bit#(16)) out_data;
endinterface

// reset is active high, and BSV's resets active low (unless the Verilog defines BSV_POSITIVE_RESET): invert it.
// (-no-aggressive-conditions: see mkRingDut.)
(* synthesize, always_ready, always_enabled, default_clock_osc = "clk", default_reset = "reset",
   options = "-no-aggressive-conditions" *)
module ring_dut(RingDut);
   Reset reset <- exposeCurrentReset;
   Reset rst <- mkResetInverter(reset);
   RingDut dut <- mkRingDut(reset_by rst);
   return dut;
endmodule

// The ring's guarded methods as valid/ready signals, from rules that fire when the methods are ready. (feed calls put
// conditionally, so put's implicit condition guards the whole rule only with -no-aggressive-conditions: bsc's
// default, -aggressive-conditions, would fire it whenever ! valid[i] too.)
module mkRingDut(RingDut);
   Ring#(4, 16) ring <- mkRing;
   Wire#(Vector#(4, Bool)) valid <- mkBypassWire;
   Wire#(Vector#(4, UInt#(2))) dest <- mkBypassWire;
   Wire#(Vector#(4, Bit#(16))) data <- mkBypassWire;
   Vector#(4, PulseWire) ready <- replicateM(mkPulseWire);
   Vector#(4, RWire#(Bit#(16))) out <- replicateM(mkRWire);
   for (Integer i = 0; i < 4; i = i + 1) begin
      rule feed;
         ready[i].send;
         if (valid[i]) ring.in[i].put(Packet {dest: dest[i], data: data[i]});
      endrule
      rule drain;
         out[i].wset(ring.out[i]);
      endrule
   end
   function Bool sent(PulseWire w) = w;
   function Maybe#(Bit#(16)) wget(RWire#(Bit#(16)) w) = w.wget;

   method Action put(Vector#(4, Bool) in_valid, Vector#(4, UInt#(2)) in_dest, Vector#(4, Bit#(16)) in_data);
      valid <= in_valid;
      dest <= in_dest;
      data <= in_data;
   endmethod
   method in_ready = map(sent, ready);
   method out_valid = map(isValid, map(wget, out));
   method out_data = map(validValue, map(wget, out));
endmodule

endpackage

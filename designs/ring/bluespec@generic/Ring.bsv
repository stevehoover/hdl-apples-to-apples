// The ring (../SPEC.md) in Bluespec SystemVerilog, as a module polymorphic in the payload type t (mkRing), and
// ring_dut, the module the testbench instantiates.
package Ring;

import Clocks::*;
// BEGIN-COMPONENT
import Vector::*;
import GetPut::*;

// BEGIN-CORE
typedef struct {UInt#(TLog#(n)) dest; t payload;} Packet#(numeric type n, type t) deriving (Bits);
// END-CORE

interface Ring#(numeric type n, type t);
   interface Vector#(n, Put#(Packet#(n, t))) in;  // Ready (RDY) when the ring leaves a slot free.
   interface Vector#(n, ReadOnly#(t)) out;        // Valid (RDY) when a packet exits.
endinterface

module mkRing(Ring#(n, t)) provisos (Bits#(t, tSz));
   // BEGIN-CORE
   Vector#(n, Reg#(Bool)) ringValid <- replicateM(mkReg(False));  // Written by each stop, for the next.
   Vector#(n, Reg#(Packet#(n, t))) ringPkt <- replicateM(mkRegU);
   Vector#(n, RWire#(Packet#(n, t))) inPkt <- replicateM(mkRWire);

   function Integer up(Integer i) = (i + valueOf(n) - 1) % valueOf(n);
   // The packet at stop i this cycle, if any: from upstream, else from the input.
   function Maybe#(Packet#(n, t)) here(Integer i) = ringValid[up(i)] ? tagged Valid ringPkt[up(i)] : inPkt[i].wget;
   function Bool exits(Integer i) = isValid(here(i)) && validValue(here(i)).dest == fromInteger(i);

   rule advance;
      for (Integer i = 0; i < valueOf(n); i = i + 1) begin
         ringValid[i] <= isValid(here(i)) && !exits(i);
         ringPkt[i] <= validValue(here(i));
      end
   endrule

   function Put#(Packet#(n, t)) inPort(Integer i) = (interface Put;
      method Action put(Packet#(n, t) p) if (!ringValid[up(i)]);
         inPkt[i].wset(p);
      endmethod
   endinterface);
   // END-CORE
   function ReadOnly#(t) outPort(Integer i) = (interface ReadOnly;
      method t _read if (exits(i)) = validValue(here(i)).payload;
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
   Ring#(4, Bit#(16)) ring <- mkRing;
   Wire#(Vector#(4, Bool)) valid <- mkBypassWire;
   Wire#(Vector#(4, UInt#(2))) dest <- mkBypassWire;
   Wire#(Vector#(4, Bit#(16))) data <- mkBypassWire;
   Vector#(4, PulseWire) ready <- replicateM(mkPulseWire);
   Vector#(4, RWire#(Bit#(16))) out <- replicateM(mkRWire);
   for (Integer i = 0; i < 4; i = i + 1) begin
      rule feed;
         ready[i].send;
         if (valid[i]) ring.in[i].put(Packet {dest: dest[i], payload: data[i]});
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

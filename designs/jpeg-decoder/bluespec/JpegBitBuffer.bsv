// core_jpeg's jpeg_bitbuffer in Bluespec SystemVerilog: the scan's bytes (jpeg_input's data stream, which it takes as
// an argument and accepts from) into an eight-byte circular buffer, and its next 32 bits out, from any bit position:
// the decoder consumes a Huffman code and its coefficient's bits (up to 31) at once. Output is valid with at least 32
// bits buffered, or any after the scan's end. An image start empties it.
package JpegBitBuffer;

// BEGIN-COMPONENT
import Vector::*;
import JpegInput::*;

// BEGIN-CORE
// BEGIN-STITCH
interface BitBuffer;
   method Bool valid;
   method Bit#(32) data;               // The next 32 bits, the first in bit 31.
   method Action pop(Bit#(6) n);       // Bits consumed (when valid).
endinterface

module mkBitBuffer#(ImageOut img, ByteOut in)(BitBuffer);
   Wire#(Bit#(6)) popBits <- mkDWire(0);
   // END-STITCH
   Vector#(8, Reg#(Bit#(8))) ram <- replicateM(mkRegU);
   Reg#(Bit#(6)) wrPtr <- mkReg(0);  // In bits: byte [5:3], bit [2:0].
   Reg#(Bit#(6)) rdPtr <- mkReg(0);
   Reg#(Bit#(7)) count <- mkReg(0);  // Bits buffered.
   Reg#(Bool) drain <- mkReg(False);  // The scan has ended.

   Bool accept = count <= 56;
   Bool push = in.valid_o && accept;
   Bool outValid = count >= 32 || drain && count != 0;
   Bool popped = outValid && popBits != 0;
   rule update;
      in.accept(accept);
      if (img.start_o) begin
         wrPtr <= 0;
         rdPtr <= 0;
         count <= 0;
         drain <= False;
      end else begin
         if (push) begin
            ram[wrPtr[5:3]] <= in.data_o;
            wrPtr <= wrPtr + 8;
         end
         if (popped) rdPtr <= rdPtr + popBits;
         if (push || popped) count <= count + (push ? 8 : 0) - (popped ? zeroExtend(popBits) : 0);
         if (in.last_o) drain <= True;
      end
   endrule

   // The five bytes from the read pointer's, shifted to its bit.
   function Bit#(8) at(Integer k) = ram[rdPtr[5:3] + fromInteger(k)];
   Bit#(40) aligned = {at(0), at(1), at(2), at(3), at(4)} << rdPtr[2:0];

   method valid = outValid;
   method data = aligned[39:8];
   // BEGIN-STITCH
   method pop = popBits._write;
   // END-STITCH
endmodule
// END-CORE
// END-COMPONENT

endpackage

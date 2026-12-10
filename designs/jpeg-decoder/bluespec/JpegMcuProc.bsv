// core_jpeg's jpeg_mcu_proc and jpeg_mcu_id in Bluespec SystemVerilog: Huffman decoding of the scan, block by block,
// from the bit buffer into the dequantizer, the modules it takes as arguments. A block starts when the dequantizer has
// space for it; then for each code: fetch (the bit buffer's next 32 bits), look the code up in its table (the Dht, a
// cycle), and output its coefficient, popping the code and the coefficient's bits. The first code is the DC difference
// from the component's previous DC; the rest are AC coefficients after runs of zeros, to the end of the block.
// mkMcuId gives each block's id; after the image's last block, end-of-image blocks follow.
package JpegMcuProc;

// BEGIN-COMPONENT
import Vector::*;
import JpegInput::*;
import JpegOutput::*;
import JpegBitBuffer::*;
import JpegDht::*;
import JpegDqt::*;

// BEGIN-CORE
// The kind (Y, Cb, Cr) and position of each block, in the scan's order of blocks within MCUs (monochrome: Y; 4:4:4:
// Y Cb Cr; 4:2:0: four Y blocks, a 2x2 square, then Cb and Cr), and the end of the image: the block after the last
// row's last MCU, for which it reports an end-of-image (EOI) block.
// BEGIN-STITCH
interface McuId;
   method Action startBlock;
   method Action endBlock;
   method BlockId id;
   method Bool endOfImage;
endinterface

module mkMcuId#(ImageOut img)(McuId);
   PulseWire starting <- mkPulseWire;
   PulseWire ending <- mkPulseWire;
   // END-STITCH
   Mode mode = unpack(img.mode_o);

   // The block's kind, and in 4:2:0 its index in the MCU (0-3: Y, 4: Cb, 5: Cr).
   Reg#(Kind) kind <- mkReg(Y);
   Reg#(Bit#(3)) mcuIdx <- mkReg(0);

   // The block's position. Monochrome and 4:4:4 step a block at a time (at the end of an MCU's last block); 4:2:0
   // places each Y block in its MCU's 2x2 square as it starts, from yCount (the Y blocks started in the MCU row, four
   // per MCU) and mcuRow (the MCU row's top block row). The image ends at the end of the last block row (in 4:2:0,
   // as the last MCU's Cr block starts).
   Reg#(Bit#(16)) blockX <- mkReg(0);
   Reg#(Bit#(16)) blockY <- mkReg(0);
   Reg#(Bit#(16)) yCount <- mkReg(0);
   Reg#(Bit#(16)) mcuRow <- mkReg(0);
   Reg#(Bool) eoi <- mkReg(False);
   Bit#(16) blocksX = (img.width_o + 7) >> 3;  // Blocks across.
   Bit#(16) nextX = blockX + 1;
   Bit#(16) yNext = yCount + 1;
   Bool rowEnd = nextX == blocksX;
   Bool mcuRowEnd = yNext == 2 * blocksX;

   rule update;  // (One rule: the kind and the position each read the other's state.)
      if (img.start_o) begin
         kind <= Y;
         mcuIdx <= 0;
      end else if (starting && eoi) begin
         kind <= Eoi;
         mcuIdx <= 0;
      end else if (mode == Monochrome) kind <= Y;
      else if (mode == YCbCr444 && ending) kind <= kind == Cr ? Y : unpack(pack(kind) + 1);
      else if (mode == YCbCr420 && ending) begin
         mcuIdx <= mcuIdx == 5 ? 0 : mcuIdx + 1;
         kind <= mcuIdx == 3 ? Cb : mcuIdx == 4 ? Cr : Y;
      end

      if (img.start_o) begin
         blockX <= 0;
         blockY <= 0;
         yCount <= 0;
         mcuRow <= 0;
         eoi <= False;
      end else if (ending && (mode == Monochrome || mode == YCbCr444 && kind == Cr)) begin
         blockX <= rowEnd ? 0 : nextX;
         if (rowEnd) blockY <= blockY + 1;
         if (img.end_o && rowEnd) eoi <= True;
      end else if (starting && mode == YCbCr420 && kind == Y) begin
         blockX <= zeroExtend({yCount[15:2], mcuIdx[0]});
         blockY <= mcuRow + zeroExtend(mcuIdx[1]);
         if (mcuIdx < 4) begin
            yCount <= mcuRowEnd ? 0 : yNext;
            if (mcuRowEnd) mcuRow <= mcuRow + 2;
         end
      end else if (starting && mode == YCbCr420 && kind == Cr && img.end_o && rowEnd) eoi <= True;
   endrule

   // BEGIN-STITCH
   method startBlock = starting.send;
   method endBlock = ending.send;
   // END-STITCH
   method id = BlockId {kind: kind, y: blockY[13:0], x: blockX};
   // BEGIN-STITCH
   method endOfImage = eoi;
   // END-STITCH
endmodule

typedef enum {Idle, Fetch, Lookup, Output, EndBlock, EndImage} State deriving (Bits, Eq);

// BEGIN-STITCH
module mkMcuProc#(ImageOut img, BitBuffer bits, Dht dht, CoeffSink out)(Empty);
   McuId ids <- mkMcuId(img);
   // END-STITCH
   Reg#(State) state <- mkReg(Idle);
   Reg#(Bool) first <- mkReg(True);       // The block's first code (the DC's) is next.
   Reg#(UInt#(7)) coeffIdx <- mkReg(0);  // The next coefficient's (64 at the block's end; at most 79).
   Kind kind = ids.id.kind;

   // The lookup: the code's length and symbol (run of zeros [7:4], coefficient size in bits [3:0]), and the 16 bits
   // after the code.
   Reg#(Bit#(5)) width <- mkRegU;
   Reg#(Bit#(8)) symbol <- mkRegU;
   Reg#(Bit#(16)) rest <- mkRegU;
   Bit#(5) size = zeroExtend(symbol[3:0]);

   // The coefficient: its size's bits, sign-extended as T.81 F.2.2.1's EXTEND does (a leading 0 is negative); a DC
   // coefficient's added to its component's previous DC (reset at each image's start).
   function Int#(16) extend(Bit#(16) v, Bit#(5) n) = unpack(n != 0 && v[n - 1] == 0 ? v - (1 << n) + 1 : v);
   Reg#(Int#(16)) coeff <- mkRegU;
   Reg#(Int#(16)) dc <- mkRegU;
   Vector#(3, Reg#(Int#(16))) dcPred <- replicateM(mkRegU);
   Int#(16) value = extend(rest >> (16 - size), size) + (coeffIdx == 0 ? dcPred[pack(kind)] : 0);

   // Output, the cycle after Output (an EOB code's: not valid), or each cycle of an end-of-image block.
   Reg#(Bool) push <- mkReg(False);

   // The sequence: a block's codes, or after the image's last block, end-of-image blocks (until the image ends).
   Bool start = state == Idle && out.blkSpace && (ids.endOfImage || bits.valid);
   rule decode;  // (One rule: the sequence, the coefficient index and the lookup each read another's state.)
      // BEGIN-STITCH
      if (start) ids.startBlock;
      if (state == EndBlock) ids.endBlock;
      // END-STITCH
      if (img.start_o) state <= Idle;
      else case (state)
         Idle: if (start) state <= ids.endOfImage ? EndImage : Fetch;
         Fetch: if (coeffIdx >= 63) state <= EndBlock;
                else if (bits.valid) state <= Lookup;
         Lookup: if (dht.valid) state <= Output;
         Output: state <= Fetch;
         EndBlock: state <= Idle;
         EndImage: if (!img.end_o) state <= Idle;
      endcase
      if (state == Idle) first <= True;
      else if (state == Output) first <= False;

      if (state == Fetch && bits.valid) dht.lookup({pack(kind != Y), pack(!first)}, bits.data[31:16]);
      if (state == Lookup && dht.valid) begin
         width <= dht.width;
         symbol <= dht.value;
         rest <= truncate(bits.data >> (16 - dht.width));
      end
      if (state == Output) bits.pop(zeroExtend(width) + zeroExtend(size));

      if (state == Output) coeff <= value;
      if (state == Output && coeffIdx == 0) dc <= value;
      if (img.start_o) writeVReg(dcPred, replicate(0));
      else if (state == EndBlock) dcPred[pack(kind)] <= dc;

      // The coefficient index: a step per code after the DC's, plus an AC code's run of zeros (ZRL, F0: 15 and its
      // own step), or to 64 at an end of block (EOB, 00).
      if (img.start_o || state == EndBlock) coeffIdx <= 0;
      else if (state == Fetch && !first && bits.valid) coeffIdx <= coeffIdx + 1;
      else if (state == Output && coeffIdx != 0)
         coeffIdx <= symbol == 0 ? 64 : coeffIdx + unpack(zeroExtend(symbol[7:4]));

      push <= state == Output || state == EndImage;
      if (push && coeffIdx < 64) out.put(Coeff {data: coeff, idx: truncate(pack(coeffIdx)), id: ids.id});
      if (state == EndBlock || state == EndImage && push) out.eob;
   endrule
endmodule
// END-CORE
// END-COMPONENT

endpackage

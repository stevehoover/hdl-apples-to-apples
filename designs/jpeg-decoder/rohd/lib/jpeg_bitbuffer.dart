// core_jpeg's jpeg_bitbuffer in ROHD: the scan's bytes into an eight-byte circular buffer, and its next 32 bits out,
// from any bit position: the decoder consumes a Huffman code and its coefficient's bits (up to 31) at once. Output is
// valid with at least 32 bits buffered, or any after the scan's end. (The original's unused ports are left out.)

// BEGIN-COMPONENT
import 'package:rohd/rohd.dart';

import 'memory.dart';

// BEGIN-CORE
// BEGIN-STITCH
class JpegBitBuffer extends Module {
  Logic get inAccept => output('inport_accept_o');
  Logic get outValid => output('outport_valid_o');
  Logic get outData => output('outport_data_o'); // The next 32 bits, the first in bit 31.

  JpegBitBuffer(Logic clk, Logic rst, Logic imgStart, Logic inValid, Logic inData, Logic inLast, Logic pop)
      : super(definitionName: 'jpeg_bitbuffer') {
    clk = addInput('clk_i', clk);
    rst = addInput('rst_i', rst);
    imgStart = addInput('img_start_i', imgStart); // Empties the buffer.
    inValid = addInput('inport_valid_i', inValid);
    inData = addInput('inport_data_i', inData, width: 8);
    inLast = addInput('inport_last_i', inLast); // The scan has ended (with no byte).
    pop = addInput('outport_pop_i', pop, width: 6); // Bits consumed (when valid).
    final inAccept = addOutput('inport_accept_o'), outValid = addOutput('outport_valid_o');
    final outData = addOutput('outport_data_o', width: 32);
    // END-STITCH

    final wrPtr = Logic(name: 'wr_ptr', width: 6), rdPtr = Logic(name: 'rd_ptr', width: 6); // Byte [5:3], bit [2:0].
    final count = Logic(name: 'count', width: 7); // Bits buffered.
    final drain = Logic(name: 'drain'); // The scan has ended.
    final clear = rst | imgStart;
    final push = inValid & inAccept, popped = outValid & pop.neq(0);
    inAccept <= count.lte(56);
    outValid <= count.gte(32) | drain & count.neq(0);
    Sequential(clk, reset: clear, [
      If(push, then: [wrPtr < wrPtr + 8]),
      If(popped, then: [rdPtr < rdPtr + pop]),
      If(push | popped, then: [
        count < count + (push.zeroExtend(7) << 3) - mux(popped, pop.zeroExtend(7), Const(0, width: 7)),
      ]),
      If(inLast, then: [drain < 1]),
    ]);
    // BEGIN-STITCH
    final ram = memory(clk, push & ~clear, wrPtr.getRange(3), inData, 8, 'ram');
    // END-STITCH

    // The five bytes from the read pointer's, shifted to its bit.
    final window = [for (var k = 0; k < 5; k++) ram(rdPtr.getRange(3) + k)].concat();
    outData <= (window << rdPtr.getRange(0, 3)).getRange(8);
  }
}
// END-CORE
// END-COMPONENT

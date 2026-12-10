// core_jpeg's jpeg_mcu_proc and jpeg_mcu_id in ROHD: Huffman decoding of the scan, block by block, from the bit
// buffer. A block starts when the dequantizer has space for it; then for each code: fetch (the bit buffer's next 32
// bits), look the code up in its table (JpegDht, a cycle), and output its coefficient, popping the code and the
// coefficient's bits. The first code is the DC difference from the component's previous DC; the rest are AC
// coefficients after runs of zeros, to the end of the block. McuId gives each block's id; after the image's last
// block, end-of-image blocks follow.

// BEGIN-COMPONENT
import 'package:rohd/rohd.dart';

import 'jpeg_input.dart' show Mode;
import 'jpeg_output.dart' show Kind, kindOf;

// BEGIN-CORE
/// The kind (Y, Cb, Cr) and position of each block, in the scan's order of blocks within MCUs (monochrome: Y; 4:4:4:
/// Y Cb Cr; 4:2:0: four Y blocks, a 2x2 square, then Cb and Cr), and the end of the image: the block after the last
/// row's last MCU, for which it reports an end-of-image (EOI) block.
// BEGIN-STITCH
class McuId extends Module {
  Logic get blockId => output('block_id_o'); // {kind, row [13:0], column [15:0]} (in blocks).
  Logic get endOfImage => output('end_of_image_o');

  McuId(Logic clk, Logic rst, Logic imgStart, Logic imgEnd, Logic imgWidth, Logic imgMode, Logic startOfBlock,
      Logic endOfBlock)
      : super(definitionName: 'jpeg_mcu_id') {
    clk = addInput('clk_i', clk);
    rst = addInput('rst_i', rst);
    imgStart = addInput('img_start_i', imgStart);
    imgEnd = addInput('img_end_i', imgEnd);
    imgWidth = addInput('img_width_i', imgWidth, width: 16);
    imgMode = addInput('img_mode_i', imgMode, width: 2);
    startOfBlock = addInput('start_of_block_i', startOfBlock);
    endOfBlock = addInput('end_of_block_i', endOfBlock);
    final blockId = addOutput('block_id_o', width: 32), endOfImage = addOutput('end_of_image_o');
    // END-STITCH
    final mode = LogicEnum(Mode.values)..gets(imgMode);
    final mono = mode.eq(Mode.monochrome), ycbcr444 = mode.eq(Mode.ycbcr444), ycbcr420 = mode.eq(Mode.ycbcr420);

    // The block's kind, and in 4:2:0 its index in the MCU (0-3: Y, 4: Cb, 5: Cr).
    final kind = LogicEnum(Kind.values, name: 'kind'), mcuIdx = Logic(name: 'mcu_idx', width: 3);
    Sequential(clk, reset: rst | imgStart, [
      If.block([
        Iff(startOfBlock & endOfImage, [kind < Kind.eoi, mcuIdx < 0]),
        ElseIf(mono, [kind < Kind.y]),
        ElseIf(ycbcr444 & endOfBlock, [kind < mux(kind.eq(Kind.cr), Const(Kind.y.index, width: 2), kind + 1)]),
        ElseIf(ycbcr420 & endOfBlock, [
          mcuIdx < mux(mcuIdx.eq(5), Const(0, width: 3), mcuIdx + 1),
          kind < cases(mcuIdx, {3: Kind.cb.index, 4: Kind.cr.index}, width: 2, defaultValue: Kind.y.index),
        ]),
      ]),
    ]);

    // The block's position. Monochrome and 4:4:4 step a block at a time (at the end of an MCU's last block); 4:2:0
    // places each Y block in its MCU's 2x2 square as it starts, from yCount (the Y blocks started in the MCU row, four
    // per MCU) and mcuRow (the MCU row's top block row). The image ends at the end of the last block row (in 4:2:0, as
    // the last MCU's Cr block starts).
    Logic word(String name) => Logic(name: name, width: 16);
    final [blockX, blockY, yCount, mcuRow] = [for (final n in ['block_x', 'block_y', 'y_count', 'mcu_row']) word(n)];
    final blocksX = (imgWidth + 7) >>> 3; // Blocks across.
    final nextX = blockX + 1, yNext = yCount + 1;
    final rowEnd = nextX.eq(blocksX), mcuRowEnd = yNext.eq(blocksX << 1);
    Sequential(clk, reset: rst | imgStart, [
      If.block([
        Iff(endOfBlock & (mono | ycbcr444 & kind.eq(Kind.cr)), [
          blockX < mux(rowEnd, Const(0, width: 16), nextX),
          If(rowEnd, then: [blockY < blockY + 1]),
          If(imgEnd & rowEnd, then: [endOfImage < 1]),
        ]),
        ElseIf(startOfBlock & ycbcr420 & kind.eq(Kind.y), [
          blockX < [yCount.getRange(2), Const(0)].concat().zeroExtend(16) + mcuIdx[0].zeroExtend(16),
          blockY < mcuRow + mcuIdx[1].zeroExtend(16),
          If(mcuIdx.lt(4), then: [
            yCount < mux(mcuRowEnd, Const(0, width: 16), yNext),
            If(mcuRowEnd, then: [mcuRow < mcuRow + 2]),
          ]),
        ]),
        ElseIf(startOfBlock & ycbcr420 & kind.eq(Kind.cr) & imgEnd & rowEnd, [endOfImage < 1]),
      ]),
    ]);
    blockId <= [kind, blockY.getRange(0, 14), blockX].concat();
  }
}

/// idle: between blocks; fetch: the next code's bits; lookup: its table's lookup; emit: its coefficient; endBlock: the
/// block's end; endImage: an end-of-image block.
enum McuState { idle, fetch, lookup, emit, endBlock, endImage }

// BEGIN-STITCH
class JpegMcuProc extends Module {
  Logic get pop => output('inport_pop_o'); // Bits consumed.
  Logic get lookupReq => output('lookup_req_o');
  Logic get lookupTable => output('lookup_table_o'); // {chrominance, AC}.
  Logic get lookupInput => output('lookup_input_o');
  Logic get outValid => output('outport_valid_o'); // A coefficient,
  Logic get outData => output('outport_data_o');
  Logic get outIdx => output('outport_idx_o'); // at its position in zig-zag order,
  Logic get outId => output('outport_id_o'); // of this block.
  Logic get outEob => output('outport_eob_o'); // The block ends.

  JpegMcuProc(Logic clk, Logic rst, Logic imgStart, Logic imgEnd, Logic imgWidth, Logic imgMode, Logic inValid,
      Logic inData, Logic lookupValid, Logic lookupWidth, Logic lookupValue, Logic blkSpace)
      : super(definitionName: 'jpeg_mcu_proc') {
    clk = addInput('clk_i', clk);
    rst = addInput('rst_i', rst);
    imgStart = addInput('img_start_i', imgStart);
    imgEnd = addInput('img_end_i', imgEnd);
    imgWidth = addInput('img_width_i', imgWidth, width: 16);
    imgMode = addInput('img_mode_i', imgMode, width: 2);
    inValid = addInput('inport_valid_i', inValid); // The bit buffer's next 32 bits.
    inData = addInput('inport_data_i', inData, width: 32);
    lookupValid = addInput('lookup_valid_i', lookupValid);
    lookupWidth = addInput('lookup_width_i', lookupWidth, width: 5);
    lookupValue = addInput('lookup_value_i', lookupValue, width: 8);
    blkSpace = addInput('outport_blk_space_i', blkSpace);
    final pop = addOutput('inport_pop_o', width: 6), lookupReq = addOutput('lookup_req_o');
    final lookupTable = addOutput('lookup_table_o', width: 2), lookupInput = addOutput('lookup_input_o', width: 16);
    final outValid = addOutput('outport_valid_o'), outData = addOutput('outport_data_o', width: 16);
    final outIdx = addOutput('outport_idx_o', width: 6), outId = addOutput('outport_id_o', width: 32);
    final outEob = addOutput('outport_eob_o');
    // END-STITCH
    final start = Logic(name: 'start'); // A block starts.
    final coeffIdx = Logic(name: 'coeff_idx', width: 7); // The next coefficient's (64 at the block's end; at most 79).

    // The sequence: a block's codes, or after the image's last block, end-of-image blocks (until the image ends).
    final endOfImage = Logic(name: 'end_of_image');
    final state = FiniteStateMachine<McuState>(clk, rst | imgStart, McuState.idle, [
      State(McuState.idle, conditionalType: ConditionalType.priority, events: {
        start & endOfImage: McuState.endImage,
        start: McuState.fetch,
      }, actions: []),
      State(McuState.fetch, conditionalType: ConditionalType.priority, events: {
        coeffIdx.gte(63): McuState.endBlock,
        inValid: McuState.lookup,
      }, actions: []),
      State(McuState.lookup, events: {lookupValid: McuState.emit}, actions: []),
      State(McuState.emit, events: {}, defaultNextState: McuState.fetch, actions: []),
      State(McuState.endBlock, events: {}, defaultNextState: McuState.idle, actions: []),
      State(McuState.endImage, events: {~imgEnd: McuState.idle}, actions: []),
    ]).currentState;
    Logic inState(McuState s) => state.eq(s);
    final [idle, fetch, lookup, emit, endBlock, endImage] = McuState.values.map(inState).toList();
    start <= idle & blkSpace & (endOfImage | inValid);

    // BEGIN-STITCH
    final id = McuId(clk, rst, imgStart, imgEnd, imgWidth, imgMode, start, endBlock);
    outId <= id.blockId;
    endOfImage <= id.endOfImage;
    // END-STITCH
    final kind = kindOf(outId); // Y, Cb, Cr or end of image.

    // The first code (the DC's) is next.
    final first = Logic(name: 'first');
    Sequential(clk, reset: rst, resetValues: {first: 1}, [
      If.block([Iff(idle, [first < 1]), ElseIf(emit, [first < 0])]),
    ]);

    // The lookup: the code's length and symbol (run of zeros [7:4], coefficient size in bits [3:0]), and the 16 bits
    // after the code.
    final width = Logic(name: 'width', width: 5), symbol = Logic(name: 'symbol', width: 8);
    final rest = Logic(name: 'rest', width: 16);
    Sequential(clk, [
      If(lookup & lookupValid, then: [
        width < lookupWidth,
        symbol < lookupValue,
        rest < (inData >>> (Const(16, width: 5) - lookupWidth)).getRange(0, 16),
      ]),
    ]);
    final size = symbol.getRange(0, 4);
    lookupReq <= fetch & inValid;
    lookupTable <= [kind.neq(Kind.y), ~first].concat();
    lookupInput <= inData.getRange(16);
    pop <= mux(emit, width.zeroExtend(6) + size.zeroExtend(6), Const(0, width: 6));

    // The coefficient: its size's bits, sign-extended as T.81 F.2.2.1's EXTEND does (a leading 0 is negative); a DC
    // coefficient's added to its component's previous DC (cleared at each image's start).
    final bits = rest >>> (Const(16, width: 5) - size.zeroExtend(5));
    final extended = mux(size.neq(0) & ~bits[size - 1], bits - (Const(1, width: 16) << size) + 1, bits);
    final coeff = Logic(name: 'coeff', width: 16), dc = Logic(name: 'dc', width: 16);
    final dcPred = [for (var i = 0; i < 3; i++) Logic(name: 'dc_pred$i', width: 16)];
    final value = extended + mux(coeffIdx.eq(0), dcPred.selectIndex(kind), Const(0, width: 16));
    Sequential(clk, [
      If(emit, then: [
        coeff < value,
        If(coeffIdx.eq(0), then: [dc < value]),
      ]),
    ]);
    Sequential(clk, reset: imgStart, [
      for (var i = 0; i < 3; i++) If(endBlock & kind.eq(Kind.values[i]), then: [dcPred[i] < dc]),
    ]);

    // The coefficient index: a step per code after the DC's, plus an AC code's run of zeros (ZRL, F0: 15 and its own
    // step), or to 64 at an end of block (EOB, 00).
    Sequential(clk, reset: rst | imgStart | endBlock, [
      If.block([
        Iff(fetch & ~first & inValid, [coeffIdx < coeffIdx + 1]),
        ElseIf(emit & coeffIdx.neq(0), [
          coeffIdx < mux(symbol.eq(0), Const(64, width: 7), coeffIdx + symbol.getRange(4).zeroExtend(7)),
        ]),
      ]),
    ]);

    // Output, the cycle after emit (an EOB code's: not valid), or each cycle of an end-of-image block.
    final push = flop(clk, emit | endImage, reset: rst).named('push');
    outValid <= push & coeffIdx.lt(64);
    outData <= coeff;
    outIdx <= coeffIdx.getRange(0, 6);
    outEob <= endBlock | endImage & push;
  }
}
// END-CORE
// END-COMPONENT

// core_jpeg's 2-D IDCT, jpeg_idct (../SPEC.md), in ROHD. Dequantized coefficients arrive one at a time, by position
// in their 8x8 block, and each block's 64 results leave in column-major order with the block's id:
//
//   coefficients -> BlockBuffer (4 blocks)  -> JpegIdct (rows)    -> BlockBuffer (2 blocks, read by column)
//                -> JpegIdct (columns)      -> results, with the block's id from a FIFO of eight
//
// Sub-blocks are Modules, specialized by Dart constructor arguments and connected by passing signals to their
// constructors (ROHD's ports are made from the sources a module is given) and reading their outputs back. One
// BlockBuffer class serves as both the input buffer and the transpose buffer: four banks of synchronous-read memory,
// so that a cycle reads four values of a row (or column) in the order JpegIdct takes them. JpegIdct is the jpeg-idct
// design's (lib/idct_1d.dart), instantiated for rows and for columns. ROHD has no memory primitive, so memory() builds
// one (library code). The id FIFO is inline, as SV's. Reset (and an image start) clears only control state: valids,
// pointers, states and the input buffer's written-coefficient bits.
import 'dart:io';

// BEGIN-COMPONENT
import 'package:jpeg_idct2d/idct_1d.dart';
import 'package:rohd/rohd.dart';

// BEGIN-CORE
// BEGIN-LIBRARY
/// A memory of [entries] (a power of 2) words: registers, not reset, as ROHD has no memory primitive (ROHD-HCL's
/// RegisterFile resets its entries; InferredSram does a read or a write per cycle). [data] is written at [addr] when
/// [en]. Returns its read: the word at an address, through a binary tree of muxes on the address bits, as an SV
/// array's read lowers (selectIndex lowers to a one-hot AND-OR instead: smaller and much lower power).
Logic Function(Logic) memory(Logic clk, Logic en, Logic addr, Logic data, int entries, String name) {
  final words = [for (var a = 0; a < entries; a++) Logic(name: '$name$a', width: data.width)];
  Sequential(clk, [
    If(en, then: [
      Case(addr, [for (var a = 0; a < entries; a++) CaseItem(Const(a, width: addr.width), [words[a] < data])]),
    ]),
  ]);
  return (rdAddr) {
    var level = words;
    for (var bit = 0; level.length > 1; bit++) {
      level = [for (var i = 0; i < level.length; i += 2) mux(rdAddr[bit], level[i + 1], level[i])];
    }
    return level.single;
  };
}
// END-LIBRARY
// END-CORE

class JpegIdct2d extends Module {
  JpegIdct2d(Logic clk, Logic rst, Logic imgStart, Logic imgEnd, Logic inportValid, Logic inportData,
      Logic inportIdx, Logic inportEob, Logic inportId, Logic outportAccept)
      : super(definitionName: 'jpeg_idct') {
    clk = addInput('clk_i', clk);
    rst = addInput('rst_i', rst);
    imgStart = addInput('img_start_i', imgStart); // Empties the IDCT (held for an image's header).
    addInput('img_end_i', imgEnd); // (Unused, as in the original.)
    inportValid = addInput('inport_valid_i', inportValid); // A coefficient, written only if inport_accept_o.
    inportData = addInput('inport_data_i', inportData, width: 16);
    inportIdx = addInput('inport_idx_i', inportIdx, width: 6); // Its position in the block, row-major.
    inportEob = addInput('inport_eob_i', inportEob); // Ends the block, if inport_accept_o.
    inportId = addInput('inport_id_i', inportId, width: 32); // The block's id, taken at its end.
    outportAccept = addInput('outport_accept_i', outportAccept); // Checked before each block's read-out.
    final inportAccept = addOutput('inport_accept_o');
    final outportValid = addOutput('outport_valid_o');
    final outportData = addOutput('outport_data_o', width: 32);
    final outportIdx = addOutput('outport_idx_o', width: 6); // Row-major (results leave column by column).
    final outportId = addOutput('outport_id_o', width: 32);

    // BEGIN-CORE
    // The pipeline: coefficients to rows to columns.
    // BEGIN-STITCH
    final blocks = BlockBuffer(clk, rst, imgStart, inportValid, inportData, inportIdx, inportEob, outportAccept,
        blocks: 4, sparse: true);
    final rows = JpegIdct(clk, rst, imgStart, Const(0), blocks.outValid, blocks.outData, blocks.outIdx,
        inWidth: 16, outShift: 11, transposed: false, definitionName: 'idct_rows');
    final xValid = rows.output('outport_valid_o'), xIdx = rows.output('outport_idx_o');
    final transpose = BlockBuffer(clk, rst, imgStart, xValid, rows.output('outport_data_o'), xIdx,
        xValid & xIdx.eq(63), Const(1), blocks: 2, transposed: true); // (Never full: it drains as fast as it fills.)
    final cols = JpegIdct(clk, rst, imgStart, Const(0), transpose.outValid, transpose.outData, transpose.outIdx,
        inWidth: 32, outShift: 15, transposed: true, definitionName: 'idct_cols');
    inportAccept <= blocks.inAccept;
    outportValid <= cols.output('outport_valid_o');
    outportData <= cols.output('outport_data_o');
    outportIdx <= cols.output('outport_idx_o');
    // END-STITCH

    // Block ids, from each block's end of input to its last result: a FIFO of eight (pointers with a wrap bit). Ends
    // of blocks the input buffer doesn't accept are pushed too, as in the original; when it's empty, its output is
    // whatever its read pointer addresses.
    // BEGIN-LIBRARY
    final idWr = Logic(name: 'id_wr', width: 4), idRd = Logic(name: 'id_rd', width: 4);
    final idsFull = (idWr ^ idRd).eq(8), idsEmpty = idWr.eq(idRd);
    final clear = rst | imgStart;
    final push = inportEob & ~idsFull;
    Sequential(clk, reset: clear, [
      If(push, then: [idWr < idWr + 1]),
      If(outportValid & outportIdx.eq(63) & ~idsEmpty, then: [idRd < idRd + 1]),
    ]);
    final ids = memory(clk, push & ~clear, idWr.getRange(0, 3), inportId, 8, 'id');
    outportId <= ids(idRd.getRange(0, 3));
    // END-LIBRARY
    // END-CORE
  }
}

// BEGIN-CORE
enum ReadState { idle, setup, active }

/// Blocks of 64 values, written one at a time by row-major position and read four per cycle, a row (or [transposed],
/// a column) every eight cycles, in the order JpegIdct takes them (outIdx 0-7): even-numbered values of the row at
/// indexes 0, 2, 5 and 7, odd-numbered at 1, 3, 4 and 6. [blocks] blocks (a power of 2) are written and read in turn:
/// a block is complete at inLast, and its read-out (two cycles after it's complete and outReady, then 64 cycles)
/// frees it. If [sparse], values not written since the block was last read out read as 0.
// BEGIN-STITCH
class BlockBuffer extends Module {
  Logic get inAccept => output('in_accept'); // The block being written isn't complete.
  Logic get outValid => output('out_valid');
  List<Logic> get outData => [for (var k = 0; k < 4; k++) output('out_data$k')];
  Logic get outIdx => output('out_idx');

  BlockBuffer(Logic clk, Logic rst, Logic flush, Logic inValid, Logic inData, Logic inIdx, Logic inLast,
      Logic outReady, {required int blocks, bool transposed = false, bool sparse = false})
      : super(definitionName: 'block_buffer_$blocks') {
    clk = addInput('clk', clk);
    rst = addInput('rst', rst);
    flush = addInput('flush', flush);
    inValid = addInput('in_valid', inValid); // A value, written only if inAccept.
    inData = addInput('in_data', inData, width: inData.width);
    inIdx = addInput('in_idx', inIdx, width: 6);
    inLast = addInput('in_last', inLast); // Completes the block being written, if inAccept.
    outReady = addInput('out_ready', outReady);
    addOutput('in_accept');
    addOutput('out_valid');
    for (var k = 0; k < 4; k++) {
      addOutput('out_data$k', width: inData.width);
    }
    addOutput('out_idx', width: 3);
    // END-STITCH

    // Bank k holds values 2k and 2k+1 of each row (transposed: of each column), so that a cycle reads one from each.
    // A value's address in its bank: its block, then its row (column) and which of the pair it is.
    Logic bank(Logic idx) => transposed ? idx.getRange(4) : idx.getRange(1, 3);
    Logic offset(Logic idx) => transposed ? idx.getRange(0, 4) : [idx.getRange(3), idx[0]].concat();
    // The value bank k outputs at read-out position pos (row or column pos[5:3], index pos[2:0]).
    Logic value(Logic pos, int k) {
      final odd = pos[0] ^ pos[2], bank = Const(k, width: 2);
      return (transposed ? [bank, odd, pos.getRange(3)] : [pos.getRange(3), bank, odd]).concat();
    }

    // Blocks complete and not yet read out, and the blocks being written and read.
    final b = (blocks - 1).bitLength;
    final state = LogicEnum(ReadState.values, name: 'state');
    final complete = [for (var i = 0; i < blocks; i++) Logic(name: 'complete$i')];
    final wrBlk = Logic(name: 'wr_blk', width: b), rdBlk = Logic(name: 'rd_blk', width: b);
    final rdPos = Logic(name: 'rd_pos', width: 6);
    final active = state.eq(ReadState.active);
    final wr = inValid & inAccept, last = inLast & inAccept;
    final rdDone = active & rdPos.eq(63);
    inAccept <= ~complete.selectIndex(wrBlk);
    Sequential(clk, reset: rst | flush, [
      for (var i = 0; i < blocks; i++) ...[
        If(last & wrBlk.eq(i), then: [complete[i] < 1]),
        If(rdDone & rdBlk.eq(i), then: [complete[i] < 0]),
      ],
      If(last, then: [wrBlk < wrBlk + 1]),
      If(rdDone, then: [rdBlk < rdBlk + 1]),
      If.block([
        Iff(state.eq(ReadState.idle) & complete.selectIndex(rdBlk) & outReady, [state < ReadState.setup]),
        ElseIf(state.eq(ReadState.setup), [state < ReadState.active]),
        ElseIf(active, [
          rdPos < rdPos + 1,
          If(rdPos.eq(63), then: [state < ReadState.idle]),
        ]),
      ]),
    ]);
    outValid <= active;
    outIdx <= rdPos.getRange(0, 3);

    // The banks, read (while reading a block) a cycle ahead: in setup the first position, then each next one.
    final reading = state.neq(ReadState.idle);
    final rdNext = rdPos + active.zeroExtend(6);
    final rdAddr = [rdBlk, offset(value(rdNext, 0))].concat();
    final wrAddr = [wrBlk, offset(inIdx)].concat();
    final rdData = [for (var k = 0; k < 4; k++) Logic(name: 'rd_data$k', width: inData.width)];
    // BEGIN-STITCH
    final banks = [
      for (var k = 0; k < 4; k++) memory(clk, wr & bank(inIdx).eq(k), wrAddr, inData, blocks * 16, 'mem${k}_')
    ];
    // END-STITCH
    Sequential(clk, [
      If(reading, then: [for (var k = 0; k < 4; k++) rdData[k] < banks[k](rdAddr)]),
    ]);

    if (sparse) {
      // Which values each block has had written since its last read-out, read alongside the banks. (A written bit is
      // set by OR-ing in a one-hot word: ROHD assigns whole signals, not a bit at a run-time index.)
      final written = [for (var i = 0; i < blocks; i++) Logic(name: 'written$i', width: 64)];
      final rdWritten = [for (var k = 0; k < 4; k++) Logic(name: 'rd_written$k')];
      Sequential(clk, reset: rst | flush, [
        for (var i = 0; i < blocks; i++) ...[
          If(rdDone & rdBlk.eq(i), then: [written[i] < 0]),
          If(wr & wrBlk.eq(i), then: [written[i] < written[i] | Const(1, width: 64) << inIdx]),
        ],
      ]);
      final rdBlkWritten = written.selectIndex(rdBlk);
      Sequential(clk, [
        If(reading, then: [for (var k = 0; k < 4; k++) rdWritten[k] < rdBlkWritten[value(rdNext, k)]]),
      ]);
      for (var k = 0; k < 4; k++) {
        outData[k] <= mux(rdWritten[k], rdData[k], Const(0, width: inData.width));
      }
    } else {
      for (var k = 0; k < 4; k++) {
        outData[k] <= rdData[k];
      }
    }
  }
}
// END-CORE
// END-COMPONENT

Future<void> main(List<String> args) async {
  final module = JpegIdct2d(Logic(), Logic(), Logic(), Logic(), Logic(), Logic(width: 16), Logic(width: 6), Logic(),
      Logic(width: 32), Logic());
  await module.build();
  File('${args[0]}/jpeg_idct.sv').writeAsStringSync(module.dumpSystemVerilog());
}

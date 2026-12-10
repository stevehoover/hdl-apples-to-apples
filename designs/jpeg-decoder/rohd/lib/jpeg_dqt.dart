// core_jpeg's jpeg_dqt in ROHD: the quantization tables (DQT segments' bodies, written into a 4 x 64-byte RAM) and a
// two-stage pipeline that dequantizes each coefficient (times its table's entry, read from the RAM in the first stage)
// and moves it from zig-zag order to its row-major position in the block.

// BEGIN-COMPONENT
import 'package:rohd/rohd.dart';

import 'jpeg_output.dart' show kindOf;
import 'memory.dart';

// BEGIN-CORE
/// Zig-zag order (T.81 Figure 5): the k-th coefficient's row-major position is zigzag[k]. The scan runs along the
/// anti-diagonals (row + column = d), down-left on odd ones and up-right on even ones.
final zigzag = [
  for (var d = 0; d < 15; d++)
    for (var i = 0; i < 8; i++)
      if (d - i >= 0 && d - i < 8) d.isOdd ? i * 8 + d - i : (d - i) * 8 + i,
];

// BEGIN-STITCH
class JpegDqt extends Module {
  Logic get blkSpace => output('inport_blk_space_o'); // A block may start: the IDCT can take it, none ending.
  Logic get outValid => output('outport_valid_o');
  Logic get outData => output('outport_data_o');
  Logic get outIdx => output('outport_idx_o'); // Row-major.
  Logic get outId => output('outport_id_o');
  Logic get outEob => output('outport_eob_o');

  JpegDqt(Logic clk, Logic rst, Logic imgStart, List<Logic> tables, Logic cfgValid, Logic cfgData, Logic cfgLast,
      Logic inValid, Logic inData, Logic inIdx, Logic inId, Logic inEob, Logic outAccept)
      : super(definitionName: 'jpeg_dqt') {
    clk = addInput('clk_i', clk);
    rst = addInput('rst_i', rst);
    imgStart = addInput('img_start_i', imgStart); // Drops the coefficients in flight.
    tables = [
      for (final (i, c) in ['y', 'cb', 'cr'].indexed) addInput('img_dqt_table_${c}_i', tables[i], width: 2)
    ];
    cfgValid = addInput('cfg_valid_i', cfgValid); // A DQT segment's body: per table, its number then 64 entries.
    cfgData = addInput('cfg_data_i', cfgData, width: 8);
    cfgLast = addInput('cfg_last_i', cfgLast);
    inValid = addInput('inport_valid_i', inValid); // A coefficient,
    inData = addInput('inport_data_i', inData, width: 16);
    inIdx = addInput('inport_idx_i', inIdx, width: 6); // at its position in zig-zag order,
    inId = addInput('inport_id_i', inId, width: 32); // of this block.
    inEob = addInput('inport_eob_i', inEob); // The block ends (with or without a coefficient).
    outAccept = addInput('outport_accept_i', outAccept); // The IDCT can take a block.
    final blkSpace = addOutput('inport_blk_space_o'), outValid = addOutput('outport_valid_o');
    final outData = addOutput('outport_data_o', width: 16), outIdx = addOutput('outport_idx_o', width: 6);
    final outId = addOutput('outport_id_o', width: 32), outEob = addOutput('outport_eob_o');
    // END-STITCH

    // The tables: a segment's bytes are numbered from its first table's number (0xFF), as the original does, so that
    // a second table in the same segment overwrites the first's.
    final cfgIdx = Logic(name: 'cfg_idx', width: 8), cfgTable = Logic(name: 'cfg_table', width: 2);
    Sequential(clk, reset: rst, resetValues: {cfgIdx: 0xFF}, [
      If(cfgValid, then: [cfgIdx < mux(cfgLast, Const(0xFF, width: 8), cfgIdx + 1)]),
    ]);
    Sequential(clk, [
      If(cfgValid & cfgIdx.eq(0xFF), then: [cfgTable < cfgData.getRange(0, 2)]),
    ]);
    // BEGIN-STITCH
    final dqt = memory(clk, cfgValid & cfgIdx.neq(0xFF), [cfgTable, cfgIdx.getRange(0, 6)].concat(), cfgData, 256,
        'dqt');
    // END-STITCH

    // Stage 1: the coefficient, and its table's entry (by its block's kind: Y, Cb or Cr; end-of-image blocks use
    // table 0) read from the RAM.
    final table = tables.selectIndex(kindOf(inId)); // (An end-of-image block's, out of range: 0.)
    final valid1 = Logic(name: 'valid1'), eob = Logic(name: 'eob', width: 2); // Per stage.
    final data1 = Logic(name: 'data1', width: 16), idx1 = Logic(name: 'idx1', width: 6);
    final id1 = Logic(name: 'id1', width: 32), entry1 = Logic(name: 'entry1', width: 8);
    Sequential(clk, reset: rst, [
      valid1 < inValid & ~imgStart,
      outValid < valid1 & ~imgStart,
      eob < [eob[0], inEob].concat(),
    ]);
    Sequential(clk, [
      If(inValid, then: [data1 < inData, idx1 < inIdx, id1 < inId, entry1 < dqt([table, inIdx].concat())]),
      // Stage 2: the dequantized coefficient at its position.
      If(valid1, then: [
        outData < data1 * entry1.zeroExtend(16),
        outIdx < cases(idx1, {for (final (k, pos) in zigzag.indexed) k: pos}, width: 6),
        outId < id1,
      ]),
    ]);
    outEob <= eob[1];
    blkSpace <= outAccept & eob.eq(0);
  }
}
// END-CORE
// END-COMPONENT

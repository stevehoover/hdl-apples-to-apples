// core_jpeg's jpeg_input (../../../jpeg-input/SPEC.md) in ROHD: addInput and addOutput name the ports, definitionName
// the module, and Sequential blocks take clk_i and rst_i (synchronous, active high) as any signals. A
// FiniteStateMachine over the byte stream (restarted by a word with inport_last_i), with the segment kind and the
// header fields in Sequential blocks. The jpeg-input design's (../../../jpeg-input/rohd/), copied as a team reuses its
// own modules: only the code-tier markers differ (its interface and its outputs' wiring are stitching here, as it's a
// sub-block of jpeg_core: METRICS.md "Code tiers"), and its main is dropped.

// BEGIN-COMPONENT
import 'package:rohd/rohd.dart';

// BEGIN-CORE
/// Marker codes (after 0xFF).
abstract final class Marker {
  static const soi = 0xD8, eoi = 0xD9, sof0 = 0xC0, dht = 0xC4, dqt = 0xDB, sos = 0xDA;
}

/// idle: waiting for SOI; markers: between segments; lenHi, lenLo: a segment's length; body: the rest of it; scan:
/// entropy-coded data, after SOS, until EOI.
enum Phase { idle, markers, lenHi, lenLo, body, scan }

enum Segment { skip, dqt, dht, sof, sos }

/// Each segment's marker codes (skip: SOF2, DRI, COM, RSTn and APPn, unsupported).
final segments = {
  Marker.dqt: Segment.dqt,
  Marker.dht: Segment.dht,
  Marker.sof0: Segment.sof,
  Marker.sos: Segment.sos,
  for (final code in [0xC2, 0xDD, 0xFE, for (var n = 0; n < 8; n++) 0xD0 + n, for (var n = 0; n < 16; n++) 0xE0 + n])
    code: Segment.skip,
};

enum Mode { monochrome, ycbcr444, ycbcr420, unsupported }

// BEGIN-STITCH
class JpegInput extends Module {
  JpegInput(Logic clk, Logic rst, Logic inportValid, Logic inportData, Logic inportStrb, Logic inportLast,
      Logic dqtCfgAccept, Logic dhtCfgAccept, Logic dataAccept)
      : super(definitionName: 'jpeg_input') {
    clk = addInput('clk_i', clk);
    rst = addInput('rst_i', rst);
    inportValid = addInput('inport_valid_i', inportValid);
    inportData = addInput('inport_data_i', inportData, width: 32);
    inportStrb = addInput('inport_strb_i', inportStrb, width: 4);
    inportLast = addInput('inport_last_i', inportLast);
    dqtCfgAccept = addInput('dqt_cfg_accept_i', dqtCfgAccept);
    dhtCfgAccept = addInput('dht_cfg_accept_i', dhtCfgAccept);
    dataAccept = addInput('data_accept_i', dataAccept);
    final inportAccept = addOutput('inport_accept_o');
    final imgStart = addOutput('img_start_o');
    final imgEnd = addOutput('img_end_o');
    final imgWidth = addOutput('img_width_o', width: 16);
    final imgHeight = addOutput('img_height_o', width: 16);
    final imgMode = addOutput('img_mode_o', width: 2);
    final imgDqtTableY = addOutput('img_dqt_table_y_o', width: 2);
    final imgDqtTableCb = addOutput('img_dqt_table_cb_o', width: 2);
    final imgDqtTableCr = addOutput('img_dqt_table_cr_o', width: 2);
    final dqtCfgValid = addOutput('dqt_cfg_valid_o');
    final dqtCfgData = addOutput('dqt_cfg_data_o', width: 8);
    final dqtCfgLast = addOutput('dqt_cfg_last_o');
    final dhtCfgValid = addOutput('dht_cfg_valid_o');
    final dhtCfgData = addOutput('dht_cfg_data_o', width: 8);
    final dhtCfgLast = addOutput('dht_cfg_last_o');
    final dataValid = addOutput('data_valid_o');
    final dataData = addOutput('data_data_o', width: 8);
    final dataLast = addOutput('data_last_o');
    // END-STITCH
    // The input word's bytes, one per cycle; a word is accepted with its last byte.
    final byteIdx = Logic(name: 'byte_idx', width: 2);
    final lane = (inportData >>> [byteIdx, Const(0, width: 3)].swizzle()).getRange(0, 8);
    final inByte = mux(inportStrb[byteIdx], lane, Const(0, width: 8)).named('in_byte'); // (0 where not strobed.)
    final accept = Logic(name: 'accept'); // The current byte is taken, if valid.
    final take = (inportValid & accept).named('take');
    final prev = Logic(name: 'prev', width: 8); // The byte taken before (0 after a word with inport_last_i).
    final marker = prev.eq(0xFF).named('marker'); // The current byte is a marker code.
    Logic isMarker(int code) => marker & inByte.eq(code);
    final eoi = isMarker(Marker.eoi).named('eoi');
    final pad = isMarker(0).named('pad'); // The stuffed 0 after an 0xFF data byte.
    inportAccept <= accept & (byteIdx.eq(3) | inportLast);

    final kind = LogicEnum(Segment.values, name: 'kind');
    final length = Logic(name: 'length', width: 16); // The segment's bytes left (its length's low byte, less 2; wraps).
    final idx = Logic(name: 'idx', width: 6); // The byte's index in the segment.
    final segmentEnd = (take & length.lte(1)).named('segment_end');
    final state = FiniteStateMachine<Phase>(clk, rst | take & inportLast, Phase.idle, [
      State(Phase.idle, events: {isMarker(Marker.soi): Phase.markers}, actions: []),
      State(Phase.markers, events: {eoi: Phase.idle, marker & inByte.isIn(segments.keys.toList()): Phase.lenHi},
          actions: []),
      State(Phase.lenHi, events: {inportValid: Phase.lenLo}, actions: []),
      State(Phase.lenLo, events: {inportValid: Phase.body}, actions: []),
      State(Phase.body, conditionalType: ConditionalType.priority, events: {
        segmentEnd & kind.eq(Segment.sos): Phase.scan,
        segmentEnd: Phase.markers,
      }, actions: []),
      State(Phase.scan, events: {eoi: Phase.idle}, actions: []),
    ]).currentState;
    Sequential(clk, reset: rst, [
      If(take, then: [
        byteIdx < mux(inportLast, Const(0, width: 2), byteIdx + 1),
        prev < mux(inportLast, Const(0, width: 8), inByte),
      ]),
      If(state.eq(Phase.markers) & marker, then: [
        Case(inByte, [for (final s in segments.entries) CaseItem(Const(s.key, width: 8), [kind < s.value])]),
      ]),
      If(state.eq(Phase.lenLo), then: [length < inByte.zeroExtend(16) - 2, idx < 0]),
      If(state.eq(Phase.body) & take, then: [length < length - 1, idx < idx + 1]),
    ]);

    Combinational([
      accept < 1,
      dqtCfgValid < 0,
      dhtCfgValid < 0,
      If.block([
        Iff(state.eq(Phase.body) & kind.eq(Segment.dqt), [accept < dqtCfgAccept, dqtCfgValid < inportValid]),
        ElseIf(state.eq(Phase.body) & kind.eq(Segment.dht), [accept < dhtCfgAccept, dhtCfgValid < inportValid]),
        ElseIf(state.eq(Phase.scan), [accept < dataAccept | pad]),
      ]),
    ]);
    final tableLast = inportLast | length.eq(1);
    dqtCfgLast <= tableLast;
    dhtCfgLast <= tableLast;

    // The frame header (SOF0), captured by byte index, and cleared by any SOF0 marker.
    final mode = LogicEnum(Mode.values, name: 'mode');
    final ncomp = Logic(name: 'ncomp', width: 8);
    final factors = [for (final c in ['y', 'cb', 'cr']) Logic(name: '${c}_factor', width: 8)]; // (Horiz., vert.)
    final tables = [imgDqtTableY, imgDqtTableCb, imgDqtTableCr];
    Sequential(clk, reset: rst, resetValues: {mode: Mode.unsupported}, [
      If.block([
        Iff(isMarker(Marker.sof0), [
          for (final field in [imgHeight, imgWidth, ncomp, ...factors, ...tables]) field < 0,
          mode < Mode.unsupported,
        ]),
        ElseIf(state.eq(Phase.body) & kind.eq(Segment.sof), [
          // Each byte, ignoring strobes and valid, as the original.
          Case(idx, [
            CaseItem(Const(1, width: 6), [imgHeight < [inByte, Const(0, width: 8)].swizzle()]),
            CaseItem(Const(2, width: 6), [imgHeight < [imgHeight.getRange(8), inByte].swizzle()]),
            CaseItem(Const(3, width: 6), [imgWidth < [inByte, Const(0, width: 8)].swizzle()]),
            CaseItem(Const(4, width: 6), [imgWidth < [imgWidth.getRange(8), inByte].swizzle()]),
            CaseItem(Const(5, width: 6), [ncomp < inByte]),
            // Each component's ID, sampling factors and table.
            for (var i = 0; i < 3; i++) ...[
              CaseItem(Const(7 + 3 * i, width: 6), [factors[i] < inByte]),
              CaseItem(Const(8 + 3 * i, width: 6), [tables[i] < inByte.getRange(0, 2)]),
            ],
          ]),
          If(segmentEnd & ~inportLast, then: [
            If.block([
              Iff(ncomp.eq(1), [mode < Mode.monochrome]),
              ElseIf(ncomp.eq(3) & factors[1].eq(0x11) & factors[2].eq(0x11), [
                If.block([
                  Iff(factors[0].eq(0x11), [mode < Mode.ycbcr444]),
                  ElseIf(factors[0].eq(0x22), [mode < Mode.ycbcr420]),
                ]),
              ]),
            ]),
          ]),
        ]),
      ]),
    ]);

    // Image start and end, and the scan: each scan byte is output with the next, so EOI can mark the last.
    final eof = Logic(name: 'eof'); // The image has ended (or not started).
    final scanValid = Logic(name: 'scan_valid'); // dataData holds a byte of the scan.
    Sequential(clk, reset: rst, resetValues: {eof: 1}, [
      If.block([
        Iff(state.eq(Phase.idle) & isMarker(Marker.soi), [imgStart < 1, eof < 0]),
        ElseIf(isMarker(Marker.sos), [imgStart < 0]),
        ElseIf(eoi, [eof < 1]),
      ]),
      If.block([
        Iff(inportValid & dataAccept, [scanValid < state.eq(Phase.scan) & ~pad & ~eoi, dataData < inByte]),
        ElseIf(state.neq(Phase.scan), [scanValid < 0]),
      ]),
    ]);
    imgEnd <= eof | eoi;
    dataValid <= scanValid & inportValid & ~eoi;
    dataLast <= scanValid & inportValid & eoi;
    // BEGIN-STITCH
    imgMode <= mode;
    dqtCfgData <= inByte;
    dhtCfgData <= inByte;
    // END-STITCH
  }
}
// END-CORE
// END-COMPONENT

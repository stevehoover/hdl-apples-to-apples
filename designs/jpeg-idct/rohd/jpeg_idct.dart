// core_jpeg's 1-D IDCTs, jpeg_idct_x and jpeg_idct_y (../SPEC.md), in ROHD, from one Module class. Reuse is plain
// Dart: JpegIdct's constructor arguments, evaluated at elaboration, specialize it. The input width sizes the data
// inputs (addInput), sign-extended into the 32-bit datapath; the output shift is a Dart int in `>>` (arithmetic on
// Logic); and the transposed output index is a Dart conditional choosing between two expressions of the output counter.
// definitionName, also a constructor argument, names each module; ROHD emits no parameterized SV, so main builds two
// instances into two specialized modules with the host's ports (clock and reset are ordinary inputs). ROHD's
// arithmetic keeps its operands' width, so the original's 32-bit wraparound (../SPEC.md "Equivalence") is natural.
import 'dart:io';
import 'dart:math';

// BEGIN-COMPONENT
import 'package:rohd/rohd.dart';

// BEGIN-CORE
/// cos(k pi/16) x4096.
final cos16 = [for (var k = 0; k < 8; k++) (4096 * cos(k * pi / 16)).round()];

/// The multipliers' operands loaded at each input index: (multiplier, data input or -1 for the even part i0, k of
/// cos16[k]).
const _odd = [(0, 0, 7), (1, 3, 1), (2, 2, 3), (3, 1, 5)];
const schedule = {
  0: [(0, 1, 2), (1, 3, 6)],
  1: [(0, 0, 1), (1, 3, 7), (2, 2, 5), (3, 1, 3), (4, -1, 4)],
  3: _odd,
  4: _odd,
  5: [(0, 1, 6), (1, 3, 2), (4, -1, 4)],
};

/// v / 256, rounding toward zero (Verilog's signed division): an arithmetic shift of v, plus 255 if it's negative.
Logic div256(Logic v) => mux(v[-1], v + 255, v) >> 8;
// END-CORE

/// The 8-point 1-D IDCT of rows of coefficients, four per cycle over eight cycles, with [inWidth]-bit inputs, results
/// shifted right by [outShift], and the output index optionally [transposed] (column-major).
class JpegIdct extends Module {
  JpegIdct(Logic clk, Logic rst, Logic imgStart, Logic imgEnd, Logic inportValid, List<Logic> inportData,
      Logic inportIdx,
      {required int inWidth, required int outShift, required bool transposed, required super.definitionName}) {
    // END-COMPONENT
    clk = addInput('clk_i', clk);
    rst = addInput('rst_i', rst);
    // BEGIN-COMPONENT
    imgStart = addInput('img_start_i', imgStart);
    addInput('img_end_i', imgEnd);
    inportValid = addInput('inport_valid_i', inportValid);
    final data = [
      for (var i = 0; i < 4; i++) addInput('inport_data${i}_i', inportData[i], width: inWidth).signExtend(32)
    ];
    inportIdx = addInput('inport_idx_i', inportIdx, width: 3);
    final outportValid = addOutput('outport_valid_o');
    final outportData = addOutput('outport_data_o', width: 32);
    final outportIdx = addOutput('outport_idx_o', width: 6);

    // BEGIN-CORE
    Logic word(String name) => Logic(name: name, width: 32);
    Const index(int i) => Const(i, width: 3);
    // The index and valid, pipelined alongside the data: stage s's (1-4) are valid[s] and idx[s].
    final valid = [inportValid], idx = [inportIdx];
    for (var s = 1; s <= 4; s++) {
      valid.add(flop(clk, valid.last, reset: rst).named('valid$s'));
      idx.add(flop(clk, idx.last).named('idx$s'));
    }

    // Stage 1: the multipliers' operands, and the even part (i0) for the C4 multiplications.
    final i0 = word('i0');
    final a = [for (var k = 0; k < 5; k++) word('mul${k}_a')];
    final b = [for (var k = 0; k < 5; k++) word('mul${k}_b')];
    Sequential(clk, [
      Case(inportIdx, [
        CaseItem(index(0), [i0 < data[0] + data[2]]),
        CaseItem(index(2), [i0 < data[0] - data[2]]),
      ]),
      Case(inportIdx, [
        for (final MapEntry(key: i, value: operands) in schedule.entries)
          CaseItem(index(i), [
            for (final (k, src, c) in operands) ...[a[k] < (src < 0 ? i0 : data[src]), b[k] < cos16[c]]
          ]),
      ]),
    ]);

    // Stages 2-3: the products, registered twice.
    final mul = [for (var k = 0; k < 5; k++) flop(clk, flop(clk, a[k] * b[k]).named('mul${k}_q')).named('mul$k')];

    // Stage 4: the butterflies, by stage 3's index.
    final [s5, s6, s7, t0, t1, t2, t3, t4, t5, t6, t7, t6_5, t5_6] =
        [for (final n in 's5 s6 s7 t0 t1 t2 t3 t4 t5 t6 t7 t6_5 t5_6'.split(' ')) word(n)];
    final r2 = (256 / sqrt2).round(); // 1/sqrt(2) x256.
    Sequential(clk, [
      Case(idx[3], [
        CaseItem(index(0), [t3 < mul[0] + mul[1]]), // s3
        CaseItem(index(1), [s7 < mul[0] + mul[1], s6 < mul[2] + mul[3], t0 < mul[4]]), // t0: s0
        CaseItem(index(2), [t0 < t0 + t3, t3 < t0 - t3, t7 < s6 + s7]),
        CaseItem(index(3), [t4 < mul[0] - mul[1] + mul[2] - mul[3]]),
        CaseItem(index(4), [t0 < mul[0] - mul[1], s5 < mul[2] - mul[3]]), // t0: s4
        CaseItem(index(5), [t3 < mul[0] - mul[1], t4 < mul[4], t5 < t0 - s5, t6 < s7 - s6]), // s2, s1
        CaseItem(index(6), [t1 < t4 + t3, t2 < t4 - t3, t6_5 < t6 - t5, t5_6 < t5 + t6]),
      ], defaultItem: [
        s5 < div256(t6_5 * r2),
        s6 < div256(t5_6 * r2),
      ]),
    ]);

    // Stage 5: the row's eight results, in pairs out[i], out[7 - i] = (a +- b) >> outShift. out[7] waits in out7
    // until the row's previous results have been read out.
    final out = [for (var i = 0; i < 8; i++) word('out$i')];
    final out7 = word('out7_next');
    List<Conditional> butterfly(Logic lo, Logic hi, Logic a, Logic b) =>
        [lo < ((a + b) >> outShift), hi < ((a - b) >> outShift)];
    Sequential(clk, [
      If(valid[4], then: [
        Case(idx[4], [
          CaseItem(index(3), [...butterfly(out[0], out7, t0, t7), ...butterfly(out[3], out[4], t3, t4)]),
          CaseItem(index(6), [out[7] < out7]),
          CaseItem(index(7), [...butterfly(out[1], out[6], t1, s6), ...butterfly(out[2], out[5], t2, s5)]),
        ]),
      ]),
    ]);

    // The results, one per cycle, seven cycles after the stage, and their running index.
    final late = Logic(name: 'late', width: 7); // Stage 5's valid, delayed.
    final ptr = Logic(name: 'ptr', width: 6);
    Sequential(clk, reset: rst | imgStart, [
      late < [late.getRange(0, 6), valid[4]].swizzle(),
      If(late[6], then: [ptr < ptr + 1]),
    ]);
    outportValid <= late[6];
    outportData <= out.selectIndex(ptr.getRange(0, 3));
    outportIdx <= (transposed ? [ptr.getRange(0, 3), ptr.getRange(3, 6)].swizzle() : ptr);
    // END-CORE
  }
}
// END-COMPONENT

Future<void> main(List<String> args) async {
  for (final (name, inWidth, outShift, transposed) in [('jpeg_idct_x', 16, 11, false), ('jpeg_idct_y', 32, 15, true)]) {
    final module = JpegIdct(Logic(), Logic(), Logic(), Logic(), Logic(),
        [for (var i = 0; i < 4; i++) Logic(width: inWidth)], Logic(width: 3),
        inWidth: inWidth, outShift: outShift, transposed: transposed, definitionName: name);
    await module.build();
    File('${args[0]}/$name.sv').writeAsStringSync(module.dumpSystemVerilog());
  }
}

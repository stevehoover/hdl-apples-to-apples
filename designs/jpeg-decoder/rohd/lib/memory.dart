// The decoder's RAM builder: jpeg-idct2d's and jpeg-output's identical memory() (../../../jpeg-idct2d/rohd/), moved
// here so that every stage shares one copy.

// BEGIN-COMPONENT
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
// END-COMPONENT

// core_jpeg's jpeg_dht in ROHD, in the host's configuration (SUPPORT_WRITABLE_DHT = 0): the four standard Huffman
// tables of ITU T.81 Annex K, generated at elaboration (in Dart) from the standard's own definitions, and a lookup
// registered for a cycle. (The original's DHT configuration port only accepts and ignores DHT segments here, so it's
// left out: jpeg_core accepts them itself.)

// BEGIN-COMPONENT
import 'package:rohd/rohd.dart';

// BEGIN-CORE
/// A Huffman table (T.81 Annex C): [bits], the number of codes of each length 1-16, and [huffval], the symbols in code
/// order, listed up to the 16-bit codes in the AC tables, whose symbols are every other run/size symbol (a run of
/// zeros in [7:4], a coefficient's size 1-10 in [3:0]) in increasing order.
class HuffmanTable {
  final List<int> bits, huffval;
  HuffmanTable(this.bits, List<int> listed)
      : huffval = [
          ...listed,
          for (var s = 0; s < 256; s++)
            if (s % 16 >= 1 && s % 16 <= 10 && !listed.contains(s)) s,
        ].take(bits.fold(0, (n, b) => n + b)).toList();

  /// The codes, as casez patterns ('z': any bit), with their symbols: the symbols take consecutive codes of each length
  /// in turn, and each length's first code is the previous length's next one, doubled.
  Iterable<(String, int len, int symbol)> get codes sync* {
    var code = 0, k = 0;
    for (var len = 1; len <= 16; len++, code <<= 1) {
      for (var j = 0; j < bits[len - 1]; j++, code++) {
        yield (code.toRadixString(2).padLeft(len, '0').padRight(16, 'z'), len, huffval[k++]);
      }
    }
  }

  /// The lookup of the next 16 bits [input]: the matching code's {length, symbol}, or 0 if none matches.
  Logic lookup(Logic input) {
    final result = Logic(name: 'code', width: 13);
    Combinational([
      CaseZ(input, [
        for (final (pattern, len, symbol) in codes)
          CaseItem(Const(LogicValue.ofString(pattern)), [result < (len << 8 | symbol)]),
      ], defaultItem: [result < 0]),
    ]);
    return result;
  }
}

/// T.81 K.3-K.6: luminance DC, luminance AC, chrominance DC, chrominance AC.
final standardTables = [
  HuffmanTable([0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0], [for (var s = 0; s < 12; s++) s]),
  HuffmanTable([0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125], [
    0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07, //
    0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xA1, 0x08, 0x23, 0x42, 0xB1, 0xC1, 0x15, 0x52, 0xD1, 0xF0, //
    0x24, 0x33, 0x62, 0x72, 0x82,
  ]),
  HuffmanTable([0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0], [for (var s = 0; s < 12; s++) s]),
  HuffmanTable([0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119], [
    0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71, //
    0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xA1, 0xB1, 0xC1, 0x09, 0x23, 0x33, 0x52, 0xF0, //
    0x15, 0x62, 0x72, 0xD1, 0x0A, 0x16, 0x24, 0x34, 0xE1, 0x25, 0xF1,
  ]),
];

// BEGIN-STITCH
class JpegDht extends Module {
  Logic get valid => output('lookup_valid_o'); // The request's result, a cycle later:
  Logic get width => output('lookup_width_o'); // the matching code's length (0 if none matches),
  Logic get value => output('lookup_value_o'); // and its symbol.

  JpegDht(Logic clk, Logic rst, Logic req, Logic table, Logic input) : super(definitionName: 'jpeg_dht') {
    clk = addInput('clk_i', clk);
    rst = addInput('rst_i', rst);
    req = addInput('lookup_req_i', req);
    table = addInput('lookup_table_i', table, width: 2); // An index into standardTables.
    input = addInput('lookup_input_i', input, width: 16); // The next 16 bits of the scan.
    final valid = addOutput('lookup_valid_o'), width = addOutput('lookup_width_o', width: 5);
    final value = addOutput('lookup_value_o', width: 8);
    // END-STITCH

    final results = [for (final t in standardTables) t.lookup(input)];
    valid <= flop(clk, req, reset: rst);
    final result = Logic(name: 'result', width: 13);
    Sequential(clk, [
      If(req, then: [result < results.selectIndex(table)]),
    ]);
    width <= result.getRange(8);
    value <= result.getRange(0, 8);
  }
}
// END-CORE
// END-COMPONENT

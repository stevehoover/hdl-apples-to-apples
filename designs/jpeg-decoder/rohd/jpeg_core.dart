// core_jpeg's jpeg_core (../SPEC.md) in ROHD: the whole baseline JPEG decoder, JPEG file bytes in and RGB pixels with
// their coordinates out, as a pipeline of Modules, one per stage of the original (in lib/):
//
//   JpegInput      markers and segments: DQT bodies to JpegDqt, the frame header's fields to the stages, scan bytes
//   JpegBitBuffer  the scan's next 32 bits, from any bit position
//   JpegMcuProc    Huffman decoding of each block's coefficients (with JpegDht, the standard tables generated in Dart
//                  from T.81 Annex K, and McuId, each block's kind and position)
//   JpegDqt        dequantization, and zig-zag order to row-major
//   JpegIdct2d     the 2-D IDCT (block buffers and JpegIdct, for rows and for columns)
//   JpegOutput     YCbCr to RGB (4:2:0 chroma upsampled) and the pixel output
//
// Flow control: the bit buffer holds back scan bytes when full; a block's decoding starts only when the IDCT can take
// it; the output stage holds back IDCT blocks when its buffers are full. Reused as a team reuses its own modules:
// JpegInput (jpeg-input), JpegIdct2d and JpegIdct (jpeg-idct2d, jpeg-idct) and JpegOutput (jpeg-output), with only
// code-tier markers changed and their memory() helper shared (each file's header says). The entropy decoding is new.
// Throughout, reset (and an image start) clears only control state, and the RAMs are registers built by memory()
// with the original's read timing. The original's writable Huffman tables (SUPPORT_WRITABLE_DHT) aren't implemented:
// the host uses the standard ones, and DHT segments are accepted and ignored, as there. Stages are connected by
// passing signals to their constructors, so signals fed back upstream (accepts, pops, lookup results) are declared
// first; JpegCore's core is stitching.
import 'dart:io';

// BEGIN-COMPONENT
import 'package:jpeg_decoder/jpeg_bitbuffer.dart';
import 'package:jpeg_decoder/jpeg_dht.dart';
import 'package:jpeg_decoder/jpeg_dqt.dart';
import 'package:jpeg_decoder/jpeg_idct.dart';
import 'package:jpeg_decoder/jpeg_input.dart';
import 'package:jpeg_decoder/jpeg_mcu_proc.dart';
import 'package:jpeg_decoder/jpeg_output.dart';
import 'package:rohd/rohd.dart';

class JpegCore extends Module {
  JpegCore(Logic clk, Logic rst, Logic inportValid, Logic inportData, Logic inportStrb, Logic inportLast,
      Logic outportAccept)
      : super(definitionName: 'jpeg_core') {
    clk = addInput('clk_i', clk);
    rst = addInput('rst_i', rst);
    inportValid = addInput('inport_valid_i', inportValid); // JPEG file bytes, four per word (AXI-Stream).
    inportData = addInput('inport_data_i', inportData, width: 32);
    inportStrb = addInput('inport_strb_i', inportStrb, width: 4);
    inportLast = addInput('inport_last_i', inportLast);
    outportAccept = addInput('outport_accept_i', outportAccept);
    addOutput('inport_accept_o');
    addOutput('outport_valid_o'); // A pixel.
    for (final port in ['width', 'height', 'pixel_x', 'pixel_y']) {
      addOutput('outport_${port}_o', width: 16);
    }
    for (final port in ['r', 'g', 'b']) {
      addOutput('outport_pixel_${port}_o', width: 8);
    }
    addOutput('idle_o');

    // BEGIN-CORE
    // BEGIN-STITCH
    final scanAccept = Logic(name: 'scan_accept'), bitsPop = Logic(name: 'bits_pop', width: 6);
    final lookupValid = Logic(name: 'lookup_valid'), lookupWidth = Logic(name: 'lookup_width', width: 5);
    final lookupValue = Logic(name: 'lookup_value', width: 8), blkSpace = Logic(name: 'blk_space');
    final idctAccept = Logic(name: 'idct_accept'), outputAccept = Logic(name: 'output_accept');

    final input = JpegInput(clk, rst, inportValid, inportData, inportStrb, inportLast, Const(1), Const(1), scanAccept);
    Logic img(String field) => input.output('img_${field}_o');
    final [imgStart, imgEnd, imgWidth, imgMode] = [for (final f in ['start', 'end', 'width', 'mode']) img(f)];
    final bits = JpegBitBuffer(clk, rst, imgStart, input.output('data_valid_o'), input.output('data_data_o'),
        input.output('data_last_o'), bitsPop);
    scanAccept <= bits.inAccept;

    final mcu = JpegMcuProc(clk, rst, imgStart, imgEnd, imgWidth, imgMode, bits.outValid, bits.outData, lookupValid,
        lookupWidth, lookupValue, blkSpace);
    bitsPop <= mcu.pop;
    final dht = JpegDht(clk, rst, mcu.lookupReq, mcu.lookupTable, mcu.lookupInput);
    lookupValid <= dht.valid;
    lookupWidth <= dht.width;
    lookupValue <= dht.value;

    final dqt = JpegDqt(clk, rst, imgStart, [img('dqt_table_y'), img('dqt_table_cb'), img('dqt_table_cr')],
        input.output('dqt_cfg_valid_o'), input.output('dqt_cfg_data_o'), input.output('dqt_cfg_last_o'),
        mcu.outValid, mcu.outData, mcu.outIdx, mcu.outId, mcu.outEob, idctAccept);
    blkSpace <= dqt.blkSpace;

    final idct = JpegIdct2d(clk, rst, imgStart, imgEnd, dqt.outValid, dqt.outData, dqt.outIdx, dqt.outEob,
        dqt.outId, outputAccept);
    idctAccept <= idct.output('inport_accept_o');

    final out = JpegOutput(clk, rst, imgStart, imgEnd, imgWidth, img('height'), imgMode,
        idct.output('outport_valid_o'), idct.output('outport_data_o'), idct.output('outport_idx_o'),
        idct.output('outport_id_o'), outportAccept);
    outputAccept <= out.output('inport_accept_o');
    // The ports, by name: the output stage's, and the input's accept.
    for (final port in outputs.keys) {
      output(port) <= (port == 'inport_accept_o' ? input : out).output(port);
    }
    // END-STITCH
    // END-CORE
  }
}
// END-COMPONENT

Future<void> main(List<String> args) async {
  final module = JpegCore(Logic(), Logic(), Logic(), Logic(width: 32), Logic(width: 4), Logic(), Logic());
  await module.build();
  File('${args[0]}/jpeg_core.sv').writeAsStringSync(module.dumpSystemVerilog());
}

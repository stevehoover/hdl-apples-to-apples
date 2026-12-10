// core_jpeg's jpeg_output (../SPEC.md) in ROHD: the decoder's output stage. The 2-D IDCT's samples (each block's 64
// in column order, with the block's id: its kind and position) are written by position into three block buffers, Y,
// Cb and Cr (OutputBuffer: a RAM, a level count and a one-sample output stage), and each Y block's id into a FIFO
// (IdFifo). Once a block is buffered in all three (4:2:0: a whole MCU), its pixels are read out one per cycle in
// raster order (in 4:2:0, each chroma sample for a 2x2 of pixels), converted to RGB and registered as the output, with
// their coordinates from the id. The sub-blocks are Modules, specialized by Dart constructor arguments and connected
// by passing signals to their constructors and reading their outputs back; their interfaces and instantiation are the
// stitching. ROHD has no memory primitive, so memory() builds one (library code, as is the FIFO). Behavior is the
// original's, quirks included (noted "Original:", as in ../systemverilog/jpeg_output.sv); reset clears only control
// state.
import 'dart:io';

// BEGIN-COMPONENT
import 'package:rohd/rohd.dart';

// BEGIN-CORE
enum Mode { monochrome, ycbcr444, ycbcr420, unsupported }

enum Kind { y, cb, cr, eoi } // eoi: the blocks after an image's last.

/// A block id's kind (its bits 31:30; then its position in blocks, y in 29:16 and x in 15:0).
LogicEnum<Kind> kindOf(Logic id) => LogicEnum(Kind.values)..gets(id.getRange(30));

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

/// A block buffer: a RAM of [blocks] 64-sample blocks, each sample written at its position in the block that the
/// write count has reached, and read out in order (raster order; for 4:2:0 [chroma], an MCU's pixels in turn) through
/// an output stage: the RAM's registered read and a skid register, which keeps a sample offered but not taken.
// BEGIN-STITCH
class OutputBuffer extends Module {
  Logic get data => output('data'); // The next sample (or, if there's none, the RAM's last read).
  Logic get level => output('level'); // Samples written and not yet popped (4:2:0 chroma: pixels, four per sample).

  OutputBuffer(Logic clk, Logic rst, Logic flush, Logic upsample, Logic push, Logic pushIdx, Logic pushData, Logic pop,
      {required int blocks, bool chroma = false})
      : super(definitionName: 'jpeg_output_buffer_$blocks') {
    clk = addInput('clk', clk);
    rst = addInput('rst', rst);
    flush = addInput('flush', flush); // (An image start.)
    upsample = addInput('upsample', upsample); // 4:2:0 chroma read order (and levels in pixels).
    push = addInput('push', push);
    pushIdx = addInput('push_idx', pushIdx, width: 6); // The sample's position in its block.
    pushData = addInput('push_data', pushData, width: 32);
    pop = addInput('pop', pop);
    final data = addOutput('data', width: 32), level = addOutput('level', width: 32);
    // END-STITCH
    final aw = (blocks * 64 - 1).bitLength;
    final wrPtr = Logic(name: 'wr_ptr', width: aw), rdPtr = Logic(name: 'rd_ptr', width: aw);
    final rdValid = Logic(name: 'rd_valid'), skid = Logic(name: 'skid');
    final valid = rdValid | skid, popped = pop & valid;

    // The level: 32 bits, as the original's, since after an image's last pixel a 4:2:0 chroma level grows unbounded.
    final pushed = cases([push, upsample].concat(), {2: 1, 3: 4}, width: 32, defaultValue: 0);
    Sequential(clk, reset: rst | flush, [
      If(push | popped, then: [level < level + pushed - popped.zeroExtend(32)]),
    ]);

    // A read is taken (the address advances) when there's a sample to read and the output stage is free or being
    // popped. (Original: a chroma buffer reads while its level counts more than one sample, including the one in its
    // output stage; the Y buffer while its write count is ahead of its reads.)
    final advance = (chroma ? level.gt(1) : wrPtr.neq(rdPtr)) & (~valid | pop);

    // 4:2:0 chroma: pixel p of an MCU (in Y block p[7:6], row p[5:3], column p[2:0]) reads row {p[7], p[5:4]} and
    // column {p[6], p[2:1]} of the chroma block in slot mcu, which advances every 256 pixels. upAddr holds the next
    // read's position. (Original: a flush doesn't clear it, so an image's first read can use the last's.)
    Logic chromaPos(Logic p) => [p[7], p.getRange(4, 6), p[6], p.getRange(1, 3)].concat();
    final pix = Logic(name: 'pix', width: 8), mcu = Logic(name: 'mcu', width: aw - 6);
    final upAddr = Logic(name: 'up_addr', width: 6);
    Sequential(clk, reset: rst | flush, [
      If(push, then: [wrPtr < wrPtr + 1]),
      If(advance, then: [
        rdPtr < rdPtr + 1,
        pix < pix + 1,
        If(pix.eq(255), then: [mcu < mcu + 1]),
      ]),
    ]);
    Sequential(clk, reset: rst, [
      If(advance, then: [upAddr < chromaPos(pix + 1)]),
    ]);

    // The RAM: written whenever a sample comes (a flush doesn't stop it), and read every cycle, registered.
    // (Original: the read isn't held, and a pop with no sample shows it.)
    // BEGIN-STITCH
    final ram = memory(clk, push, [wrPtr.getRange(6), pushIdx].concat(), pushData, blocks * 64, 'ram');
    // END-STITCH
    final rdData = flop(clk, ram(mux(upsample, [mcu, upAddr].concat(), rdPtr))).named('rd_data');

    // The output stage: the sample read (if a read was taken), or the skid register's, which takes a read sample that
    // isn't popped and holds it until it is.
    final skidData = Logic(name: 'skid_data', width: 32);
    Sequential(clk, reset: rst | flush, [rdValid < advance, skid < valid & ~pop]);
    Sequential(clk, [
      If(rdValid & ~skid & ~pop, then: [skidData < rdData]),
    ]);
    data <= mux(skid, skidData, rdData);
  }
}

/// A FIFO of [depth] (a power of 2) values (pushes when full are dropped), its head readable even when empty. (Not
/// ROHD-HCL's Fifo: its storage, a RegisterFile, resets every entry, and it doesn't drop pushes when full.)
// BEGIN-LIBRARY
class IdFifo extends Module {
  Logic get valid => output('valid');
  Logic get head => output('head');

  IdFifo(Logic clk, Logic rst, Logic flush, Logic push, Logic data, Logic pop, {required int depth})
      : super(definitionName: 'jpeg_output_fifo') {
    clk = addInput('clk', clk);
    rst = addInput('rst', rst);
    flush = addInput('flush', flush);
    push = addInput('push', push);
    data = addInput('data', data, width: data.width);
    pop = addInput('pop', pop);
    final valid = addOutput('valid'), head = addOutput('head', width: data.width);
    final aw = (depth - 1).bitLength;
    final wrPtr = Logic(name: 'wr_ptr', width: aw), rdPtr = Logic(name: 'rd_ptr', width: aw);
    final count = Logic(name: 'count', width: aw + 1);
    final clear = rst | flush, pushed = push & count.neq(depth), popped = pop & valid;
    Sequential(clk, reset: clear, [
      If(pushed, then: [wrPtr < wrPtr + 1]),
      If(popped, then: [rdPtr < rdPtr + 1]),
      If(pushed ^ popped, then: [count < mux(pushed, count + 1, count - 1)]),
    ]);
    valid <= count.neq(0);
    head <= memory(clk, pushed & ~clear, wrPtr, data, depth, 'mem')(rdPtr);
  }
}
// END-LIBRARY
// END-CORE

class JpegOutput extends Module {
  JpegOutput(Logic clk, Logic rst, Logic imgStart, Logic imgEnd, Logic imgWidth, Logic imgHeight, Logic imgMode,
      Logic inportValid, Logic inportData, Logic inportIdx, Logic inportId, Logic outportAccept)
      : super(definitionName: 'jpeg_output') {
    clk = addInput('clk_i', clk);
    rst = addInput('rst_i', rst);
    imgStart = addInput('img_start_i', imgStart);
    addInput('img_end_i', imgEnd); // (Unused, as in the original.)
    imgWidth = addInput('img_width_i', imgWidth, width: 16);
    imgHeight = addInput('img_height_i', imgHeight, width: 16);
    imgMode = addInput('img_mode_i', imgMode, width: 2);
    inportValid = addInput('inport_valid_i', inportValid);
    inportData = addInput('inport_data_i', inportData, width: 32);
    inportIdx = addInput('inport_idx_i', inportIdx, width: 6);
    inportId = addInput('inport_id_i', inportId, width: 32);
    outportAccept = addInput('outport_accept_i', outportAccept);
    final inportAccept = addOutput('inport_accept_o');
    final outportValid = addOutput('outport_valid_o');
    final outportWidth = addOutput('outport_width_o', width: 16);
    final outportHeight = addOutput('outport_height_o', width: 16);
    final pixelX = addOutput('outport_pixel_x_o', width: 16), pixelY = addOutput('outport_pixel_y_o', width: 16);
    final pixelR = addOutput('outport_pixel_r_o', width: 8);
    final pixelG = addOutput('outport_pixel_g_o', width: 8);
    final pixelB = addOutput('outport_pixel_b_o', width: 8);
    final idle = addOutput('idle_o');

    // BEGIN-CORE
    // Samples go to their kind's buffer, end-of-image blocks' to all three; each Y block's id, with its first sample,
    // to the FIFO.
    final inKind = kindOf(inportId), mode = LogicEnum(Mode.values)..gets(imgMode);
    Logic pushes(Kind kind) => inportValid & (inKind.eq(kind) | inKind.eq(Kind.eoi));
    final pushY = pushes(Kind.y), upsample = mode.eq(Mode.ycbcr420);
    final active = Logic(name: 'active'), pix = Logic(name: 'pix', width: 6), quad = Logic(name: 'quad', width: 2);
    final pop = active & (~outportValid | outportAccept);

    // BEGIN-STITCH
    final y = OutputBuffer(clk, rst, imgStart, Const(0), pushY, inportIdx, inportData, pop, blocks: 8);
    final cb = OutputBuffer(clk, rst, imgStart, upsample, pushes(Kind.cb), inportIdx, inportData, pop,
        blocks: 4, chroma: true);
    final cr = OutputBuffer(clk, rst, imgStart, upsample, pushes(Kind.cr), inportIdx, inportData, pop,
        blocks: 4, chroma: true);
    final ids = IdFifo(clk, rst, imgStart, pushY & inportIdx.eq(0), inportId, pop & pix.eq(63), depth: 8);
    final id = ids.head; // The oldest Y block's: the one being output.
    // END-STITCH
    final idKind = kindOf(id);

    // Blocks are taken while there's room for two more Y blocks and a chroma block's worth of 4:2:0 pixels, and always
    // once idle. (Original: the Cr level stands for both chroma buffers'.)
    inportAccept <= y.level.lte(384) & cr.level.lte(128) | idle;

    // Read-out: a block's 64 pixels (pix), one per cycle that the output register is free, from when it's buffered
    // (4:2:0: its whole MCU, for the first of the MCU's four Y blocks, counted by quad). (Original: an unsupported
    // mode waits as 4:2:0 does.)
    Logic buffered(int n) => y.level.gte(n) & cb.level.gte(n) & cr.level.gte(n);
    Sequential(clk, reset: rst | imgStart, [
      If.block([
        Iff(~active, [
          If.block([
            Iff(mode.eq(Mode.monochrome), [active < y.level.gte(64)]),
            ElseIf(mode.eq(Mode.ycbcr444), [active < buffered(64)]),
            Else([active < quad.neq(0) | buffered(256)]),
          ]),
        ]),
        ElseIf(pop, [
          pix < pix + 1,
          If(pix.eq(63), then: [
            active < 0,
            If(upsample, then: [quad < quad + 1]),
          ]),
        ]),
      ]),
    ]);

    // Color conversion (JFIF YCbCr to RGB, coefficients in 1/4096ths; samples are centered on 0), saturated.
    Logic saturate(Logic v) =>
        mux(v[-1], Const(0, width: 8), mux(v.getRange(8).neq(0), Const(255, width: 8), v.getRange(0, 8)));
    final luma = y.data + 128, mono = mode.eq(Mode.monochrome);
    Logic times(Logic c, int k) => c * k >> 12;
    final r = mux(mono, luma, luma + times(cr.data, 5743)); // 1.402 Cr
    final g = mux(mono, luma, luma - times(cb.data, 1410) - times(cr.data, 2925)); // 0.34414 Cb, 0.71414 Cr
    final b = mux(mono, luma, luma + times(cb.data, 7258)); // 1.772 Cb

    // The output pixel, registered as it's popped (at its block's position x 8, plus its column and row), valid
    // unless it's an end-of-image block's.
    Sequential(clk, reset: rst, [
      If(~outportValid | outportAccept, then: [outportValid < active & idKind.neq(Kind.eoi)]),
    ]);
    Sequential(clk, [
      If(pop, then: [
        pixelX < [id.getRange(0, 13), pix.getRange(0, 3)].concat(),
        pixelY < [id.getRange(16, 29), pix.getRange(3)].concat(),
        pixelR < saturate(r),
        pixelG < saturate(g),
        pixelB < saturate(b),
      ]),
    ]);

    // Idle from reset, and from when an end-of-image block is the oldest, until the next image.
    Sequential(clk, reset: rst, resetValues: {idle: 1}, [
      If.block([
        Iff(imgStart, [idle < 0]),
        ElseIf(ids.valid & idKind.eq(Kind.eoi), [idle < 1]),
      ]),
    ]);
    // END-CORE

    outportWidth <= imgWidth;
    outportHeight <= imgHeight;
  }
}
// END-COMPONENT

Future<void> main(List<String> args) async {
  final module = JpegOutput(Logic(), Logic(), Logic(), Logic(), Logic(width: 16), Logic(width: 16), Logic(width: 2),
      Logic(), Logic(width: 32), Logic(width: 6), Logic(width: 32), Logic());
  await module.build();
  File('${args[0]}/jpeg_output.sv').writeAsStringSync(module.dumpSystemVerilog());
}

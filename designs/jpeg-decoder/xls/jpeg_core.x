// core_jpeg's jpeg_core (../SPEC.md) in DSLX (XLS): the whole baseline JPEG decoder, JPEG file bytes in and RGB
// pixels with their coordinates out, as a pipeline of the original's modules:
//
//   jpeg_input      markers and segments: DQT bodies to jpeg_dqt, the frame header's fields to the stages, scan bytes
//   jpeg_bitbuffer  the scan's next 32 bits, from any bit position
//   jpeg_mcu_proc   Huffman decoding of each block's coefficients (with jpeg_dht, the standard tables built at
//                   compile time from T.81 Annex K, and jpeg_mcu_id, each block's kind and position)
//   jpeg_dqt        dequantization, and zig-zag order to row-major
//   jpeg_idct       the 2-D IDCT (block buffers and idct's 1-D IDCT, for rows and for columns)
//   jpeg_output     YCbCr to RGB (4:2:0 chroma upsampled) and the pixel output
//
// One proc, scheduled (codegen.flags) as one stage without I/O flops, so that each activation is one cycle, whose state
// is the stages' state structs; each stage is a step function over its struct (its next state, from its state and its
// inputs), with functions of its state alone for the outputs another stage needs before it steps. Not procs joined by
// channels, XLS's means of composition (as in this HDL's jpeg-idct2d): every pair of neighboring stages here is coupled
// both ways in the same cycle (the bit buffer's accept to the parser, the bits consumed to the bit buffer, the lookup's
// request and result, the dequantizer's block space, the IDCT's and output stage's accepts), and a proc's input
// readiness is its outputs' readiness, so procs in such a cycle would form a combinational loop of readies
// (../../../toolchains/xls/README.md). Functions are DSLX's other means of reuse, so the reused designs' procs became
// step functions (each file's header says how; the logic is unchanged but for a workaround of an XLS optimizer bug in
// jpeg_idct.x and the write enables below). The ports are two always-valid channels, a struct of the inputs and one of
// the outputs, which adapter.sv unpacks into the original's ports, as for jpeg-input and jpeg-output.
//
// Flow control, as the original's: the bit buffer holds back scan bytes when full; a block's decoding starts only
// when the IDCT can take it; the output stage holds back IDCT blocks when its buffers are full. All state resets,
// memories included (XLS has no opting out). The original's writable Huffman tables (SUPPORT_WRITABLE_DHT) aren't
// implemented: the host uses the standard ones, and DHT segments are accepted and ignored, as there. This proc only
// connects the stages: its core is stitching.
//
// Write enables: an array's conditional write is `update(a, !we ++ i, v)`, its index out of range (a no-op) when not
// writing, not `if we { update(a, i, v) } else { a }`, which XLS's optimizer turns into a write every cycle of `if we
// { v } else { a[i] }`: a second read of the array, at the write address, which hides the write enable from
// synthesis. So does a `match` of array updates (idct.x's results), selected AND-OR. Without the enables, synthesis
// can't merge bits always written equal (the IDCT results' sign extension, in its registers and the output RAMs).
// BEGIN-COMPONENT
#![feature(explicit_state_access)]

import idct;
import jpeg_bitbuffer;
import jpeg_dht;
import jpeg_dqt;
import jpeg_idct;
import jpeg_input;
import jpeg_mcu_proc;
import jpeg_output;

pub struct Inputs { inport_valid: bool, inport_data: u32, inport_strb: u4, inport_last: bool, outport_accept: bool }

// The outputs are the output stage's, with the parser's inport_accept.
pub proc jpeg_core {
    inputs: chan<Inputs> in,
    outputs: chan<jpeg_output::Outputs> out,
    // BEGIN-CORE
    // BEGIN-STITCH
    parser: jpeg_input::Parser,
    bitbuffer: jpeg_bitbuffer::BitBuffer,
    dht: jpeg_dht::Dht,
    mcu_proc: jpeg_mcu_proc::McuProc,
    dqt: jpeg_dqt::Dqt,
    idct2d: jpeg_idct::Idct2d,
    output: jpeg_output::Output,
    // END-STITCH
    // END-CORE
}

impl jpeg_core {
    fn new(inputs: chan<Inputs> in, outputs: chan<jpeg_output::Outputs> out) -> Self {
        Self {
            inputs, outputs,
            // BEGIN-CORE
            // BEGIN-STITCH
            parser: jpeg_input::PARSER, bitbuffer: zero!<jpeg_bitbuffer::BitBuffer>(), dht: zero!<jpeg_dht::Dht>(),
            mcu_proc: jpeg_mcu_proc::MCU_PROC, dqt: jpeg_dqt::DQT, idct2d: zero!<jpeg_idct::Idct2d>(),
            output: jpeg_output::OUTPUT,
            // END-STITCH
            // END-CORE
        }
    }

    fn next(self) {
        let (tok, i) = recv(join(), self.inputs);
        // BEGIN-CORE
        // BEGIN-STITCH
        let (parser, bitbuffer, dht, mcu_proc, dqt, idct2d, output) = (
            read(self.parser), read(self.bitbuffer), read(self.dht), read(self.mcu_proc), read(self.dqt),
            read(self.idct2d), read(self.output),
        );
        let (parser, img) = jpeg_input::parser_next(parser, jpeg_input::Inputs {
            inport_valid: i.inport_valid, inport_data: i.inport_data, inport_strb: i.inport_strb,
            inport_last: i.inport_last, dqt_cfg_accept: true, dht_cfg_accept: true,
            data_accept: jpeg_bitbuffer::accepting(bitbuffer),
        });
        write(self.parser, parser);

        let bits_valid = jpeg_bitbuffer::valid(bitbuffer);
        let window = jpeg_bitbuffer::next_bits(bitbuffer);
        write(self.bitbuffer, jpeg_bitbuffer::bitbuffer_next(
            bitbuffer, img.img_start, img.data_valid, img.data_data, img.data_last, jpeg_mcu_proc::pop(mcu_proc)));
        let (req, table, input) = jpeg_mcu_proc::lookup(mcu_proc, bits_valid, window);
        write(self.dht, jpeg_dht::dht_next(dht, req, table, input));
        write(self.mcu_proc, jpeg_mcu_proc::mcu_proc_next(
            mcu_proc, img.img_start, img.img_end, img.img_width, img.img_mode, bits_valid, window, dht,
            jpeg_dqt::blk_space(dqt, jpeg_idct::inport_accept(idct2d))));
        write(self.dqt, jpeg_dqt::dqt_next(
            dqt, img.img_start, img.img_dqt_table_y, img.img_dqt_table_cb, img.img_dqt_table_cr, img.dqt_cfg_valid,
            img.dqt_cfg_data, img.dqt_cfg_last, jpeg_mcu_proc::coefficient(mcu_proc)));

        let c = jpeg_dqt::coefficient(dqt);
        write(self.idct2d, jpeg_idct::idct2d_next(
            idct2d, img.img_start, c.valid, idct::Sample<16> { data: c.data as s16, idx: c.idx }, c.eob, c.id,
            jpeg_output::inport_accept(output)));
        let (sample_valid, sample) = jpeg_idct::result(idct2d);
        let (output, o) = jpeg_output::output_next(output, jpeg_output::Inputs {
            img_start: img.img_start, img_mode: img.img_mode, img_width: img.img_width, img_height: img.img_height,
            inport_valid: sample_valid, inport_data: sample.data as u32, inport_idx: sample.idx, inport_id: sample.id,
            outport_accept: i.outport_accept,
        });
        write(self.output, output);
        // END-STITCH
        // END-CORE
        send(tok, self.outputs, jpeg_output::Outputs { inport_accept: img.inport_accept, ..o });
    }
}
// END-COMPONENT

// core_jpeg's jpeg_core (../SPEC.md) in Kanagawa: the whole baseline JPEG decoder, JPEG file bytes in and RGB pixels
// with their coordinates out, as a pipeline of the original's stages:
//
//   JpegInput  markers and segments: DQT bodies to Dqt, the frame header's fields to the stages, scan bytes
//   BitBuffer  the scan's next 32 bits, from any bit position
//   McuProc    Huffman decoding of each block's coefficients (with Dht, the standard tables built at compile time from
//              T.81 Annex K, and McuId, each block's kind and position)
//   Dqt        dequantization, and zig-zag order to row-major
//   JpegIdct   the 2-D IDCT (block buffers and Idct, for rows and for columns)
//   JpegOutput YCbCr to RGB (4:2:0 chroma upsampled) and the pixel output
//
// Flow control: the bit buffer holds back scan bytes when full; a block's decoding starts only when the IDCT can take
// it; the output stage holds back IDCT blocks when its buffers are full. Reused as a team reuses its own modules:
// JpegInput (jpeg-input), JpegIdct and Idct (jpeg-idct2d, jpeg-idct) and JpegOutput (jpeg-output), each file's header
// saying what changed. The entropy decoding is new. As for the other designs (toolchains/kanagawa/README.md), the
// cycle-level timing is RTL in Kanagawa syntax: each stage is a class with an inline method, cycle, computing one
// clock cycle from its inputs (arguments) to its outputs (its result), its registers being members; the top's is
// called every cycle by a [[latency(0)]] method, and adapter.sv gives it jpeg_core's name and ports, with rst_i an
// argument (Kanagawa's own reset is followed by a startup sequence). A stage's outputs are its registers' values (or
// the inputs' for JpegInput), so calling the stages in dataflow order composes them, except for the ready signals that
// flow back: each is an accessor of the stage it comes from (reading its registers), called before that stage's cycle.
// Throughout, reset (and an image start) clears only control state, and the RAMs are register arrays read with the
// original's timing (a [[latency(0)]] method can't access Kanagawa's memory type). The original's writable Huffman
// tables (SUPPORT_WRITABLE_DHT) aren't implemented: the host uses the standard ones, and DHT segments are accepted and
// ignored, as there.
import jpeg_input
import jpeg_bitbuffer
import jpeg_mcu_proc
import jpeg_dqt
import jpeg_idct
import jpeg_output

// BEGIN-COMPONENT
// The decoder's outputs.
struct Outputs
{
    bool inport_accept;
    bool outport_valid;  // A pixel.
    uint16 outport_width;
    uint16 outport_height;
    Pixel outport_pixel;
    bool idle;
}

class JpegCore
{
private:
    // BEGIN-CORE
    // BEGIN-STITCH
    JpegInput _input;
    BitBuffer _bits;
    McuProc _mcu;
    Dqt _dqt;
    JpegIdct _idct;
    JpegOutput _output;
    // END-STITCH
    // END-CORE

public:
    inline Outputs cycle(bool reset, bool inport_valid, uint32 inport_data, uint4 inport_strb, bool inport_last,
                         bool outport_accept)
    {
        // BEGIN-CORE
        // BEGIN-STITCH
        const auto in = _input.cycle(reset, inport_valid, inport_data, inport_strb, inport_last, true, true,
                                     _bits.accept());
        const auto mode = cast<Mode>(in.img_mode);
        const auto bits = _bits.cycle(reset, in.img_start, in.data_valid, in.data_data, in.data_last, _mcu.pop());
        const bool idct_accept = _idct.inport_accept();
        const auto coeff = _mcu.cycle(reset, in.img_start, in.img_end, in.img_width, mode, bits,
                                      _dqt.blk_space(idct_accept));
        const auto dq = _dqt.cycle(reset, in.img_start, in.img_dqt_table_y, in.img_dqt_table_cb, in.img_dqt_table_cr,
                                   in.dqt_cfg_valid, in.dqt_cfg_data, in.dqt_cfg_last, coeff);
        const auto sample = _idct.cycle(reset, in.img_start, dq.valid, dq.data, dq.idx, dq.eob,
                                        reinterpret_cast<uint32>(dq.id), _output.inport_accept());
        const auto out = _output.cycle(reset, in.img_start, in.img_width, in.img_height, mode, sample.outport_valid,
                                       sample.outport_data, sample.outport_idx,
                                       reinterpret_cast<BlockId>(sample.outport_id), outport_accept);
        // END-STITCH
        // END-CORE
        return {in.inport_accept, out.outport_valid, out.outport_width, out.outport_height, out.outport_pixel,
                out.idle};
    }
}
// END-COMPONENT

// The module: one cycle per call of a [[latency(0)]] method (combinational, and not callable from Kanagawa), which
// adapter.sv calls every cycle.
class JpegCoreModule
{
private:
    JpegCore _jpeg_core;

public:
    [[latency(0)]] Outputs cycle(bool reset, bool inport_valid, uint32 inport_data, uint4 inport_strb, bool inport_last,
                                 bool outport_accept)
    {
        return _jpeg_core.cycle(reset, inport_valid, inport_data, inport_strb, inport_last, outport_accept);
    }
}

[[name("jpeg_core_kanagawa")]] export JpegCoreModule;

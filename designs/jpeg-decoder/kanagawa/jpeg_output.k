// core_jpeg's jpeg_output (../../jpeg-output/SPEC.md) in Kanagawa: the decoder's output stage. The 2-D IDCT's samples
// (each block's 64 in column order, with the block's id: its kind and position) are written by position into three
// block buffers, Y, Cb and Cr (Buffer: a RAM, a level count and a one-sample output stage), and each Y block's id into
// a FIFO (Fifo). Once a block is buffered in all three (4:2:0: a whole MCU), its pixels are read out one per cycle in
// raster order (in 4:2:0, each chroma sample for a 2x2 of pixels), converted to RGB and registered as the output, with
// their coordinates from the id. Behavior is the original's, quirks included (noted "Original:"), with the
// SystemVerilog design's structure; reset clears only control state.
// As for the other designs (toolchains/kanagawa/README.md), the cycle-level timing is RTL in Kanagawa syntax: each
// class has an inline method, cycle, computing one clock cycle from its inputs (arguments) to its outputs (its
// result), its registers being members; the top's is called every cycle by a [[latency(0)]] method, and adapter.sv
// gives it jpeg_output's name and ports, with rst_i an argument (Kanagawa's own reset is followed by a startup
// sequence). The sub-blocks' outputs are their registers' values, so the top computes their inputs from its own
// registers and calls them; a member read after a write sees the new value, so each cycle reads what it needs (the
// RAM included) before writing. The RAMs are register arrays: a [[latency(0)]] method can't access Kanagawa's memory
// type.

// Copied from the jpeg-output design (../../jpeg-output/kanagawa/jpeg_output.k) as a team reuses its own modules: here
// a sub-block of jpeg_core (jpeg_core.k), so the host wrapper (JpegOutputModule, its export) isn't needed. Besides the
// module declaration (which also exports the block id's types, for the stages before) and the code-tier markers (its
// interface, Outputs and cycle's header, and its outputs' wiring are stitching here: METRICS.md "Code tiers"), one
// change for composition: the input accept is an accessor, inport_accept() (with Buffer's level()), as the stage before
// needs it before this one's cycle is called.
module jpeg_output
    { JpegOutput
    , Mode
    , Kind
    , BlockId
    , Pixel
    }

// BEGIN-COMPONENT
// BEGIN-CORE
// A block buffer: a RAM of Blocks 64-sample blocks, each sample written at its position in the block that the write
// count has reached, and read out in order (raster order; for 4:2:0 chroma, an MCU's pixels in turn) through an
// output stage: the RAM's registered read and a skid register, which keeps a sample offered but not taken.
// BEGIN-STITCH
struct BufferOut
{
    int32 data;  // The next sample (or, if there's none, the RAM's last read).
    uint32 level;  // Samples written and not yet popped (4:2:0 chroma: pixels, four per sample).
}

template <auto Blocks, bool Chroma>
class Buffer
{
    // END-STITCH
private:
    using Addr = index_t<Blocks * 64>;

    // 4:2:0 chroma: pixel p of an MCU (in Y block p[7:6], row p[5:3], column p[2:0]) reads row {p[7], p[5:4]} and
    // column {p[6], p[2:1]} of the chroma block in slot _mcu, which advances every 256 pixels. _up_addr holds the
    // next read's position. (Original: a flush doesn't clear it, so an image's first read can use the last's.)
    inline uint6 chroma_pos(uint8 p)
    {
        const auto b = cast<uint1[8]>(p);
        return concat(b[7], b[5], b[4], b[6], b[2], b[1]);
    }

    int32[Blocks * 64] _ram;
    Addr _wr_ptr;
    Addr _rd_ptr;
    int32 _rd_data;
    int32 _skid_data;
    bool _rd_valid;
    bool _skid;
    // The level: 32 bits, as the original's, since after an image's last pixel a 4:2:0 chroma level grows unbounded.
    uint32 _level;
    uint8 _pix;
    index_t<Blocks> _mcu;
    uint6 _up_addr;

public:
    // BEGIN-STITCH
    inline uint32 level()
    {
        return _level;
    }

    inline BufferOut cycle(bool reset, bool flush, bool upsample, bool push, uint6 push_idx, int32 push_data,
                           bool pop)
    {
        // END-STITCH
        const auto wr_ptr = _wr_ptr;
        const auto rd_ptr = _rd_ptr;
        const auto rd_data = _rd_data;
        const auto level = _level;
        const auto pix = _pix;
        const bool rd_valid = _rd_valid;
        const bool skid = _skid;
        const bool valid = rd_valid || skid;
        const BufferOut out = {skid ? _skid_data : rd_data, level};

        // A read is taken (the address advances) when there's a sample to read and the output stage is free or
        // being popped. (Original: a chroma buffer reads while its level counts more than one sample, including the
        // one in its output stage; the Y buffer while its write count is ahead of its reads.)
        const bool read_ok = Chroma ? level > 1 : wr_ptr != rd_ptr;
        const bool advance = read_ok && (!valid || pop);

        // The RAM: read every cycle, registered, then written whenever a sample comes (a flush doesn't stop it).
        // (Original: the read isn't held, and a pop with no sample shows it.)
        _rd_data = _ram[upsample ? concat(_mcu, _up_addr) : rd_ptr];
        if (push)
        {
            _ram[concat(cast<index_t<Blocks>>(wr_ptr >> 6), push_idx)] = push_data;
        }

        if (reset || flush)
        {
            _level = 0;
            _wr_ptr = 0;
            _rd_ptr = 0;
            _pix = 0;
            _mcu = 0;
            _rd_valid = false;
            _skid = false;
        }
        else
        {
            if (push || pop && valid)
            {
                _level = level + (push ? (upsample ? 4 : 1) : 0) - (pop && valid ? 1 : 0);
            }
            if (push)
            {
                _wr_ptr = wr_ptr + 1;
            }
            if (advance)
            {
                _rd_ptr = rd_ptr + 1;
                _pix = pix + 1;
                if (pix == 255)
                {
                    _mcu++;
                }
            }
            _rd_valid = advance;
            _skid = valid && !pop;
        }
        if (reset)
        {
            _up_addr = 0;
        }
        else if (advance)
        {
            _up_addr = chroma_pos(pix + 1);
        }
        // The skid register takes a read sample that isn't popped and holds it until it is.
        if (rd_valid && !skid && !pop)
        {
            _skid_data = rd_data;
        }
        return out;
    }
}

// A FIFO of Depth values of type T (pushes when full are dropped), its head readable even when empty. Hand-built:
// the library's FIFOs (data.fifo) store entries in a memory, which a [[latency(0)]] method can't access, enqueue
// through non-inline methods, which it can't call, and have no clear.
// BEGIN-LIBRARY
template <typename T, auto Depth>
class Fifo
{
private:
    T[Depth] _mem;
    index_t<Depth> _wr_ptr;
    index_t<Depth> _rd_ptr;
    count_t<Depth> _count;

public:
    inline optional<T> cycle(bool reset, bool flush, bool push, T data, bool pop)
    {
        const auto count = _count;
        const bool valid = count != 0;
        const auto head = make_optional(valid, _mem[_rd_ptr]);
        const bool do_push = push && count != Depth;
        const bool do_pop = pop && valid;
        if (reset || flush)
        {
            _wr_ptr = 0;
            _rd_ptr = 0;
            _count = 0;
        }
        else
        {
            if (do_push)
            {
                _mem[_wr_ptr] = data;
                _wr_ptr++;
            }
            if (do_pop)
            {
                _rd_ptr++;
            }
            if (do_push != do_pop)
            {
                _count = do_push ? count + 1 : count - 1;
            }
        }
        return head;
    }
}
// END-LIBRARY

enum Mode : uint2 { Monochrome, YCbCr444, YCbCr420, Unsupported }

enum Kind : uint2 { Y, Cb, Cr, Eoi }  // Eoi: the blocks after an image's last.

struct BlockId
{
    uint16 x;  // The block's position, in blocks.
    uint14 y;
    Kind kind;
}

struct Pixel
{
    uint16 x;
    uint16 y;
    uint8 r;
    uint8 g;
    uint8 b;
}

inline uint8 saturate(int32 v)
{
    return v < 0 ? 0 : v > 255 ? 255 : cast<uint8>(v);
}

// The stage's outputs.
// BEGIN-STITCH
struct Outputs
{
    bool inport_accept;
    bool outport_valid;
    uint16 outport_width;
    uint16 outport_height;
    Pixel outport_pixel;
    bool idle;
}

class JpegOutput
{
private:
    Buffer<8, false> _y;
    Buffer<4, true> _cb;
    Buffer<4, true> _cr;
    Fifo<BlockId, 8> _ids;
    // END-STITCH
    bool _active;
    uint6 _pix;
    uint2 _quad;
    bool _outport_valid;
    Pixel _pixel;
    bool _idle;

public:
    // Blocks are taken while there's room for two more Y blocks and a chroma block's worth of 4:2:0 pixels, and
    // always once idle. (Original: the Cr level stands for both chroma buffers'.)
    // BEGIN-STITCH
    inline bool inport_accept()
    {
        // END-STITCH
        return _y.level() <= 384 && _cr.level() <= 128 || _idle;
    }

    // BEGIN-STITCH
    inline Outputs cycle(bool reset, bool img_start, uint16 img_width, uint16 img_height, Mode img_mode,
                         bool inport_valid, int32 inport_data, uint6 inport_idx, BlockId inport_id,
                         bool outport_accept)
    {
        // END-STITCH
        // Samples go to their kind's buffer, end-of-image blocks' to all three; each Y block's id, with its first
        // sample, to the FIFO.
        const auto kind = inport_id.kind;
        const bool push_y = inport_valid && (kind == Kind::Y || kind == Kind::Eoi);
        const bool push_cb = inport_valid && (kind == Kind::Cb || kind == Kind::Eoi);
        const bool push_cr = inport_valid && (kind == Kind::Cr || kind == Kind::Eoi);
        const bool push_id = push_y && inport_idx == 0;
        const bool upsample = img_mode == Mode::YCbCr420;

        // Read-out: a block's 64 pixels (pix), one per cycle that the output register is free, from when it's
        // buffered (4:2:0: its whole MCU, for the first of the MCU's four Y blocks, counted by quad).
        const bool active = _active;
        const auto pix = _pix;
        const bool outport_valid = _outport_valid;
        const auto pixel = _pixel;
        const bool idle = _idle;
        const bool accept = inport_accept();
        const bool pop = active && (!outport_valid || outport_accept);
        const bool pop_id = pop && pix == 63;

        // BEGIN-STITCH
        const auto y = _y.cycle(reset, img_start, false, push_y, inport_idx, inport_data, pop);
        const auto cb = _cb.cycle(reset, img_start, upsample, push_cb, inport_idx, inport_data, pop);
        const auto cr = _cr.cycle(reset, img_start, upsample, push_cr, inport_idx, inport_data, pop);
        const auto id = _ids.cycle(reset, img_start, push_id, inport_id, pop_id);  // The oldest Y block's.
        // END-STITCH

        // (Original: an unsupported mode waits as 4:2:0 does.)
        if (reset || img_start)
        {
            _active = false;
            _pix = 0;
            _quad = 0;
        }
        else if (!active)
        {
            switch (img_mode)
            {
            case Mode::Monochrome:
                _active = y.level >= 64;
                break;
            case Mode::YCbCr444:
                _active = y.level >= 64 && cb.level >= 64 && cr.level >= 64;
                break;
            default:
                _active = _quad != 0 || y.level >= 256 && cb.level >= 256 && cr.level >= 256;
                break;
            }
        }
        else if (pop)
        {
            _pix = pix + 1;
            if (pix == 63)
            {
                _active = false;
                if (upsample)
                {
                    _quad++;
                }
            }
        }

        // Color conversion (JFIF YCbCr to RGB, coefficients in 1/4096ths; samples are centered on 0), saturated, in
        // the original's 32-bit arithmetic (Kanagawa's widens: the products are narrowed before the shift).
        const int32 luma = 128 + y.data;
        int32 r = luma;
        int32 g = luma;
        int32 b = luma;
        if (img_mode != Mode::Monochrome)
        {
            r = luma + (cast<int32>(cr.data * 5743) >> 12);  // 1.402 Cr
            g = luma - (cast<int32>(cb.data * 1410) >> 12) - (cast<int32>(cr.data * 2925) >> 12);  // 0.34414 Cb, 0.71414 Cr
            b = luma + (cast<int32>(cb.data * 7258) >> 12);  // 1.772 Cb
        }

        // The output pixel, registered as it's popped (at its block's position x 8, plus its column and row), valid
        // unless it's an end-of-image block's.
        if (reset)
        {
            _outport_valid = false;
        }
        else if (!outport_valid || outport_accept)
        {
            _outport_valid = active && id.value.kind != Kind::Eoi;
        }
        if (pop)
        {
            _pixel = {concat(cast<uint13>(id.value.x), cast<uint3>(pix)),
                      concat(cast<uint13>(id.value.y), cast<uint3>(pix >> 3)), saturate(r), saturate(g), saturate(b)};
        }

        // Idle from reset, and from when an end-of-image block is the oldest, until the next image.
        if (reset)
        {
            _idle = true;
        }
        else if (img_start)
        {
            _idle = false;
        }
        else if (id.is_valid && id.value.kind == Kind::Eoi)
        {
            _idle = true;
        }
        // BEGIN-STITCH
        return {accept, outport_valid, img_width, img_height, pixel, idle};
        // END-STITCH
    }
}
// END-CORE
// END-COMPONENT

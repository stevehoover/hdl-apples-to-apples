// core_jpeg's jpeg_input (../SPEC.md) in Kanagawa, written in the sequential style (a member read after a write in
// the same call sees the new value; the last write is registered). As for the other designs
// (toolchains/kanagawa/README.md), the original's cycle-level timing is RTL in Kanagawa syntax: a method, cycle,
// computes one clock cycle combinationally from the inputs (its arguments) to the outputs (its result), and
// adapter.sv, named jpeg_input, has it called every cycle and gives it the original's ports. Kanagawa's own
// interfaces don't fit: an exported method's ready is its call FIFO's occupancy and its result arrives cycles later,
// where inport_accept_o depends on the downstream accepts in the same cycle; and its reset is followed by a startup
// sequence of ~20 cycles, so the original's rst_i is an argument, and Kanagawa's own reset is tied low.

// BEGIN-COMPONENT
// BEGIN-CORE
// A byte after FF: the markers the parser acts on. Pad is the 00 stuffed after an FF data byte; Sof0 to Skip start
// a segment, Skip one it skips (APPn, COM, and the unsupported SOF2, DRI and RSTn).
enum Marker : uint4 { None, Soi, Eoi, Pad, Sof0, Dqt, Dht, Sos, Skip }

inline Marker marker(uint8 previous, uint8 b)
{
    return previous != 0xFF ? Marker::None
         : b == 0xD8 ? Marker::Soi
         : b == 0xD9 ? Marker::Eoi
         : b == 0x00 ? Marker::Pad
         : b == 0xC0 ? Marker::Sof0
         : b == 0xDB ? Marker::Dqt
         : b == 0xC4 ? Marker::Dht
         : b == 0xDA ? Marker::Sos
         : b == 0xC2 || b == 0xDD || b == 0xFE || b >= 0xD0 && b <= 0xD7 || b >= 0xE0 && b <= 0xEF ? Marker::Skip
         : Marker::None;
}

// The parser waits for SOI (Idle), then for markers (Active); a segment's two length bytes are followed by its body;
// SOS's body is followed by the entropy-coded data (Scan) up to EOI.
enum Step : uint3 { Idle, Active, LengthHi, LengthLo, Body, Scan }

enum Segment : uint3 { Skip, Dqt, Dht, Sos, Sof }

enum Mode : uint2 { Monochrome, YCbCr444, YCbCr420, Unsupported }

// The frame header (SOF0) fields, per component (Y, Cb, Cr) its sampling factors and quantization table.
struct Frame
{
    uint16 height;
    uint16 width;
    uint8 components;
    uint8[3] factors;
    uint2[3] tables;
    Mode mode;
}

inline Mode mode(Frame f)
{
    return f.components == 1 ? Mode::Monochrome
         : f.components != 3 || f.factors[1] != 0x11 || f.factors[2] != 0x11 ? Mode::Unsupported
         : f.factors[0] == 0x11 ? Mode::YCbCr444
         : f.factors[0] == 0x22 ? Mode::YCbCr420
         : Mode::Unsupported;
}

// END-CORE
struct Outputs
{
    bool inport_accept;
    bool img_start;
    bool img_end;
    uint16 img_width;
    uint16 img_height;
    uint2 img_mode;
    uint2 img_dqt_table_y;
    uint2 img_dqt_table_cb;
    uint2 img_dqt_table_cr;
    bool dqt_cfg_valid;
    uint8 dqt_cfg_data;
    bool dqt_cfg_last;
    bool dht_cfg_valid;
    uint8 dht_cfg_data;
    bool dht_cfg_last;
    bool data_valid;
    uint8 data_data;
    bool data_last;
}

class JpegInput
{
private:
    // BEGIN-CORE
    uint2 _lane;  // The input word's byte being parsed.
    uint8 _previous;  // The last byte taken (0 after a word with last).
    Step _step;
    Segment _segment;
    uint16 _length;  // The segment body's bytes left.
    uint6 _index;  // Of the segment body byte.
    Frame _frame;
    optional<uint8> _scan;  // The entropy-coded byte taken last, if data, sent once the next byte shows it isn't EOI.
    bool _started;
    bool _ended;

    // Captures SOF0 body byte i (wrapping at 64): precision, height, width, the component count, then 3 bytes per
    // component: its id, sampling factors and table.
    inline void capture(uint6 i, uint8 b)
    {
        switch (i)
        {
        case 1: _frame.height = concat(b, 0u8); break;
        case 2: _frame.height = concat(cast<uint8>(_frame.height >> 8), b); break;
        case 3: _frame.width = concat(b, 0u8); break;
        case 4: _frame.width = concat(cast<uint8>(_frame.width >> 8), b); break;
        case 5: _frame.components = b; break;
        case 7: _frame.factors[0] = b; break;
        case 8: _frame.tables[0] = b; break;
        case 10: _frame.factors[1] = b; break;
        case 11: _frame.tables[1] = b; break;
        case 13: _frame.factors[2] = b; break;
        case 14: _frame.tables[2] = b; break;
        default: break;
        }
    }
    // END-CORE

public:
    inline Outputs cycle(bool reset, bool inport_valid, uint32 inport_data, uint4 inport_strb, bool inport_last,
                         bool dqt_cfg_accept, bool dht_cfg_accept, bool data_accept)
    {
        // BEGIN-CORE
        const auto step = _step;
        const auto lane = _lane;
        const auto length = _length;
        const auto index = _index;
        const auto frame = _frame;
        const auto bytes = cast<uint8[4]>(inport_data);
        const auto strobes = cast<bool[4]>(inport_strb);
        const uint8 b = strobes[lane] ? bytes[lane] : 0;
        const auto m = marker(_previous, b);
        const bool body = step == Step::Body;
        const bool ready = body && _segment == Segment::Dqt ? dqt_cfg_accept
                         : body && _segment == Segment::Dht ? dht_cfg_accept
                         : step == Step::Scan ? data_accept || m == Marker::Pad
                         : true;
        const bool take = inport_valid && ready;
        const bool stream_end = take && inport_last;  // A word with last ends the stream (at its first byte).
        const bool soi = step == Step::Idle && m == Marker::Soi;

        const bool inport_accept = (lane == 3 || inport_last) && ready;
        const bool img_end = _ended || inport_valid && m == Marker::Eoi;
        const bool cfg_last = inport_last || length == 1;
        const bool dqt_cfg_valid = body && _segment == Segment::Dqt && inport_valid;
        const bool dht_cfg_valid = body && _segment == Segment::Dht && inport_valid;
        const bool data_valid = _scan.is_valid && inport_valid && m != Marker::Eoi;
        const bool data_last = _scan.is_valid && inport_valid && m == Marker::Eoi;
        // END-CORE
        const Outputs out = {inport_accept, _started, img_end, frame.width, frame.height, cast<uint2>(frame.mode),
                             frame.tables[0], frame.tables[1], frame.tables[2], dqt_cfg_valid, b, cfg_last,
                             dht_cfg_valid, b, cfg_last, data_valid, _scan.value, data_last};
        // BEGIN-CORE

        switch (step)
        {
        case Step::Idle:
            if (m == Marker::Soi)
            {
                _step = Step::Active;
            }
            break;
        case Step::Active:
            _step = m == Marker::Eoi ? Step::Idle : m >= Marker::Sof0 ? Step::LengthHi : step;
            switch (m)
            {
            case Marker::Sof0: _segment = Segment::Sof; break;
            case Marker::Dqt: _segment = Segment::Dqt; break;
            case Marker::Dht: _segment = Segment::Dht; break;
            case Marker::Sos: _segment = Segment::Sos; break;
            case Marker::Skip: _segment = Segment::Skip; break;
            default: break;
            }
            break;
        case Step::LengthHi:
            if (inport_valid)
            {
                _step = Step::LengthLo;
            }
            break;
        case Step::LengthLo:
            if (inport_valid)
            {
                _step = Step::Body;
                _length = b - 2;  // (The original ignores the length's high byte.)
                _index = 0;
            }
            break;
        case Step::Body:
            if (take)
            {
                _length = length - 1;
                _index++;
                if (length <= 1)
                {
                    _step = _segment == Segment::Sos ? Step::Scan : Step::Active;
                }
            }
            break;
        default:
            if (m == Marker::Eoi)
            {
                _step = Step::Idle;
            }
            break;
        }
        if (stream_end)
        {
            _step = Step::Idle;
        }

        if (m == Marker::Sof0)
        {
            _frame = {.mode = Mode::Unsupported};
        }
        else if (body && _segment == Segment::Sof)
        {
            capture(index, b);
            if (_step == Step::Active)  // The header's end.
            {
                _frame.mode = mode(frame);
            }
        }

        if (take)
        {
            _lane = stream_end ? 0 : lane + 1;
            _previous = stream_end ? 0 : b;
        }
        if (inport_valid && data_accept)
        {
            const bool data = step == Step::Scan && m != Marker::Pad && m != Marker::Eoi;
            _scan = make_optional<uint8>(data, b);
        }
        else if (step != Step::Scan)
        {
            _scan.is_valid = false;
        }
        if (inport_valid && m == Marker::Sos)
        {
            _started = false;
        }
        else if (soi)
        {
            _started = true;
        }
        if (soi)
        {
            _ended = false;
        }
        else if (img_end)
        {
            _ended = true;
        }

        if (reset)
        {
            _lane = 0;
            _previous = 0;
            _step = Step::Idle;
            _frame = {.mode = Mode::Unsupported};
            _scan.is_valid = false;
            _started = false;
            _ended = true;
        }
        // END-CORE
        return out;
    }
}
// END-COMPONENT

// The module: one cycle per call of a [[latency(0)]] method (combinational, and not callable from Kanagawa), which
// adapter.sv calls every cycle.
class JpegInputModule
{
private:
    JpegInput _jpeg_input;

public:
    [[latency(0)]] Outputs cycle(bool reset, bool inport_valid, uint32 inport_data, uint4 inport_strb, bool inport_last,
                                 bool dqt_cfg_accept, bool dht_cfg_accept, bool data_accept)
    {
        return _jpeg_input.cycle(reset, inport_valid, inport_data, inport_strb, inport_last, dqt_cfg_accept,
                                 dht_cfg_accept, data_accept);
    }
}

[[name("jpeg_input_kanagawa")]] export JpegInputModule;

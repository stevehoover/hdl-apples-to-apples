// core_jpeg's jpeg_mcu_proc: Huffman decoding of the scan, block by block, from the bit buffer. A block starts when the
// dequantizer has space for it; then for each code: fetch (the bit buffer's next 32 bits), look the code up in its
// table (Dht, a cycle), and output its coefficient, popping the code and the coefficient's bits. The first code is the
// DC difference from the component's previous DC; the rest are AC coefficients after runs of zeros, to the end of the
// block. McuId gives each block's id; after the image's last block, end-of-image blocks follow. As the other stages
// (jpeg_core.k), one clock cycle per call of cycle; the bits popped are an accessor, pop(), as the bit buffer needs
// them before this stage's cycle is called (which needs the bit buffer's). Dht is a sub-block here, where the original
// has it beside this stage: so its request, from this stage's state, needs no accessor.
module jpeg_mcu_proc
    { McuProc
    , Coefficient
    }

import jpeg_output
import jpeg_dht
import jpeg_mcu_id

// BEGIN-COMPONENT
// BEGIN-CORE
enum State : uint3 { Idle, Fetch, Lookup, Output, EndBlock, EndImage }

// The coefficient's bits (its size's), sign-extended as T.81 F.2.2.1's EXTEND does (a leading 0 is negative).
inline uint16 extend(uint16 v, uint4 n)
{
    return n != 0 && ((v >> cast<uint4>(n - 1)) & 1) == 0 ? cast<uint16>(v - (1 << n) + 1) : v;
}

// BEGIN-STITCH
struct Coefficient
{
    bool valid;  // A coefficient,
    uint16 data;
    uint6 idx;  // at its position in zig-zag order (row-major from Dqt),
    BlockId id;  // of this block.
    bool eob;  // The block ends.
}

class McuProc
{
private:
    McuId _id;
    Dht _dht;
    // END-STITCH
    State _state;
    bool _first;  // The block's first code (the DC's) is next.
    uint7 _coeff_idx;  // The next coefficient's (64 at the block's end; at most 79).
    // The lookup: the code's length and symbol (run of zeros [7:4], coefficient size in bits [3:0]), and the 16 bits
    // after the code.
    uint5 _width;
    uint8 _symbol;
    uint16 _rest;
    uint16 _coeff;
    uint16 _dc;
    uint16[3] _dc_pred;  // Per component, reset at each image's start.
    bool _push;

public:
    // BEGIN-STITCH
    inline uint6 pop()
    {
        // END-STITCH
        return _state == State::Output ? _width + (_symbol & 0xF) : 0;
    }

    // BEGIN-STITCH
    inline Coefficient cycle(bool reset, bool img_start, bool img_end, uint16 img_width, Mode img_mode,
                             optional<uint32> bits, bool blk_space)
    {
        // END-STITCH
        const auto state = _state;
        const bool first = _first;
        const auto coeff_idx = _coeff_idx;
        const auto symbol = _symbol;
        const auto size = cast<uint4>(symbol);
        const auto rest = _rest;
        const auto dc = _dc;
        const auto id = _id.id();
        const auto kind = id.kind;
        const bool end_of_image = _id.end_of_image();
        const bool push = _push;
        const Coefficient out = {push && coeff_idx < 64, _coeff, cast<uint6>(coeff_idx), id,
                                 state == State::EndBlock || state == State::EndImage && push};

        // The sequence: a block's codes, or after the image's last block, end-of-image blocks (until the image ends).
        const bool start = state == State::Idle && blk_space && (end_of_image || bits.is_valid);
        const bool end_block = state == State::EndBlock;
        const bool lookup_req = state == State::Fetch && bits.is_valid;
        const uint2 lookup_table = concat(cast<uint1>(kind != Kind::Y), cast<uint1>(!first));
        // BEGIN-STITCH
        _id.cycle(reset, img_start, img_end, img_width, img_mode, start, end_block);
        const auto lookup = _dht.cycle(reset, lookup_req, lookup_table, cast<uint16>(bits.value >> 16));
        // END-STITCH
        if (reset || img_start)
        {
            _state = State::Idle;
        }
        else
        {
            switch (state)
            {
            case State::Idle:
                if (start)
                {
                    _state = end_of_image ? State::EndImage : State::Fetch;
                }
                break;
            case State::Fetch:
                if (coeff_idx >= 63)
                {
                    _state = State::EndBlock;
                }
                else if (bits.is_valid)
                {
                    _state = State::Lookup;
                }
                break;
            case State::Lookup:
                if (lookup.is_valid)
                {
                    _state = State::Output;
                }
                break;
            case State::Output:
                _state = State::Fetch;
                break;
            case State::EndBlock:
                _state = State::Idle;
                break;
            default:
                if (!img_end)
                {
                    _state = State::Idle;
                }
                break;
            }
        }
        if (reset || state == State::Idle)
        {
            _first = true;
        }
        else if (state == State::Output)
        {
            _first = false;
        }

        if (state == State::Lookup && lookup.is_valid)
        {
            _width = lookup.value.width;
            _symbol = lookup.value.value;
            _rest = cast<uint16>(bits.value >> cast<uint5>(16 - lookup.value.width));
        }

        // The coefficient; a DC coefficient's added to its component's previous DC.
        const uint16 value = extend(rest >> cast<uint5>(16 - size), size) + (coeff_idx == 0 ? _dc_pred[kind] : 0);
        if (state == State::Output)
        {
            _coeff = value;
            if (coeff_idx == 0)
            {
                _dc = value;
            }
        }
        if (img_start)
        {
            _dc_pred = {};
        }
        else if (state == State::EndBlock)
        {
            _dc_pred[kind] = dc;
        }

        // The coefficient index: a step per code after the DC's, plus an AC code's run of zeros (ZRL, F0: 15 and its
        // own step), or to 64 at an end of block (EOB, 00).
        if (reset || img_start || state == State::EndBlock)
        {
            _coeff_idx = 0;
        }
        else if (state == State::Fetch && !first && bits.is_valid)
        {
            _coeff_idx = coeff_idx + 1;
        }
        else if (state == State::Output && coeff_idx != 0)
        {
            _coeff_idx = symbol == 0 ? 64 : coeff_idx + (symbol >> 4);
        }

        // Output, the cycle after Output (an EOB code's: not valid), or each cycle of an end-of-image block.
        _push = !reset && (state == State::Output || state == State::EndImage);
        return out;
    }
}
// END-CORE
// END-COMPONENT

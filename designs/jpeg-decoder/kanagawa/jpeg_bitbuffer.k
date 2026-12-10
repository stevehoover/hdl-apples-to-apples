// core_jpeg's jpeg_bitbuffer: the scan's bytes into an eight-byte circular buffer, and its next 32 bits out, from any
// bit position: the decoder consumes a Huffman code and its coefficient's bits (up to 31) at once. Output is valid with
// at least 32 bits buffered, or any after the scan's end. As the other stages (jpeg_core.k), one clock cycle per call
// of cycle; the input accept is an accessor, accept(), as the stage before needs it before this one's cycle is called.
module jpeg_bitbuffer
    { BitBuffer
    }

// BEGIN-COMPONENT
// BEGIN-CORE
// BEGIN-STITCH
class BitBuffer
{
    // END-STITCH
private:
    uint8[8] _ram;
    uint6 _wr_ptr;  // In bits: byte [5:3], bit [2:0].
    uint6 _rd_ptr;
    uint7 _count;  // Bits buffered.
    bool _drain;  // The scan has ended.

public:
    // BEGIN-STITCH
    inline bool accept()
    {
        // END-STITCH
        return _count <= 56;
    }

    // BEGIN-STITCH
    inline optional<uint32> cycle(bool reset, bool img_start, bool in_valid, uint8 in_data, bool in_last, uint6 pop)
    {
        // END-STITCH
        const auto wr_ptr = _wr_ptr;
        const auto rd_ptr = _rd_ptr;
        const auto count = _count;
        const bool push = in_valid && accept();
        const bool valid = count >= 32 || _drain && count != 0;
        const bool popped = valid && pop != 0;

        // The five bytes from the read pointer's, shifted to its bit.
        const auto byte = cast<uint3>(rd_ptr >> 3);
        uint40 window = 0;
        static for (const auto k : 5)
        {
            window = concat(cast<uint32>(window), _ram[cast<uint3>(byte + k)]);
        }
        const auto data = cast<uint32>((window << cast<uint3>(rd_ptr)) >> 8);

        if (reset || img_start)
        {
            _wr_ptr = 0;
            _rd_ptr = 0;
            _count = 0;
            _drain = false;
        }
        else
        {
            if (push)
            {
                _ram[cast<uint3>(wr_ptr >> 3)] = in_data;
                _wr_ptr = wr_ptr + 8;
            }
            if (popped)
            {
                _rd_ptr = rd_ptr + pop;
            }
            if (push || popped)
            {
                _count = count + (push ? 8 : 0) - (popped ? pop : 0);
            }
            if (in_last)
            {
                _drain = true;
            }
        }
        return make_optional(valid, data);
    }
}
// END-CORE
// END-COMPONENT

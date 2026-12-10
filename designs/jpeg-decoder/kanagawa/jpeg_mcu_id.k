// core_jpeg's jpeg_mcu_id: the kind (Y, Cb, Cr) and position of each block, in the scan's order of blocks within MCUs
// (monochrome: Y; 4:4:4: Y Cb Cr; 4:2:0: four Y blocks, a 2x2 square, then Cb and Cr), and the end of the image: the
// block after the last row's last MCU, for which it reports an end-of-image (EOI) block. Its outputs are accessors,
// id() and end_of_image(), as jpeg_mcu_proc decides from them when a block starts, which is an input of cycle.
module jpeg_mcu_id
    { McuId
    }

import jpeg_output

// BEGIN-COMPONENT
// BEGIN-CORE
// BEGIN-STITCH
class McuId
{
    // END-STITCH
private:
    // The block's kind, and in 4:2:0 its index in the MCU (0-3: Y, 4: Cb, 5: Cr).
    Kind _kind;
    uint3 _mcu_idx;
    // The block's position. Monochrome and 4:4:4 step a block at a time (at the end of an MCU's last block); 4:2:0
    // places each Y block in its MCU's 2x2 square as it starts, from _y_count (the Y blocks started in the MCU row,
    // four per MCU) and _mcu_row (the MCU row's top block row). The image ends at the end of the last block row (in
    // 4:2:0, as the last MCU's Cr block starts).
    uint16 _block_x;
    uint16 _block_y;
    uint16 _y_count;
    uint16 _mcu_row;
    bool _end_of_image;

public:
    // BEGIN-STITCH
    inline BlockId id()
    {
        // END-STITCH
        return {_block_x, cast<uint14>(_block_y), _kind};
        // BEGIN-STITCH
    }

    inline bool end_of_image()
    {
        return _end_of_image;
    }

    inline void cycle(bool reset, bool img_start, bool img_end, uint16 img_width, Mode img_mode, bool start_of_block,
                      bool end_of_block)
    {
        // END-STITCH
        const auto kind = _kind;
        const auto mcu_idx = _mcu_idx;
        const auto block_x = _block_x;
        const auto y_count = _y_count;
        const auto mcu_row = _mcu_row;
        const bool end_of_image = _end_of_image;

        if (reset || img_start)
        {
            _kind = Kind::Y;
            _mcu_idx = 0;
        }
        else if (start_of_block && end_of_image)
        {
            _kind = Kind::Eoi;
            _mcu_idx = 0;
        }
        else if (img_mode == Mode::Monochrome)
        {
            _kind = Kind::Y;
        }
        else if (img_mode == Mode::YCbCr444 && end_of_block)
        {
            _kind = kind == Kind::Cr ? Kind::Y : cast<Kind>(cast<uint2>(kind) + 1);
        }
        else if (img_mode == Mode::YCbCr420 && end_of_block)
        {
            _mcu_idx = mcu_idx == 5 ? 0 : mcu_idx + 1;
            _kind = mcu_idx == 3 ? Kind::Cb : mcu_idx == 4 ? Kind::Cr : Kind::Y;
        }

        // (In 16-bit arithmetic, as the original's.)
        const auto blocks_x = cast<uint16>(img_width + 7) >> 3;  // Blocks across.
        const uint16 next_x = block_x + 1;
        const uint16 y_next = y_count + 1;
        const bool row_end = next_x == blocks_x;
        const bool mcu_row_end = y_next == 2 * blocks_x;
        if (reset || img_start)
        {
            _block_x = 0;
            _block_y = 0;
            _y_count = 0;
            _mcu_row = 0;
            _end_of_image = false;
        }
        else if (end_of_block && (img_mode == Mode::Monochrome || img_mode == Mode::YCbCr444 && kind == Kind::Cr))
        {
            _block_x = row_end ? 0 : next_x;
            if (row_end)
            {
                _block_y++;
            }
            if (img_end && row_end)
            {
                _end_of_image = true;
            }
        }
        else if (start_of_block && img_mode == Mode::YCbCr420 && kind == Kind::Y)
        {
            const auto mcu_pos = cast<uint1[3]>(mcu_idx);
            _block_x = concat(cast<uint14>(y_count >> 2), 0u1) + mcu_pos[0];
            _block_y = mcu_row + mcu_pos[1];
            if (mcu_idx < 4)
            {
                _y_count = mcu_row_end ? 0 : y_next;
                if (mcu_row_end)
                {
                    _mcu_row = mcu_row + 2;
                }
            }
        }
        else if (start_of_block && img_mode == Mode::YCbCr420 && kind == Kind::Cr && img_end && row_end)
        {
            _end_of_image = true;
        }
    }
}
// END-CORE
// END-COMPONENT

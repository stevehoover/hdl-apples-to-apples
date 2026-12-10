// core_jpeg's jpeg_dqt: the quantization tables (DQT segments' bodies, written into a 4 x 64-byte RAM) and a two-stage
// pipeline that dequantizes each coefficient (times its table's entry, read from the RAM in the first stage) and moves
// it from zig-zag order to its row-major position in the block. As the other stages (jpeg_core.k), one clock cycle per
// call of cycle; the block-space output is an accessor, blk_space(), as the stage before needs it before this one's
// cycle is called.
module jpeg_dqt
    { Dqt
    }

import jpeg_output
import jpeg_mcu_proc

// BEGIN-COMPONENT
// BEGIN-CORE
// Zig-zag order (T.81 Figure 5): the k-th coefficient's row-major position is zigzag()[k]. The scan runs along the
// anti-diagonals (row + column = d), down-left on odd ones and up-right on even ones. (Built as run-time logic whose
// inputs are all constants, which the compiler folds to the table's constants: see jpeg_dht.k's huffman.)
inline uint6[64] zigzag()
{
    uint6[64] order;
    uint6 k = 0;
    static for (const auto d : 15)
    {
        static for (const auto i : 8)
        {
            static if (i <= d && d - i <= 7)
            {
                order[k] = d % 2 == 1 ? i * 8 + d - i : (d - i) * 8 + i;
                k++;
            }
        }
    }
    return order;
}

// a x b in 16 bits, by shifts and adds: a [[latency(0)]] method can't multiply two variables (a product maps to the
// device's DSP, which takes cycles: toolchains/kanagawa/README.md).
inline uint16 times(uint16 a, uint8 b)
{
    const auto bits = cast<bool[8]>(b);
    uint16 product = 0;
    static for (const auto i : 8)
    {
        if (bits[i])
        {
            product = product + (a << i);
        }
    }
    return product;
}

// BEGIN-STITCH
class Dqt
{
    // END-STITCH
private:
    // The tables: a segment's bytes are numbered from its first table's number (0xFF), as the original does, so that a
    // second table in the same segment overwrites the first's.
    uint8[256] _dqt;
    uint8 _cfg_idx;
    uint2 _cfg_table;
    // Stage 1: the coefficient, and its table's entry. Stage 2: the output.
    bool _valid1;
    uint16 _data1;
    uint6 _idx1;
    BlockId _id1;
    uint8 _entry1;
    uint2 _eob;  // Per stage.
    bool _valid;
    uint16 _data;
    uint6 _idx;  // Row-major.
    BlockId _id;

public:
    // A block may start: the IDCT can take it and no block end is in flight.
    // BEGIN-STITCH
    inline bool blk_space(bool outport_accept)
    {
        // END-STITCH
        return outport_accept && _eob == 0;
    }

    // BEGIN-STITCH
    inline Coefficient cycle(bool reset, bool img_start, uint2 table_y, uint2 table_cb, uint2 table_cr, bool cfg_valid,
                             uint8 cfg_data, bool cfg_last, Coefficient in)
    {
        // END-STITCH
        const auto cfg_idx = _cfg_idx;
        const auto cfg_table = _cfg_table;
        const bool valid1 = _valid1;
        const auto eob = _eob;
        const Coefficient out = {_valid, _data, _idx, _id, cast<bool>(eob >> 1)};

        // Stage 2: the dequantized coefficient at its position.
        if (valid1)
        {
            _data = times(_data1, _entry1);
            const auto order = zigzag();
            _idx = order[_idx1];
            _id = _id1;
        }

        // Stage 1: the coefficient, and its table's entry (by its block's kind; end-of-image blocks use table 0)
        // read from the RAM.
        const auto kind = in.id.kind;
        const uint2 table = kind == Kind::Y ? table_y : kind == Kind::Cb ? table_cb : kind == Kind::Cr ? table_cr : 0;
        if (in.valid)
        {
            _data1 = in.data;
            _idx1 = in.idx;
            _id1 = in.id;
            _entry1 = _dqt[concat(table, in.idx)];
        }
        if (reset)
        {
            _valid1 = false;
            _valid = false;
            _eob = 0;
        }
        else
        {
            _valid1 = in.valid && !img_start;
            _valid = valid1 && !img_start;
            _eob = concat(cast<uint1>(eob), cast<uint1>(in.eob));
        }

        // The tables' configuration.
        if (reset)
        {
            _cfg_idx = 0xFF;
        }
        else if (cfg_valid)
        {
            _cfg_idx = cfg_last ? 0xFF : cfg_idx + 1;
        }
        if (cfg_valid && cfg_idx == 0xFF)
        {
            _cfg_table = cast<uint2>(cfg_data);
        }
        if (cfg_valid && cfg_idx != 0xFF)
        {
            _dqt[concat(cfg_table, cast<uint6>(cfg_idx))] = cfg_data;
        }
        return out;
    }
}
// END-CORE
// END-COMPONENT

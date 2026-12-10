// core_jpeg's 2-D IDCT, jpeg_idct (../../jpeg-idct2d/SPEC.md), in Kanagawa. Dequantized coefficients arrive one at a
// time, by position in their 8x8 block, and each block's 64 results leave in column-major order with the block's id:
//
//   coefficients -> BlockBuffer (4 blocks) -> Idct (rows) -> BlockBuffer (2 blocks, read by column) -> Idct (columns)
//                -> results, with the block's id from a FIFO of eight
//
// As the SystemVerilog design does, one class template, BlockBuffer, serves as both the input buffer and the
// transpose buffer, and Idct is the jpeg-idct design's (idct_1d.k), instantiated for rows and for columns. As for the
// other designs (toolchains/kanagawa/README.md), the cycle-level timing is RTL in Kanagawa syntax: each class has an
// inline method, cycle, computing one clock cycle from its inputs (arguments) to its outputs (its result), its
// registers being members; the top's is called every cycle by a [[latency(0)]] method, and adapter.sv gives it
// jpeg_idct's name and ports, with rst_i an argument (Kanagawa's own reset is followed by a startup sequence). Every
// sub-block's outputs are its registers' values, so calling them in dataflow order composes them: each returns its
// outputs before its registers change. A member read after a write sees the new value, so each cycle reads what it
// needs (the memories included) before writing. The memories are register arrays: a [[latency(0)]] method can't
// access Kanagawa's memory type. Reset (and an image start) clears only control state.
// Copied from the jpeg-idct2d design (../../jpeg-idct2d/kanagawa/jpeg_idct.k) as a team reuses its own modules: here a
// sub-block of jpeg_core (jpeg_core.k), so the host wrapper (JpegIdctModule, its export) isn't needed. Besides the
// module declaration and the code-tier markers (its interface, Outputs and cycle's header, and its outputs' wiring are
// stitching here: METRICS.md "Code tiers"), one change for composition: the input accept is also an accessor,
// inport_accept() (BlockBuffer's in_accept()), as the stage before needs it before this one's cycle is called.
module jpeg_idct
    { JpegIdct
    }

import idct_1d

// BEGIN-COMPONENT
// BEGIN-CORE
enum State : uint2 { Idle, Setup, Active }

// Blocks of 64 values, written one at a time by row-major position and read four per cycle, a row (or with
// Transpose, a column) every eight cycles, in the order Idct takes them (out_idx 0-7): even-numbered values of the row
// at indexes 0, 2, 5 and 7, odd-numbered at 1, 3, 4 and 6. Blocks blocks (a power of 2) are written and read in turn:
// a block is complete at in_last, and its read-out (two cycles after it's complete and out_ready, then 64 cycles)
// frees it. With Sparse, values not written since the block was last read out read as 0.
// BEGIN-STITCH
template <typename T>
struct BufferOut
{
    bool in_accept;  // The block being written isn't complete.
    bool out_valid;
    T[4] out_data;
    uint3 out_idx;
}

template <typename T, auto Blocks, bool Transpose, bool Sparse>
class BlockBuffer
{
    // END-STITCH
private:
    using Block = index_t<Blocks>;
    using Bank = T[Blocks * 16];
    using Written = bool[64];

    // Bank k holds values 2k and 2k+1 of each row (Transpose: of each column), so that a cycle reads one from each.
    // A value's address in its bank: its block, then its row (column) and which of the pair it is.
    inline uint2 bank(uint6 idx)
    {
        return cast<uint2>(Transpose ? idx >> 4 : idx >> 1);
    }

    inline uint4 offset(uint6 idx)
    {
        return Transpose ? cast<uint4>(idx) : concat(cast<uint3>(idx >> 3), cast<uint1>(idx));
    }

    // The value bank k outputs at read-out position pos (row or column pos[5:3], index pos[2:0]).
    inline uint6 value(uint6 pos, uint2 k)
    {
        const uint1 odd = cast<uint1>(pos ^ (pos >> 2));
        return Transpose ? concat(k, odd, cast<uint3>(pos >> 3)) : concat(cast<uint3>(pos >> 3), k, odd);
    }

    // Blocks complete and not yet read out, and the blocks being written and read.
    State _state;
    bool[Blocks] _complete;
    Block _wr_blk;
    Block _rd_blk;
    uint6 _rd_pos;
    // The banks, read (while reading a block) a cycle ahead: in Setup the first position, then each next one; and
    // with Sparse, which values each block has had written since its last read-out, read alongside the banks.
    Bank[4] _banks;
    T[4] _rd_data;
    Written[Blocks] _written;
    bool[4] _rd_written;

public:
    // BEGIN-STITCH
    inline bool in_accept()
    {
        // END-STITCH
        return !_complete[_wr_blk];
    }

    // BEGIN-STITCH
    inline BufferOut<T> cycle(bool reset, bool flush, bool in_valid, T in_data, uint6 in_idx, bool in_last,
                              bool out_ready)
    {
        // END-STITCH
        const auto state = _state;
        const auto wr_blk = _wr_blk;
        const auto rd_blk = _rd_blk;
        const auto rd_pos = _rd_pos;
        const auto complete = _complete;
        const bool in_accept = !complete[wr_blk];
        const bool wr = in_valid && in_accept;
        const bool rd_done = state == State::Active && rd_pos == 63;
        T[4] out_data;
        static for (const auto k : 4)
        {
            out_data[k] = Sparse && !_rd_written[k] ? 0 : _rd_data[k];
        }
        const BufferOut<T> out = {in_accept, state == State::Active, out_data, cast<uint3>(rd_pos)};

        if (state != State::Idle)
        {
            const uint6 rd_next = state == State::Active ? rd_pos + 1 : rd_pos;
            const auto rd_addr = concat(rd_blk, offset(value(rd_next, 0)));
            static for (const auto k : 4)
            {
                _rd_data[k] = _banks[k][rd_addr];
                static if (Sparse)
                {
                    _rd_written[k] = _written[rd_blk][value(rd_next, k)];
                }
            }
        }
        if (wr)
        {
            _banks[bank(in_idx)][concat(wr_blk, offset(in_idx))] = in_data;
        }

        if (reset || flush)
        {
            _state = State::Idle;
            _complete = {};
            _wr_blk = 0;
            _rd_blk = 0;
            _rd_pos = 0;
            static if (Sparse)
            {
                _written = {};
            }
        }
        else
        {
            if (in_last && in_accept)
            {
                _complete[wr_blk] = true;
                _wr_blk = wr_blk + 1;
            }
            if (rd_done)
            {
                _complete[rd_blk] = false;
                _rd_blk = rd_blk + 1;
            }
            switch (state)
            {
            case State::Idle:
                if (complete[rd_blk] && out_ready)
                {
                    _state = State::Setup;
                }
                break;
            case State::Setup:
                _state = State::Active;
                break;
            default:
                _rd_pos = rd_pos + 1;
                if (rd_pos == 63)
                {
                    _state = State::Idle;
                }
                break;
            }
            static if (Sparse)
            {
                if (rd_done)
                {
                    _written[rd_blk] = {};
                }
                if (wr)
                {
                    _written[wr_blk][in_idx] = true;
                }
            }
        }
        return out;
    }
}

// The 2-D IDCT's outputs.
// BEGIN-STITCH
struct Outputs
{
    bool inport_accept;
    bool outport_valid;
    int32 outport_data;
    uint6 outport_idx;  // Of the result, row-major (results leave column by column).
    uint32 outport_id;
}

class JpegIdct
{
    // END-STITCH
private:
    // The pipeline: coefficients to rows to columns.
    // BEGIN-STITCH
    BlockBuffer<int16, 4, false, true> _blocks;
    Idct<int16, 11, row_major> _rows;
    BlockBuffer<int32, 2, true, false> _transpose;  // (Never full: it drains as fast as it fills.)
    Idct<int32, 15, column_major> _cols;
    // END-STITCH

    // Block ids, from each block's end of input to its last result: a FIFO of eight (pointers with a wrap bit),
    // inline as in the original. Hand-built: the library's FIFOs (data.fifo) store entries in a memory, which a
    // [[latency(0)]] method can't access, enqueue through non-inline methods, which it can't call, and have no clear.
    // BEGIN-LIBRARY
    uint32[8] _ids;
    uint4 _id_wr;
    uint4 _id_rd;
    // END-LIBRARY

public:
    // BEGIN-STITCH
    inline bool inport_accept()
    {
        return _blocks.in_accept();
    }

    inline Outputs cycle(bool reset, bool img_start, bool inport_valid, int16 inport_data, uint6 inport_idx,
                         bool inport_eob, uint32 inport_id, bool outport_accept)
    {
        const auto row = _blocks.cycle(reset, img_start, inport_valid, inport_data, inport_idx, inport_eob,
                                       outport_accept);
        const auto x = _rows.cycle(reset, img_start, row.out_valid, row.out_data, row.out_idx);
        const auto col = _transpose.cycle(reset, img_start, x.is_valid, x.value.data, x.value.idx,
                                          x.is_valid && x.value.idx == 63, true);
        const auto out = _cols.cycle(reset, img_start, col.out_valid, col.out_data, col.out_idx);
        // END-STITCH

        // Ends of blocks the input buffer doesn't accept are pushed too, as in the original; when the FIFO is empty,
        // its output is whatever its read pointer addresses.
        // BEGIN-LIBRARY
        const auto id_wr = _id_wr;
        const auto id_rd = _id_rd;
        const bool ids_full = id_wr == (id_rd ^ 8);
        const bool ids_empty = id_wr == id_rd;
        const uint32 outport_id = _ids[cast<uint3>(id_rd)];
        if (reset || img_start)
        {
            _id_wr = 0;
            _id_rd = 0;
        }
        else
        {
            if (inport_eob && !ids_full)
            {
                _ids[cast<uint3>(id_wr)] = inport_id;
                _id_wr = id_wr + 1;
            }
            if (out.is_valid && out.value.idx == 63 && !ids_empty)
            {
                _id_rd = id_rd + 1;
            }
        }
        // END-LIBRARY
        // BEGIN-STITCH
        return {row.in_accept, out.is_valid, out.value.data, out.value.idx, outport_id};
        // END-STITCH
    }
}
// END-CORE
// END-COMPONENT

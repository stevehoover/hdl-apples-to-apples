// core_jpeg's 1-D IDCTs, jpeg_idct_x and jpeg_idct_y (../SPEC.md), written once in Kanagawa as the class template
// Idct<Coef, OutShift, OutIndex>, exported twice through a template wrapper at the originals' settings. Templates are
// Kanagawa's means of reuse, and each difference takes the parameter kind that fits it: Coef, a type, is the
// coefficients' type (int16 or int32, widened implicitly); OutShift, a value, is the results' arithmetic shift; and
// OutIndex, a function, maps the results' count to their index (row-major or column-major). Each export is a module
// of its own, the template elaborated at its arguments; adapter.sv gives each the original's name and ports.
// As for the other designs (toolchains/kanagawa/README.md), the original's cycle-level timing is RTL in Kanagawa
// syntax: a [[latency(0)]] method, cycle, computes one clock cycle, the original's registers being members, and the
// adapter calls it every cycle; the original's rst_i is its argument (Kanagawa's own reset is followed by a startup
// sequence). The stages are written last to first, so that each reads its predecessor's registers before they're
// written (a member read after a write sees the new value). One departure from the original's structure: it
// registers each multiplier's operands, a coefficient and a cosine, and multiplies them a cycle later; but a product
// of two variables can't be in a [[latency(0)]] method (Kanagawa maps it to the device's DSPs, with latency), so each
// coefficient is multiplied by its cosine, a constant, as it arrives, and the products are delayed a cycle more.
// Kanagawa's arithmetic widens, but the original's wraps at 32 bits, which large coefficients reach (x 181 and the
// results' sums); so those are narrowed to int32 (an assignment or argument does) before dividing or shifting.
// BEGIN-COMPONENT
// BEGIN-CORE
// cos(k pi / 16) x 4096.
const int32 C1 = 4017;
const int32 C2 = 3784;
const int32 C3 = 3406;
const int32 C4 = 2896;
const int32 C5 = 2276;
const int32 C6 = 1567;
const int32 C7 = 799;

// The five multipliers' products.
using Products = int32[5];

// An input cycle's valid and step (0-7) in its row.
struct Step
{
    bool valid;
    uint3 idx;
}

// The butterflies after the multipliers, a step of the row (named as in the original, which reuses registers).
struct Butterfly
{
    int32 s5;
    int32 s6;
    int32 s7;
    int32 t0;
    int32 t1;
    int32 t2;
    int32 t3;
    int32 t4;
    int32 t5;
    int32 t6;
    int32 t7;
    int32 t6_5;
    int32 t5_6;
}

// The output orders: the index of a row-major count's result.
inline uint6 row_major(uint6 i)
{
    return i;
}

inline uint6 column_major(uint6 i)
{
    return concat(cast<uint3>(i), cast<uint3>(i >> 3));
}

// END-CORE
// A result of a row, and its index in the block.
struct Result
{
    int32 data;
    uint6 idx;
}

template <typename Coef, auto OutShift, (uint6) -> uint6 OutIndex>
class Idct
{
private:
    // BEGIN-CORE
    int32 _i0;
    Products[3] _products;  // Of the last three input cycles.
    Step[4] _steps;  // Of the last four input cycles.
    Butterfly _butterfly;
    int32[8] _block;  // The row's results,
    int32 _result7;  // and result 7, until the previous row's has been emitted.
    uint7 _valids;  // _steps[3]'s valid, delayed 1-7 cycles: each result's.
    uint6 _ptr;  // The results' count.

    inline int32 descale(int32 x)
    {
        return x >> OutShift;
    }

    // Results i and 7 - i: a + b and a - b, descaled.
    inline void outputs(uint3 i, int32 a, int32 b)
    {
        _block[i] = descale(a + b);
        _block[7 - i] = descale(a - b);
    }
    // END-CORE

public:
    inline optional<Result> cycle(bool reset, bool img_start, bool inport_valid, Coef[4] inport_data, uint3 inport_idx)
    {
        // BEGIN-CORE
        const auto valids = cast<bool[7]>(_valids);
        const bool out_valid = valids[6];
        const auto result = make_optional<Result>(out_valid, {_block[cast<uint3>(_ptr)], OutIndex(_ptr)});
        if (img_start)
        {
            _valids = 0;
            _ptr = 0;
        }
        else
        {
            _valids = concat(cast<uint6>(_valids), _steps[3].valid);
            if (out_valid)
            {
                _ptr++;
            }
        }

        const auto o = _butterfly;
        if (_steps[3].valid)
        {
            switch (_steps[3].idx)
            {
            case 3:
                _block[0] = descale(o.t0 + o.t7);
                _result7 = descale(o.t0 - o.t7);
                outputs(3, o.t3, o.t4);
                break;
            case 6:
                _block[7] = _result7;
                break;
            case 7:
                outputs(1, o.t1, o.s6);
                outputs(2, o.t2, o.s5);
                break;
            default:
                break;
            }
        }

        const auto m = _products[2];
        switch (_steps[2].idx)
        {
        case 0:
            _butterfly.t3 = m[0] + m[1];  // s3
            break;
        case 1:
            _butterfly.s7 = m[0] + m[1];
            _butterfly.s6 = m[2] + m[3];
            _butterfly.t0 = m[4];  // s0
            break;
        case 2:
            _butterfly.t0 = o.t0 + o.t3;
            _butterfly.t3 = o.t0 - o.t3;
            _butterfly.t7 = o.s6 + o.s7;
            break;
        case 3:
            _butterfly.t4 = (m[0] - m[1]) + (m[2] - m[3]);
            break;
        case 4:
            _butterfly.t0 = m[0] - m[1];  // s4
            _butterfly.s5 = m[2] - m[3];
            break;
        case 5:
            _butterfly.t3 = m[0] - m[1];  // s2
            _butterfly.t4 = m[4];  // s1
            _butterfly.t5 = o.t0 - o.s5;
            _butterfly.t6 = o.s7 - o.s6;
            break;
        case 6:
            _butterfly.t1 = o.t4 + o.t3;
            _butterfly.t2 = o.t4 - o.t3;
            _butterfly.t6_5 = o.t6 - o.t5;
            _butterfly.t5_6 = o.t5 + o.t6;
            break;
        default:  // x 1/sqrt(2)
            _butterfly.s5 = cast<int32>(o.t6_5 * 181) / 256;
            _butterfly.s6 = cast<int32>(o.t5_6 * 181) / 256;
            break;
        }

        // Each step's products (or the last ones held), from its inputs d and i0 (d[0] + d[2] from step 0, then
        // d[0] - d[2] from step 2).
        const auto d = inport_data;
        Products p = _products[0];
        if (inport_idx == 0)
        {
            p[0] = d[1] * C2;
            p[1] = d[3] * C6;
            _i0 = d[0] + d[2];
        }
        else if (inport_idx == 1)
        {
            p = {d[0] * C1, d[3] * C7, d[2] * C5, d[1] * C3, _i0 * C4};
        }
        else if (inport_idx == 2)
        {
            _i0 = d[0] - d[2];
        }
        else if (inport_idx == 3 || inport_idx == 4)
        {
            p = {d[0] * C7, d[3] * C1, d[2] * C3, d[1] * C5, p[4]};
        }
        else if (inport_idx == 5)
        {
            p[0] = d[1] * C6;
            p[1] = d[3] * C2;
            p[4] = _i0 * C4;
        }
        _products = {p, _products[0], _products[1]};
        _steps = {{inport_valid, inport_idx}, _steps[0], _steps[1], _steps[2]};

        if (reset)  // Only the sequencing.
        {
            static for (const auto i : 4)
            {
                _steps[i].valid = false;
            }
            _valids = 0;
            _ptr = 0;
        }
        // END-CORE
        return result;
    }
}
// END-COMPONENT

// The modules: one cycle per call of a [[latency(0)]] method (combinational, and not callable from Kanagawa), which
// adapter.sv calls every cycle.
template <typename Coef, auto OutShift, (uint6) -> uint6 OutIndex>
class IdctModule
{
private:
    Idct<Coef, OutShift, OutIndex> _idct;

public:
    [[latency(0)]] optional<Result> cycle(bool reset, bool img_start, bool inport_valid, Coef[4] inport_data,
                                          uint3 inport_idx)
    {
        return _idct.cycle(reset, img_start, inport_valid, inport_data, inport_idx);
    }
}

[[name("jpeg_idct_x_kanagawa")]] export IdctModule<int16, 11, row_major>;
[[name("jpeg_idct_y_kanagawa")]] export IdctModule<int32, 15, column_major>;

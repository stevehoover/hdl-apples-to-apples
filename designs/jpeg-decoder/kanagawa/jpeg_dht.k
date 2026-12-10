// core_jpeg's jpeg_dht in the host's configuration (SUPPORT_WRITABLE_DHT = 0): the four standard Huffman tables of
// ITU T.81 Annex K, built at compile time from the standard's own definitions (huffman), and a lookup registered for
// a cycle. (The original's DHT configuration port only accepts and ignores DHT segments here, so it's left out:
// jpeg_core accepts them itself.) As the other stages (jpeg_core.k), one clock cycle per call of cycle.
module jpeg_dht
    { Dht
    , Lookup
    }

// BEGIN-COMPONENT
// BEGIN-CORE
// The tables (T.81 K.3-K.6): BITS, the number of codes of each length 1-16 (a byte each, length 1 first), and
// HUFFVAL, the symbols in code order, the first listed first. In the AC tables, the symbols of the 16-bit codes are
// left out: they're every other run/size symbol, in increasing order (huffman).
const uint128 Y_DC_BITS = 0x00_01_05_01_01_01_01_01_01_00_00_00_00_00_00_00;
const uint8[12] Y_DC_HUFFVAL = {0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B};
const uint128 Y_AC_BITS = 0x00_02_01_03_03_02_04_03_05_05_04_04_00_00_01_7D;
const uint8[37] Y_AC_HUFFVAL = {0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51,
                                0x61, 0x07, 0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xA1, 0x08, 0x23, 0x42, 0xB1, 0xC1,
                                0x15, 0x52, 0xD1, 0xF0, 0x24, 0x33, 0x62, 0x72, 0x82};
const uint128 C_DC_BITS = 0x00_03_01_01_01_01_01_01_01_01_01_00_00_00_00_00;
const uint8[12] C_DC_HUFFVAL = {0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B};
const uint128 C_AC_BITS = 0x00_02_01_02_04_04_03_04_07_05_04_04_00_01_02_77;
const uint8[43] C_AC_HUFFVAL = {0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07,
                                0x61, 0x71, 0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xA1, 0xB1, 0xC1, 0x09,
                                0x23, 0x33, 0x52, 0xF0, 0x15, 0x62, 0x72, 0xD1, 0x0A, 0x16, 0x24, 0x34, 0xE1, 0x25,
                                0xF1};

// A lookup's result: the matching code's length (0 if none matches) and its symbol.
// BEGIN-STITCH
struct Lookup
{
    uint5 width;
    uint8 value;
}

// A Huffman table (T.81 Annex C), its codes built at compile time: the symbols, in HUFFVAL's order, take consecutive
// codes of each length in turn, and each length's first code is the previous length's next one, doubled. A lookup
// compares the next 16 bits with every code (they're prefix-free, so at most one matches). Loop bounds must be
// compile-time constants, which a BITS byte is (an expression of constants) and a function's result isn't; the rest
// is written as run-time logic whose inputs are all constants, which the compiler folds to the table's constants.
// (The symbols in code order are a packed vector rather than an array: writing an array at a computed index, though a
// constant one, made the compile ~10 times slower.)
template <auto Bits, auto Listed>
inline Lookup huffman(uint16 input, uint8[Listed] huffval)
{
    // END-STITCH
    uint2048 symbols = 0;  // The k-th in bits [8k+7:8k].
    static for (const auto k : Listed)
    {
        symbols |= cast<uint2048>(huffval[k]) << (8 * k);
    }
    uint8 n = Listed;
    static for (const auto s : 256)
    {
        static if (s % 16 >= 1 && s % 16 <= 10)  // Run/size symbols: a run of zeros (s[7:4]) and a size 1-10.
        {
            bool listed = false;
            static for (const auto k : Listed)
            {
                listed = listed || huffval[k] == s;
            }
            if (!listed)
            {
                symbols |= cast<uint2048>(s) << (8 * n);
                n++;
            }
        }
    }

    Lookup result = {};
    uint16 code = 0;
    uint8 k = 0;
    static for (const auto len : 16)
    {
        static for (const auto j : (Bits >> (8 * (15 - len))) & 0xFF)
        {
            if (input >> (15 - len) == code)
            {
                result = {len + 1, cast<uint8>(symbols >> (8 * k))};
            }
            code++;
            k++;
        }
        code = code << 1;
    }
    return result;
}

// BEGIN-STITCH
class Dht
{
    // END-STITCH
private:
    bool _valid;
    Lookup _result;

public:
    // BEGIN-STITCH
    inline optional<Lookup> cycle(bool reset, bool req, uint2 table, uint16 input)  // Table: {chrominance, AC}.
    {
        const Lookup[4] results = {huffman<Y_DC_BITS>(input, Y_DC_HUFFVAL), huffman<Y_AC_BITS>(input, Y_AC_HUFFVAL),
                                   huffman<C_DC_BITS>(input, C_DC_HUFFVAL), huffman<C_AC_BITS>(input, C_AC_HUFFVAL)};
        // END-STITCH
        const auto out = make_optional(_valid, _result);
        _valid = !reset && req;
        if (req)
        {
            _result = results[table];
        }
        return out;
    }
}
// END-CORE
// END-COMPONENT

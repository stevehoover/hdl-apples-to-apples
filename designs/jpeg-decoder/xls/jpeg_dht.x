// core_jpeg's jpeg_dht in the host's configuration (SUPPORT_WRITABLE_DHT = 0): the four standard Huffman tables of
// ITU T.81 Annex K, built at compile time from the standard's own definitions (table: module constants, which DSLX
// evaluates when it typechecks), and a lookup registered for a cycle. (DHT segments are accepted and ignored, as
// there: jpeg_core accepts them itself.) A state struct and its step function (jpeg_core.x says why).
// BEGIN-COMPONENT
// BEGIN-CORE
// A table's entry: a code of `width` bits (T.81 Annex C) and its symbol.
struct Code { width: u5, code: u16, symbol: u8 }

// A Huffman table from BITS, the number of codes of each length 1-16 (`counts`: "bits" is a keyword), and HUFFVAL,
// the symbols in code order, of which the first LISTED are given: the rest are every other run/size symbol (a run of
// zeros in [4:8], a coefficient size 1-10 in [0:4]), in increasing order. The symbols take consecutive codes of each
// length in turn, and each length's first code is the previous length's next one, doubled. (Updates stay in range:
// DSLX's evaluator rejects others.)
fn table<N: u32, LISTED: u32>(counts: u8[16], huffval: u8[LISTED]) -> Code[N] {
    let listed = for (k, l): (u32, bool[256]) in u32:0..LISTED { update(l, huffval[k], true) }(bool[256]:[false, ...]);
    let given = for (k, y): (u32, u8[N]) in u32:0..LISTED { update(y, k, huffval[k]) }(u8[N]:[0, ...]);
    let (symbols, _) = for (s, (y, k)): (u32, (u8[N], u32)) in u32:0..u32:256 {
        let size = s[0:4];
        if k < N && size >= u4:1 && size <= u4:10 && !listed[s] { (update(y, k, s as u8), k + u32:1) } else { (y, k) }
    }((given, LISTED));
    let (codes, _, _) = for (len, (codes, code, k)): (u32, (Code[N], u16, u32)) in u32:1..u32:17 {
        let (codes, code, k) = for (j, (codes, code, k)): (u32, (Code[N], u16, u32)) in u32:0..N {
            if j < counts[len - u32:1] as u32 {
                (update(codes, k, Code { width: len as u5, code, symbol: symbols[k] }), code + u16:1, k + u32:1)
            } else {
                (codes, code, k)
            }
        }((codes, code, k));
        (codes, code << 1, k)
    }((zero!<Code[N]>(), u16:0, u32:0));
    codes
}

fn count(counts: u8[16]) -> u32 { for (len, n): (u32, u32) in u32:0..u32:16 { n + counts[len] as u32 }(u32:0) }

// The tables (T.81 K.3-K.6). In the AC tables, the symbols of the 16-bit codes are left out (table).
const Y_DC_BITS = u8[16]:[0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0];
const Y_DC = table<{count(Y_DC_BITS)}>(Y_DC_BITS, u8[12]:[0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09,
                                                         0x0A, 0x0B]);
const Y_AC_BITS = u8[16]:[0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125];
const Y_AC = table<{count(Y_AC_BITS)}>(Y_AC_BITS, u8[37]:[
    0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07, 0x22, 0x71, 0x14,
    0x32, 0x81, 0x91, 0xA1, 0x08, 0x23, 0x42, 0xB1, 0xC1, 0x15, 0x52, 0xD1, 0xF0, 0x24, 0x33, 0x62, 0x72, 0x82]);
const C_DC_BITS = u8[16]:[0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0];
const C_DC = table<{count(C_DC_BITS)}>(C_DC_BITS, u8[12]:[0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09,
                                                         0x0A, 0x0B]);
const C_AC_BITS = u8[16]:[0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119];
const C_AC = table<{count(C_AC_BITS)}>(C_AC_BITS, u8[43]:[
    0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71, 0x13, 0x22, 0x32,
    0x81, 0x08, 0x14, 0x42, 0x91, 0xA1, 0xB1, 0xC1, 0x09, 0x23, 0x33, 0x52, 0xF0, 0x15, 0x62, 0x72, 0xD1, 0x0A, 0x16,
    0x24, 0x34, 0xE1, 0x25, 0xF1]);

// A lookup: the width and symbol of the code that the next 16 bits start with (codes are prefix-free, so at most one
// matches), or zeros.
// BEGIN-STITCH
fn lookup<N: u32>(t: Code[N], input: u16) -> (u5, u8) {
    // END-STITCH
    unroll_for! (i, r): (u32, (u5, u8)) in u32:0..N {
        if input >> (u16:16 - t[i].width as u16) == t[i].code { (t[i].width, t[i].symbol) } else { r }
    }((u5:0, u8:0))
}

// The registered lookup: its result a cycle after the request (held until the next).
pub struct Dht { valid: bool, width: u5, value: u8 }

// BEGIN-STITCH
// table: luminance DC, luminance AC, chrominance DC, chrominance AC.
pub fn dht_next(d: Dht, req: bool, table: u2, input: u16) -> Dht {
    // END-STITCH
    let (width, value) = match table {
        // BEGIN-STITCH
        u2:0 => lookup(Y_DC, input),
        u2:1 => lookup(Y_AC, input),
        u2:2 => lookup(C_DC, input),
        _ => lookup(C_AC, input),
        // END-STITCH
    };
    if req { Dht { valid: true, width, value } } else { Dht { valid: false, ..d } }
}
// END-CORE
// END-COMPONENT

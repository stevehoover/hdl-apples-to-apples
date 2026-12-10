// core_jpeg's jpeg_dht in the host's configuration (SUPPORT_WRITABLE_DHT = 0): the four standard Huffman tables of
// ITU T.81 Annex K, generated at compile time from the standard's own definitions (DECL_HUFF_TABLE), and a lookup
// registered for a cycle. (The original's DHT configuration port only accepts and ignores DHT segments here, so it's
// left out: jpeg_core accepts them itself.)
// BEGIN-COMPONENT
#pragma once
#include "uintN_t.h"
#include "compiler.h"

// BEGIN-CORE
// The tables (T.81 K.3-K.6): BITS, the number of codes of each length 1-16 (a byte each, length 1's first), and
// HUFFVAL, the symbols in code order, the first listed first. In the AC tables, the symbols of the 16-bit codes are
// left out: they're every other run/size symbol, in increasing order (DECL_HUFF_TABLE).
#define Y_DC_BITS 0x00010501010101010100000000000000
#define Y_DC_HUFFVAL 0x000102030405060708090A0B
#define Y_AC_BITS 0x0002010303020403050504040000017D
#define Y_AC_HUFFVAL 0x01020300041105122131410613516107227114328191A1082342B1C11552D1F02433627282
#define C_DC_BITS 0x00030101010101010101010000000000
#define C_DC_HUFFVAL 0x000102030405060708090A0B
#define C_AC_BITS 0x00020102040403040705040400010277
#define C_AC_HUFFVAL 0x000102031104052131061241510761711322328108144291A1B1C109233352F0156272D10A162434E125F1

// A lookup's result: the matching code's length (0 if none matches) and its symbol.
typedef struct huff_t {
  uint5_t width;
  uint8_t symbol;
} huff_t;

// DECL_HUFF_TABLE(name, BITS, HUFFVAL, LISTED): a Huffman table (T.81 Annex C) of LISTED symbols from HUFFVAL, then
// every other run/size symbol, as a function of the next 16 bits. The symbols, in turn, take consecutive codes of
// each length, and each length's first code is the previous length's next one, doubled. PipelineC evaluates the
// loops at compile time (their conditions must be constant), with every variable but the input constant; what remains
// is a comparison of the input with each code (they're prefix-free, so at most one matches). (Its constant evaluation
// doesn't truncate to the variables' types, hence the masks.)
// BEGIN-STITCH
#define DECL_HUFF_TABLE(name, BITS, HUFFVAL, LISTED) \
huff_t name(uint16_t input) { \
  /* END-STITCH */ \
  uint128_t bits = BITS; \
  uint512_t huffval = HUFFVAL; \
  uint8_t n = 0; /* The number of symbols. */ \
  uint32_t i; \
  for (i = 0; i < 16; i += 1) { \
    n += (bits >> (8 * i)) & 0xFF; \
  } \
  huff_t o = {0}; \
  uint256_t one = 1; \
  uint256_t listed = 0; /* The listed symbols. */ \
  uint16_t code = 0; \
  uint5_t len = 0; \
  uint8_t left = 0; /* Codes of this length still to assign. */ \
  uint9_t s = 0; /* The next run/size symbol to consider: a run of zeros (s[7:4]) and a coefficient's size 1-10. */ \
  uint8_t k; \
  for (k = 0; k < n; k += 1) { \
    while (left == 0) { \
      len += 1; \
      code = code << 1; \
      left = (bits >> (8 * (16 - len))) & 0xFF; \
    } \
    uint8_t symbol; \
    if (k < LISTED) { \
      symbol = (huffval >> (8 * (LISTED - 1 - k))) & 0xFF; \
      listed = listed | (one << symbol); \
    } else { \
      while (((s & 15) == 0) | ((s & 15) > 10) | ((listed >> s) & 1)) { \
        s += 1; \
      } \
      symbol = s; \
      s += 1; \
    } \
    if ((input >> (16 - len)) == code) { \
      o.width = len; \
      o.symbol = symbol; \
    } \
    code += 1; \
    left -= 1; \
  } \
  return o; \
}
// END-CORE

// BEGIN-CORE
// BEGIN-STITCH
DECL_HUFF_TABLE(y_dc_table, Y_DC_BITS, Y_DC_HUFFVAL, 12)
DECL_HUFF_TABLE(y_ac_table, Y_AC_BITS, Y_AC_HUFFVAL, 37)
DECL_HUFF_TABLE(c_dc_table, C_DC_BITS, C_DC_HUFFVAL, 12)
DECL_HUFF_TABLE(c_ac_table, C_AC_BITS, C_AC_HUFFVAL, 43)

typedef struct jpeg_dht_out_t {
  uint1_t lookup_valid;  // The request's result, a cycle later.
  uint5_t lookup_width;
  uint8_t lookup_value;
} jpeg_dht_out_t;
jpeg_dht_out_t jpeg_dht(uint1_t rst_i, uint1_t lookup_req_i,
                        uint2_t lookup_table_i,     // Luminance DC, luminance AC, chrominance DC, chrominance AC.
                        uint16_t lookup_input_i) {  // The next 16 bits of the scan.
  huff_t found[4];
  found[0] = y_dc_table(lookup_input_i);
  found[1] = y_ac_table(lookup_input_i);
  found[2] = c_dc_table(lookup_input_i);
  found[3] = c_ac_table(lookup_input_i);
  // END-STITCH
  static uint1_t valid;
  static huff_t result;
  // BEGIN-STITCH
  jpeg_dht_out_t o;
  o.lookup_valid = valid;
  o.lookup_width = result.width;
  o.lookup_value = result.symbol;
  // END-STITCH
  valid = rst_i ? 0 : lookup_req_i;
  if (lookup_req_i) {
    result = found[lookup_table_i];
  }
  return o;
}
// END-CORE
// END-COMPONENT

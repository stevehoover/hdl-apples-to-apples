// core_jpeg's jpeg_bitbuffer: the scan's bytes into an eight-byte circular buffer, and its next 32 bits out, from any
// bit position: the decoder consumes a Huffman code and its coefficient's bits (up to 31) at once. Output is valid
// with at least 32 bits buffered, or any after the scan's end. (The original's unused ports are left out.)
// BEGIN-COMPONENT
#pragma once
#include "uintN_t.h"
#include "compiler.h"

// BEGIN-CORE
// BEGIN-STITCH
typedef struct jpeg_bitbuffer_out_t {
  uint1_t inport_accept;
  uint1_t outport_valid;
  uint32_t outport_data;  // The next 32 bits, the first in bit 31.
} jpeg_bitbuffer_out_t;
jpeg_bitbuffer_out_t jpeg_bitbuffer(uint1_t rst_i, uint1_t img_start_i,  // (An image start empties the buffer.)
                                    uint1_t inport_valid_i, uint8_t inport_data_i,
                                    uint1_t inport_last_i,    // The scan has ended (with no byte).
                                    uint6_t outport_pop_i) {  // Bits consumed (when valid).
  // END-STITCH
  static uint8_t ram[8];
  static uint6_t wr_ptr;  // In bits: byte [5:3], bit [2:0].
  static uint6_t rd_ptr;
  static uint7_t count;   // Bits buffered.
  static uint1_t drain;   // The scan has ended.
  jpeg_bitbuffer_out_t o;
  o.inport_accept = count <= 56;
  o.outport_valid = (count >= 32) | (drain & (count != 0));

  // The five bytes from the read pointer's, shifted to its bit.
  uint3_t rd_byte = rd_ptr(5, 3);
  uint40_t window = 0;
  uint32_t k;
  for (k = 0; k < 5; k += 1) {
    uint3_t at = rd_byte + k;
    window = (window << 8) | ram[at];
  }
  uint40_t aligned = window << rd_ptr(2, 0);
  o.outport_data = aligned >> 8;

  uint1_t push = inport_valid_i & o.inport_accept;
  uint1_t pop = o.outport_valid & (outport_pop_i != 0);
  if (rst_i | img_start_i) {
    wr_ptr = 0;
    rd_ptr = 0;
    count = 0;
    drain = 0;
  } else {
    if (push) {
      ram[wr_ptr(5, 3)] = inport_data_i;
      wr_ptr += 8;
    }
    if (pop) {
      rd_ptr += outport_pop_i;
    }
    if (push | pop) {
      count = count + (push ? 8 : 0) - (pop ? outport_pop_i : 0);
    }
    if (inport_last_i) {
      drain = 1;
    }
  }
  return o;
}
// END-CORE
// END-COMPONENT

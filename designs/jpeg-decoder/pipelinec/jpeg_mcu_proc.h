// core_jpeg's jpeg_mcu_proc: Huffman decoding of the scan, block by block, from the bit buffer. A block starts when the
// dequantizer has space for it; then for each code: fetch (the bit buffer's next 32 bits), look the code up in its
// table (jpeg_dht, a cycle), and output its coefficient, popping the code and the coefficient's bits. The first code
// is the DC difference from the component's previous DC; the rest are AC coefficients after runs of zeros, to the end
// of the block. jpeg_mcu_id gives each block's id; after the image's last block, end-of-image blocks follow.
// BEGIN-COMPONENT
#pragma once
#include "uintN_t.h"
#include "compiler.h"

// BEGIN-CORE
#define MODE_MONOCHROME 0
#define MODE_YCBCR_444 1
#define MODE_YCBCR_420 2
#define KIND_Y 0
#define KIND_CB 1
#define KIND_CR 2
#define KIND_EOI 3

// core_jpeg's jpeg_mcu_id: the kind (Y, Cb, Cr) and position of each block, in the scan's order of blocks within MCUs
// (monochrome: Y; 4:4:4: Y Cb Cr; 4:2:0: four Y blocks, a 2x2 square, then Cb and Cr), and the end of the image: the
// block after the last row's last MCU, for which it reports an end-of-image (EOI) block.
// BEGIN-STITCH
typedef struct jpeg_mcu_id_out_t {
  uint32_t block_id;  // {kind, row [13:0], column [15:0]} (in blocks).
  uint1_t end_of_image;
} jpeg_mcu_id_out_t;
jpeg_mcu_id_out_t jpeg_mcu_id(uint1_t rst_i, uint1_t img_start_i, uint1_t img_end_i, uint16_t img_width_i,
                              uint2_t img_mode_i, uint1_t start_of_block_i, uint1_t end_of_block_i) {
  // END-STITCH
  static uint2_t kind;
  static uint3_t mcu_idx;  // In 4:2:0, the block's index in the MCU (0-3: Y, 4: Cb, 5: Cr).
  static uint16_t block_x;
  static uint16_t block_y;
  static uint16_t y_count;
  static uint16_t mcu_row;
  static uint1_t end_of_image;
  jpeg_mcu_id_out_t o;
  o.block_id = uint16_uint16(uint2_uint14(kind, block_y), block_x);
  o.end_of_image = end_of_image;

  // The block's position. Monochrome and 4:4:4 step a block at a time (at the end of an MCU's last block); 4:2:0
  // places each Y block in its MCU's 2x2 square as it starts, from y_count (the Y blocks started in the MCU row, four
  // per MCU) and mcu_row (the MCU row's top block row). The image ends at the end of the last block row (in 4:2:0,
  // as the last MCU's Cr block starts).
  uint16_t blocks_x = (img_width_i + 7) >> 3;  // Blocks across. (The sum is 17 bits, as the original's.)
  uint16_t next_x = block_x + 1;
  uint16_t y_next = y_count + 1;
  uint1_t row_end = next_x == blocks_x;
  uint1_t mcu_row_end = y_next == (blocks_x << 1);
  uint1_t mono = img_mode_i == MODE_MONOCHROME;
  uint1_t ycc420 = img_mode_i == MODE_YCBCR_420;
  if (rst_i | img_start_i) {
    block_x = 0;
    block_y = 0;
    y_count = 0;
    mcu_row = 0;
    end_of_image = 0;
  } else if (end_of_block_i & (mono | ((img_mode_i == MODE_YCBCR_444) & (kind == KIND_CR)))) {
    block_x = row_end ? 0 : next_x;
    if (row_end) {
      block_y += 1;
      if (img_end_i) {
        end_of_image = 1;
      }
    }
  } else if (start_of_block_i & ycc420 & (kind == KIND_Y)) {
    block_x = uint14_uint1(y_count(15, 2), mcu_idx(0, 0));
    block_y = mcu_row + mcu_idx(1, 1);
    if (mcu_idx < 4) {
      y_count = mcu_row_end ? 0 : y_next;
      if (mcu_row_end) {
        mcu_row += 2;
      }
    }
  } else if (start_of_block_i & ycc420 & (kind == KIND_CR) & img_end_i & row_end) {
    end_of_image = 1;
  }

  // The block's kind, and in 4:2:0 its index in the MCU.
  if (rst_i | img_start_i) {
    kind = KIND_Y;
    mcu_idx = 0;
  } else if (start_of_block_i & o.end_of_image) {
    kind = KIND_EOI;
    mcu_idx = 0;
  } else if (mono) {
    kind = KIND_Y;
  } else if ((img_mode_i == MODE_YCBCR_444) & end_of_block_i) {
    kind = kind == KIND_CR ? KIND_Y : kind + 1;
  } else if (ycc420 & end_of_block_i) {
    kind = mcu_idx == 3 ? KIND_CB : (mcu_idx == 4 ? KIND_CR : KIND_Y);
    mcu_idx = mcu_idx == 5 ? 0 : mcu_idx + 1;
  }
  return o;
}

typedef enum mcu_state_t { MCU_IDLE, MCU_FETCH, MCU_LOOKUP, MCU_OUTPUT, MCU_END_BLOCK, MCU_END_IMAGE } mcu_state_t;

// The coefficient's bits, sign-extended as T.81 F.2.2.1's EXTEND does (a leading 0 is negative).
uint16_t extend(uint16_t v, uint4_t n) {
  uint16_t one = 1;
  uint4_t msb = n - 1;
  return ((n != 0) & !((v >> msb) & 1)) ? v - (one << n) + 1 : v;
}

// BEGIN-STITCH
typedef struct jpeg_mcu_proc_out_t {
  uint6_t inport_pop;     // Bits consumed.
  uint1_t lookup_req;
  uint2_t lookup_table;   // {chrominance, AC}.
  uint16_t lookup_input;
  uint1_t outport_valid;  // A coefficient,
  uint16_t outport_data;
  uint6_t outport_idx;    // at its position in zig-zag order,
  uint32_t outport_id;    // of this block.
  uint1_t outport_eob;    // The block ends.
} jpeg_mcu_proc_out_t;
jpeg_mcu_proc_out_t jpeg_mcu_proc(uint1_t rst_i, uint1_t img_start_i, uint1_t img_end_i, uint16_t img_width_i,
                                  uint2_t img_mode_i,
                                  uint1_t inport_valid_i, uint32_t inport_data_i,  // The bit buffer's next 32 bits.
                                  uint1_t lookup_valid_i, uint5_t lookup_width_i, uint8_t lookup_value_i,
                                  uint1_t outport_blk_space_i) {
  // END-STITCH
  static mcu_state_t state;
  static uint1_t first;      // The block's first code (the DC's) is next.
  static uint7_t coeff_idx;  // The next coefficient's (64 at the block's end; at most 79).
  static uint5_t width;      // The code's length,
  static uint8_t symbol;     // its symbol (run of zeros [7:4], coefficient size in bits [3:0]),
  static uint16_t rest;      // and the 16 bits after it.
  static uint16_t coeff;
  static uint16_t dc;
  static uint16_t dc_pred[3];
  static uint1_t push;
  jpeg_mcu_proc_out_t o;

  // A block starts (its codes, or after the image's last block, an end-of-image block, until the image ends).
  // BEGIN-STITCH
  uint1_t end_of_image;
  #pragma FEEDBACK end_of_image
  // END-STITCH
  uint1_t start = (state == MCU_IDLE) & outport_blk_space_i & (end_of_image | inport_valid_i);
  // BEGIN-STITCH
  jpeg_mcu_id_out_t id = jpeg_mcu_id(rst_i, img_start_i, img_end_i, img_width_i, img_mode_i, start,
                                     state == MCU_END_BLOCK);
  end_of_image = id.end_of_image;
  o.outport_id = id.block_id;
  // END-STITCH
  uint2_t kind = id.block_id >> 30;  // Y, Cb, Cr or end of image.

  uint4_t size = symbol;
  o.lookup_req = (state == MCU_FETCH) & inport_valid_i;
  o.lookup_table = uint1_uint1(kind != KIND_Y, !first);
  o.lookup_input = inport_data_i >> 16;
  o.inport_pop = state == MCU_OUTPUT ? width + size : 0;

  // Output, the cycle after OUTPUT (an EOB code's: not valid), or each cycle of an end-of-image block.
  o.outport_valid = push & (coeff_idx < 64);
  o.outport_data = coeff;
  o.outport_idx = coeff_idx;
  o.outport_eob = (state == MCU_END_BLOCK) | ((state == MCU_END_IMAGE) & push);
  push = rst_i ? 0 : ((state == MCU_OUTPUT) | (state == MCU_END_IMAGE));

  // The coefficient: a DC coefficient's added to its component's previous DC (reset at each image's start). (Below,
  // each register is updated after its last read, so that its hold path is its own: a flop enable.)
  uint5_t tail = 16 - size;  // (The coefficient's bits are rest's first size.)
  uint16_t value = extend(rest >> tail, size) + (coeff_idx == 0 ? dc_pred[kind] : 0);
  uint32_t c;
  if (img_start_i) {
    for (c = 0; c < 3; c += 1) {
      dc_pred[c] = 0;
    }
  } else if (state == MCU_END_BLOCK) {
    dc_pred[kind] = dc;
  }
  if (state == MCU_OUTPUT) {
    coeff = value;
    if (coeff_idx == 0) {
      dc = value;
    }
  }

  // The coefficient index: a step per code after the DC's, plus an AC code's run of zeros (ZRL, F0: 15 and its own
  // step), or to 64 at an end of block (EOB, 00). (The sequence, below, reads it before this update: block_end.)
  uint1_t block_end = coeff_idx >= 63;
  if (rst_i | img_start_i | (state == MCU_END_BLOCK)) {
    coeff_idx = 0;
  } else if ((state == MCU_FETCH) & !first & inport_valid_i) {
    coeff_idx += 1;
  } else if ((state == MCU_OUTPUT) & (coeff_idx != 0)) {
    coeff_idx = symbol == 0 ? 64 : coeff_idx + (symbol >> 4);
  }
  if (rst_i | (state == MCU_IDLE)) {
    first = 1;
  } else if (state == MCU_OUTPUT) {
    first = 0;
  }

  // The lookup's result.
  if ((state == MCU_LOOKUP) & lookup_valid_i) {
    width = lookup_width_i;
    symbol = lookup_value_i;
    uint5_t after = 16 - lookup_width_i;
    rest = inport_data_i >> after;
  }

  // The sequence.
  if (rst_i | img_start_i) {
    state = MCU_IDLE;
  } else if (state == MCU_IDLE) {
    if (start) {
      state = end_of_image ? MCU_END_IMAGE : MCU_FETCH;
    }
  } else if (state == MCU_FETCH) {
    if (block_end) {
      state = MCU_END_BLOCK;
    } else if (inport_valid_i) {
      state = MCU_LOOKUP;
    }
  } else if (state == MCU_LOOKUP) {
    if (lookup_valid_i) {
      state = MCU_OUTPUT;
    }
  } else if (state == MCU_OUTPUT) {
    state = MCU_FETCH;
  } else if (state == MCU_END_BLOCK) {
    state = MCU_IDLE;
  } else if (!img_end_i) {  // MCU_END_IMAGE
    state = MCU_IDLE;
  }
  return o;
}
// END-CORE
// END-COMPONENT

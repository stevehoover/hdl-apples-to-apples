// core_jpeg's jpeg_dqt: the quantization tables (DQT segments' bodies, written into a 4 x 64-byte RAM) and a two-stage
// pipeline that dequantizes each coefficient (times its table's entry, read from the RAM in the first stage) and
// moves it from zig-zag order to its row-major position in the block.
// BEGIN-COMPONENT
#pragma once
#include "uintN_t.h"
#include "compiler.h"

// BEGIN-CORE
// Zig-zag order (T.81 Figure 5): the k-th coefficient's row-major position. The scan runs along the anti-diagonals
// (row + column = d), down-left on odd ones and up-right on even ones. The table is built at compile time (the loops
// and their variables are constants), then indexed.
uint6_t zigzag(uint6_t k) {
  uint6_t table[64];
  uint32_t n = 0;
  uint32_t d;
  uint32_t i;
  for (d = 0; d < 15; d += 1) {
    for (i = 0; i < 8; i += 1) {
      if ((i <= d) & (d <= i + 7)) {
        table[n] = (d & 1) ? i * 8 + d - i : (d - i) * 8 + i;
        n += 1;
      }
    }
  }
  return table[k];
}

// BEGIN-STITCH
typedef struct jpeg_dqt_out_t {
  uint1_t inport_blk_space;  // A block may start: the IDCT can take it and no block end is in flight.
  uint1_t outport_valid;
  uint16_t outport_data;
  uint6_t outport_idx;       // Row-major.
  uint32_t outport_id;
  uint1_t outport_eob;
} jpeg_dqt_out_t;
jpeg_dqt_out_t jpeg_dqt(uint1_t rst_i, uint1_t img_start_i,  // (An image start drops the coefficients in flight.)
                        uint2_t img_dqt_table_y_i, uint2_t img_dqt_table_cb_i, uint2_t img_dqt_table_cr_i,
                        uint1_t cfg_valid_i,  // A DQT segment's body: per table, its number then 64 entries.
                        uint8_t cfg_data_i, uint1_t cfg_last_i,
                        uint1_t inport_valid_i,  // A coefficient,
                        uint16_t inport_data_i,
                        uint6_t inport_idx_i,    // at its position in zig-zag order,
                        uint32_t inport_id_i,    // of this block (its kind in [31:30]).
                        uint1_t inport_eob_i,    // The block ends (with or without a coefficient).
                        uint1_t outport_accept_i) {  // The IDCT can take a block.
  // END-STITCH
  static uint8_t dqt[4][64];
  static uint8_t cfg_idx;
  static uint2_t cfg_table;
  static uint1_t valid1;
  static uint16_t data1;
  static uint6_t idx1;
  static uint32_t id1;
  static uint8_t entry1;
  static uint1_t valid2;
  static uint16_t data2;
  static uint6_t idx2;
  static uint32_t id2;
  static uint2_t eob;  // Per stage.
  jpeg_dqt_out_t o;
  // BEGIN-STITCH
  o.outport_valid = valid2;
  o.outport_data = data2;
  o.outport_idx = idx2;
  o.outport_id = id2;
  // END-STITCH
  o.outport_eob = eob(1, 1);
  o.inport_blk_space = outport_accept_i & (eob == 0);

  // The tables: a segment's bytes are numbered from its first table's number (0xFF), as the original does, so that
  // a second table in the same segment overwrites the first's. Stage 1's table entry (by its block's kind: Y, Cb or
  // Cr; end-of-image blocks use table 0) is read from the RAM, PipelineC's built-in form, <array>_RAM_DP_RF_0(read
  // address, write address, data, write enable), an address per dimension, the read unregistered (entry1 is its read
  // register). (Tables are written only in an image's header, when no coefficients are read, so its Verilog's
  // handling of a read of the address being written doesn't matter: toolchains/pipelinec/README.md "Memories".)
  uint1_t cfg_first = cfg_valid_i & (cfg_idx == 0xFF);
  uint2_t kind = inport_id_i >> 30;
  uint2_t table_sel = 0;
  if (kind == 0) {
    table_sel = img_dqt_table_y_i;
  } else if (kind == 1) {
    table_sel = img_dqt_table_cb_i;
  } else if (kind == 2) {
    table_sel = img_dqt_table_cr_i;
  }
  uint8_t entry = dqt_RAM_DP_RF_0(table_sel, inport_idx_i, cfg_table, cfg_idx(5, 0), cfg_data_i,
                                  cfg_valid_i & !cfg_first);
  if (rst_i) {
    cfg_idx = 0xFF;
  } else if (cfg_valid_i) {
    cfg_idx = cfg_last_i ? 0xFF : cfg_idx + 1;
  }
  if (cfg_first) {
    cfg_table = cfg_data_i;
  }

  // Stage 2: the dequantized coefficient at its position. Stage 1: the coefficient and its table's entry.
  if (valid1) {
    data2 = data1 * entry1;
    idx2 = zigzag(idx1);
    id2 = id1;
  }
  if (inport_valid_i) {
    data1 = inport_data_i;
    idx1 = inport_idx_i;
    id1 = inport_id_i;
    entry1 = entry;
  }
  if (rst_i) {
    valid1 = 0;
    valid2 = 0;
    eob = 0;
  } else {
    valid2 = valid1 & !img_start_i;
    valid1 = inport_valid_i & !img_start_i;
    eob = uint1_uint1(eob(0, 0), inport_eob_i);
  }
  return o;
}
// END-CORE
// END-COMPONENT

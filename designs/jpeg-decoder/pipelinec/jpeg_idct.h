// core_jpeg's 2-D IDCT, jpeg_idct (../../jpeg-idct2d/SPEC.md), in PipelineC. Dequantized coefficients arrive one at a
// time, by position in their 8x8 block, and each block's 64 results leave in column-major order with the block's id:
//
//   coefficients -> blocks (input buffer, 4 blocks) -> rows (1-D IDCT) -> transpose (2 blocks, read by column)
//                -> cols (1-D IDCT)                  -> results, with the block's id from a FIFO of eight
//
// One block-buffer definition serves as both the input buffer and the transpose buffer, as in the SystemVerilog
// design; the 1-D IDCT is the jpeg-idct design's (idct_1d.h). C has no generics, and a function's static locals are
// its registers, so each is a macro declaring a function per specialization (as PipelineC's own libraries do).
// Within a cycle, C's sequential semantics: each sub-block's outputs are computed from its registers before its
// updates, and since none depends combinationally on its inputs, the sub-blocks are called in data-flow order. Reset
// (and an image start) clears control state only. The jpeg-idct2d design's (../../jpeg-idct2d/pipelinec/
// jpeg_idct.c), copied as a team reuses its own modules, here a sub-block of jpeg_core: its MAIN, which read and
// wrote port globals, is a function, jpeg_idct2d, taking the inputs (same names) and returning the outputs as a
// struct (fields named as the ports, without _o); its interface and its outputs' wiring are stitching (METRICS.md
// "Code tiers"). The logic is unchanged.
// BEGIN-COMPONENT
#pragma once
#include "uintN_t.h"
#include "intN_t.h"
#include "compiler.h"
#include "idct_1d.h"

// BEGIN-CORE
// Blocks of 64 values, written one at a time by row-major position and read four per cycle, a row (or, transposed,
// a column) every eight cycles, in the order the 1-D IDCT takes them (out idx 0-7): even-numbered values of the row
// at indexes 0, 2, 5 and 7, odd-numbered at 1, 3, 4 and 6. Bank k holds values 2k and 2k+1 of each row (column), so
// that a cycle reads one from each; a value's address in its bank is its block, then its offset: its row (column)
// and which of the pair it is.
typedef enum bb_state_t { BB_IDLE, BB_SETUP, BB_ACTIVE } bb_state_t;
uint2_t bb_bank(uint1_t transpose, uint6_t idx) {
  return transpose ? idx(5, 4) : idx(2, 1);
}
uint4_t bb_offset(uint1_t transpose, uint6_t idx) {
  return transpose ? idx(3, 0) : uint3_uint1(idx(5, 3), idx(0));
}
// The value bank k outputs at read-out position pos (row or column pos[5:3], index pos[2:0]).
uint6_t bb_value(uint1_t transpose, uint6_t pos, uint2_t k) {
  uint3_t v = uint2_uint1(k, pos(0) ^ pos(2));
  return transpose ? uint3_uint3(v, pos(5, 3)) : uint3_uint3(pos(5, 3), v);
}

// DECL_BLOCK_BUFFER(name, data_t, B, transpose, sparse): 2^B blocks of data_t, written and read in turn. A block is
// complete at in_last, and its read-out (two cycles after it's complete and out_ready, then 64 cycles) frees it.
// The banks are read (while reading a block) a cycle ahead. With sparse, values not written since the block was
// last read out read as 0 (a written bit per value, read alongside the banks). The banks are PipelineC's built-in
// RAMs, one per bank (each has one read port), with an unregistered read and a separate read register (rd_data):
// the built-in RAMs have no read enable (_RAM_DP_RF_1's registered read loads every cycle), and SV's read holds.
// BEGIN-STITCH
#define DECL_BLOCK_BUFFER(name, data_t, B, transpose, sparse) \
typedef struct name##_out_t { \
  uint1_t in_accept; /* The block being written isn't complete. */ \
  uint1_t valid; \
  data_t data[4]; \
  uint3_t idx; \
} name##_out_t; \
name##_out_t name(uint1_t rst, uint1_t flush, uint1_t in_valid, data_t in_data, uint6_t in_idx, uint1_t in_last, \
                  uint1_t out_ready) { \
  /* END-STITCH */ \
  static bb_state_t state; \
  static uint1_t complete[1 << B]; /* Complete and not yet read out. */ \
  static uint##B##_t wr_blk; \
  static uint##B##_t rd_blk; \
  static uint6_t rd_pos; \
  static data_t bank0[1 << B][16]; \
  static data_t bank1[1 << B][16]; \
  static data_t bank2[1 << B][16]; \
  static data_t bank3[1 << B][16]; \
  static data_t rd_data[4]; \
  static uint64_t written[1 << B]; \
  static uint1_t rd_written[4]; \
  name##_out_t o; \
  o.in_accept = !complete[wr_blk]; \
  o.valid = state == BB_ACTIVE; \
  o.idx = rd_pos(2, 0); \
  uint32_t k; \
  for (k = 0; k < 4; k += 1) { \
    o.data[k] = (sparse & !rd_written[k]) ? 0 : rd_data[k]; \
  } \
  \
  /* The banks: written by position, read in SETUP at the first position, then at each next one, into rd_data. */ \
  /* Each is a RAM of PipelineC's built-in form, <array>_RAM_DP_RF_0(read address, write address, data, write */ \
  /* enable), its read unregistered. (A block is never written while it's read, which its Verilog would get */ \
  /* wrong: toolchains/pipelinec/README.md "Memories".) */ \
  uint1_t wr = in_valid & o.in_accept; \
  uint2_t wr_bank = bb_bank(transpose, in_idx); \
  uint4_t wr_off = bb_offset(transpose, in_idx); \
  uint6_t rd_next = rd_pos + (state == BB_ACTIVE); \
  uint4_t rd_off = bb_offset(transpose, bb_value(transpose, rd_next, 0)); \
  data_t rd[4]; \
  rd[0] = bank0_RAM_DP_RF_0(rd_blk, rd_off, wr_blk, wr_off, in_data, wr & (wr_bank == 0)); \
  rd[1] = bank1_RAM_DP_RF_0(rd_blk, rd_off, wr_blk, wr_off, in_data, wr & (wr_bank == 1)); \
  rd[2] = bank2_RAM_DP_RF_0(rd_blk, rd_off, wr_blk, wr_off, in_data, wr & (wr_bank == 2)); \
  rd[3] = bank3_RAM_DP_RF_0(rd_blk, rd_off, wr_blk, wr_off, in_data, wr & (wr_bank == 3)); \
  uint1_t rd_done = (state == BB_ACTIVE) & (rd_pos == 63); \
  if (sparse) { \
    uint64_t rd_bits = written[rd_blk]; \
    if (state != BB_IDLE) { \
      for (k = 0; k < 4; k += 1) { \
        rd_written[k] = rd_bits >> bb_value(transpose, rd_next, k); \
      } \
    } \
    uint64_t one = 1; \
    if (rst | flush) { \
      for (k = 0; k < (1 << B); k += 1) { \
        written[k] = 0; \
      } \
    } else { \
      if (rd_done) { \
        written[rd_blk] = 0; \
      } \
      if (wr) { \
        written[wr_blk] = written[wr_blk] | (one << in_idx); \
      } \
    } \
  } \
  if (state != BB_IDLE) { \
    rd_data = rd; \
  } \
  \
  /* Read-out. */ \
  if (rst | flush) { \
    state = BB_IDLE; \
    for (k = 0; k < (1 << B); k += 1) { \
      complete[k] = 0; \
    } \
    wr_blk = 0; \
    rd_blk = 0; \
    rd_pos = 0; \
  } else { \
    if (state == BB_IDLE) { \
      if (complete[rd_blk] & out_ready) { \
        state = BB_SETUP; \
      } \
    } else if (state == BB_SETUP) { \
      state = BB_ACTIVE; \
    } else { \
      rd_pos += 1; \
      if (rd_done) { \
        state = BB_IDLE; \
      } \
    } \
    if (in_last & o.in_accept) { \
      complete[wr_blk] = 1; \
      wr_blk += 1; \
    } \
    if (rd_done) { \
      complete[rd_blk] = 0; \
      rd_blk += 1; \
    } \
  } \
  return o; \
}
// END-CORE

// BEGIN-CORE
// BEGIN-STITCH
DECL_BLOCK_BUFFER(blocks, int16_t, 2, 0, 1)
DECL_JPEG_IDCT(rows, int16_t, 11, 0)
DECL_BLOCK_BUFFER(transpose, int32_t, 1, 1, 0)
DECL_JPEG_IDCT(cols, int32_t, 15, 1)

typedef struct jpeg_idct2d_out_t {
  uint1_t inport_accept;
  uint1_t outport_valid;
  int32_t outport_data;
  uint6_t outport_idx;  // Of the result, row-major (results leave column by column).
  uint32_t outport_id;
} jpeg_idct2d_out_t;
jpeg_idct2d_out_t jpeg_idct2d(uint1_t rst_i, uint1_t img_start_i, uint1_t img_end_i, uint1_t inport_valid_i,
                              int16_t inport_data_i, uint6_t inport_idx_i, uint1_t inport_eob_i, uint32_t inport_id_i,
                              uint1_t outport_accept_i) {
  // END-STITCH
  // The pipeline: coefficients to rows to columns. (The transpose buffer is never full: it drains as it fills.)
  // BEGIN-STITCH
  jpeg_idct2d_out_t o;
  blocks_out_t row = blocks(rst_i, img_start_i, inport_valid_i, inport_data_i, inport_idx_i, inport_eob_i,
                            outport_accept_i);
  jpeg_idct_out_t x = rows(rst_i, img_start_i, row.valid, row.data, row.idx);
  transpose_out_t col = transpose(rst_i, img_start_i, x.valid, x.data, x.idx, x.valid & (x.idx == 63), 1);
  jpeg_idct_out_t y = cols(rst_i, img_start_i, col.valid, col.data, col.idx);
  o.inport_accept = row.in_accept;
  o.outport_valid = y.valid;
  o.outport_data = y.data;
  o.outport_idx = y.idx;
  // END-STITCH

  // Block ids, from each block's end of input to its last result: a FIFO of eight (pointers with a wrap bit). Ends
  // of blocks the input buffer doesn't accept are pushed too, as in the original; when it's empty, its output is
  // whatever its read pointer addresses. (Inline, as SV's: PipelineC's library FIFO, fifo.h's FIFO_FWFT, has no
  // reset or flush, and shows an entry two cycles after its push.)
  // BEGIN-LIBRARY
  static uint32_t ids[8];
  static uint4_t id_wr;
  static uint4_t id_rd;
  o.outport_id = ids[id_rd(2, 0)];
  uint1_t ids_full = id_wr == (id_rd ^ 8);
  uint1_t ids_empty = id_wr == id_rd;
  if (rst_i | img_start_i) {
    id_wr = 0;
    id_rd = 0;
  } else {
    if (inport_eob_i & !ids_full) {
      ids[id_wr(2, 0)] = inport_id_i;
      id_wr += 1;
    }
    if (y.valid & (y.idx == 63) & !ids_empty) {
      id_rd += 1;
    }
  }
  // END-LIBRARY
  return o;
}
// END-CORE
// END-COMPONENT

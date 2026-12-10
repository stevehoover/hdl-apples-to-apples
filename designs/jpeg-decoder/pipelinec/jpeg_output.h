// core_jpeg's jpeg_output (../../jpeg-output/SPEC.md) in PipelineC: the decoder's output stage. The 2-D IDCT's
// samples (each block's 64 in column order, with the block's id: its kind and position) are written by position into
// three block buffers, Y, Cb and Cr (DECL_OUTPUT_BUFFER: a RAM, a level count and a one-sample output stage), and each
// Y block's id into a FIFO (id_fifo). Once a block is buffered in all three (4:2:0: a whole MCU), its pixels are read
// out one per cycle in raster order (in 4:2:0, each chroma sample for a 2x2 of pixels), converted to RGB and
// registered as the output, with their coordinates from the id. The sub-blocks, and their instantiation, are the
// stitching. As in the SystemVerilog design, behavior is the original's, quirks included (noted "Original:"), and
// reset clears only control state. C has no generics, and a function's static locals are its registers, so the
// buffer is a macro declaring a function per specialization; within a cycle, C's sequential semantics: each
// sub-block's outputs are computed from its registers before its updates, and since none depends combinationally on
// its inputs, the stage computes their inputs, calls them, then uses their outputs. The jpeg-output design's
// (../../jpeg-output/pipelinec/jpeg_output.c), copied as a team reuses its own modules, here a sub-block of
// jpeg_core: its MAIN, which read and wrote port globals, is a function taking the inputs (same names) and returning
// the outputs as a struct (fields named as the ports, without _o); its interface and its outputs' wiring are
// stitching (METRICS.md "Code tiers"). The logic is unchanged.
// BEGIN-COMPONENT
#pragma once
#include "uintN_t.h"
#include "intN_t.h"
#include "compiler.h"

// BEGIN-CORE
#define MODE_MONOCHROME 0
#define MODE_YCBCR_444 1
#define MODE_YCBCR_420 2
#define KIND_Y 0
#define KIND_CB 1
#define KIND_CR 2
#define KIND_EOI 3  // The blocks after an image's last.
typedef struct block_id_t {
  uint2_t kind;
  uint14_t y;  // The block's position, in blocks.
  uint16_t x;
} block_id_t;

// 4:2:0 chroma: pixel p of an MCU (in Y block p[7:6], row p[5:3], column p[2:0]) reads row {p[7], p[5:4]} and
// column {p[6], p[2:1]} of the MCU's chroma block.
uint6_t chroma_pos(uint8_t p) {
  return uint3_uint3(uint1_uint2(p(7), p(5, 4)), uint1_uint2(p(6), p(2, 1)));
}

// DECL_OUTPUT_BUFFER(name, B, AW, chroma): a block buffer of 2^B 64-sample blocks (AW = B + 6 address bits), each
// sample written at its position in the block that the write count has reached, and read out in order (raster
// order; for 4:2:0 chroma, an MCU's pixels in turn) through an output stage: the RAM's registered read and a skid
// register, which keeps a sample offered but not taken. Its outputs: the next sample (or, if there's none, the RAM's
// last read) and the level, samples written and not yet popped (4:2:0 chroma: pixels, four per sample).
// BEGIN-STITCH
typedef struct output_buffer_t {
  int32_t data;
  uint32_t level;
} output_buffer_t;
#define DECL_OUTPUT_BUFFER(name, B, AW, chroma) \
output_buffer_t name(uint1_t rst, uint1_t flush, uint1_t upsample, uint1_t push, uint6_t push_idx, int32_t push_data, \
                     uint1_t pop) { \
  /* END-STITCH */ \
  static int32_t ram[64 << B]; \
  static int32_t rd_data; \
  static uint##AW##_t wr_ptr; \
  static uint##AW##_t rd_ptr; \
  static int32_t skid_data; \
  static uint1_t rd_valid; \
  static uint1_t skid; \
  static uint32_t level; /* 32 bits, as the original's: after an image's last pixel, a 4:2:0 chroma level grows. */ \
  static uint8_t pix; \
  static uint##B##_t mcu; /* 4:2:0: the MCU's chroma block, which advances every 256 pixels. */ \
  static uint6_t up_addr; /* 4:2:0: the next read's position. */ \
  output_buffer_t o; \
  uint1_t valid = rd_valid | skid; \
  o.data = skid ? skid_data : rd_data; \
  o.level = level; \
  \
  /* A read is taken (the address advances) when there's a sample to read and the output stage is free or being */ \
  /* popped. (Original: a chroma buffer reads while its level counts more than one sample, including the one in */ \
  /* its output stage; the Y buffer while its write count is ahead of its reads.) */ \
  uint1_t read_ok = chroma ? (level > 1) : (wr_ptr != rd_ptr); \
  uint1_t advance = read_ok & (!valid | pop); \
  \
  /* The output stage: the skid register takes a read sample that isn't popped, and holds it until it is. */ \
  if (rd_valid & !skid & !pop) { \
    skid_data = rd_data; \
  } \
  /* The RAM: read every cycle, registered, and written whenever a sample comes (a flush doesn't stop it). */ \
  /* (Original: the read isn't held, and a pop with no sample shows it.) A plain array, not a PipelineC RAM, */ \
  /* whose Verilog would read the new sample on a same-cycle write (toolchains/pipelinec/README.md "Memories"); */ \
  /* flat, as SV's (in the decoder, a 2-D one, [block][position], tripped a Verilator miscompile: the README). */ \
  uint##AW##_t rd_addr = upsample ? uint##B##_uint6(mcu, up_addr) : rd_ptr; \
  rd_data = ram[rd_addr]; \
  if (push) { \
    uint##B##_t wr_blk = wr_ptr >> 6; \
    uint##AW##_t wr_addr = uint##B##_uint6(wr_blk, push_idx); \
    ram[wr_addr] = push_data; \
  } \
  if (rst | flush) { \
    rd_valid = 0; \
    skid = 0; \
  } else { \
    rd_valid = advance; \
    skid = valid & !pop; \
  } \
  \
  if (rst | flush) { \
    level = 0; \
  } else if (push | (pop & valid)) { \
    level = level + (push ? (upsample ? 4 : 1) : 0) - (pop & valid); \
  } \
  /* (Original: a flush doesn't clear up_addr, so an image's first read can use the last's.) */ \
  uint8_t next_pix = pix + 1; \
  if (rst) { \
    up_addr = 0; \
  } else if (advance) { \
    up_addr = chroma_pos(next_pix); \
  } \
  if (rst | flush) { \
    wr_ptr = 0; \
    rd_ptr = 0; \
    pix = 0; \
    mcu = 0; \
  } else { \
    if (push) { \
      wr_ptr += 1; \
    } \
    if (advance) { \
      rd_ptr += 1; \
      if (pix == 255) { \
        mcu += 1; \
      } \
      pix = next_pix; \
    } \
  } \
  return o; \
}

// The block ids: a FIFO of eight (pushes when full are dropped), its head readable even when empty. (Hand-built, as
// SV's: PipelineC's library FIFO, fifo.h's FIFO_FWFT, has no reset or flush, and shows an entry two cycles after its
// push. Not generic: one use, where C's generics would be a DECL_ macro.)
// BEGIN-LIBRARY
typedef struct id_fifo_t {
  uint1_t valid;
  block_id_t data;
} id_fifo_t;
id_fifo_t id_fifo(uint1_t rst, uint1_t flush, uint1_t push, block_id_t data, uint1_t pop) {
  static block_id_t mem[8];
  static uint3_t wr_ptr;
  static uint3_t rd_ptr;
  static uint4_t count;
  id_fifo_t o;
  o.valid = count != 0;
  o.data = mem[rd_ptr];
  uint1_t do_push = push & (count != 8);
  uint1_t do_pop = pop & o.valid;
  if (rst | flush) {
    wr_ptr = 0;
    rd_ptr = 0;
    count = 0;
  } else {
    if (do_push) {
      mem[wr_ptr] = data;
      wr_ptr += 1;
    }
    if (do_pop) {
      rd_ptr += 1;
    }
    if (do_push != do_pop) {
      count = do_push ? count + 1 : count - 1;
    }
  }
  return o;
}
// END-LIBRARY

// BEGIN-STITCH
DECL_OUTPUT_BUFFER(y_buffer, 3, 9, 0)
DECL_OUTPUT_BUFFER(cx_buffer, 2, 8, 1)
// END-STITCH

// Color conversion's 0-255 saturation.
uint8_t saturate(int32_t v) {
  return v < 0 ? 0 : (v > 255 ? 255 : v);
}

// BEGIN-STITCH
typedef struct jpeg_output_out_t {
  uint1_t inport_accept;
  uint1_t outport_valid;
  uint16_t outport_width;
  uint16_t outport_height;
  uint16_t outport_pixel_x;
  uint16_t outport_pixel_y;
  uint8_t outport_pixel_r;
  uint8_t outport_pixel_g;
  uint8_t outport_pixel_b;
  uint1_t idle;
} jpeg_output_out_t;
jpeg_output_out_t jpeg_output(uint1_t rst_i, uint1_t img_start_i, uint1_t img_end_i, uint16_t img_width_i,
                              uint16_t img_height_i, uint2_t img_mode_i, uint1_t inport_valid_i, int32_t inport_data_i,
                              uint6_t inport_idx_i, uint32_t inport_id_i, uint1_t outport_accept_i) {
  // END-STITCH
  static uint1_t active;
  static uint6_t pix;
  static uint2_t quad;
  static uint1_t valid;
  static uint16_t pixel_x;
  static uint16_t pixel_y;
  static uint8_t pixel_r;
  static uint8_t pixel_g;
  static uint8_t pixel_b;
  static uint1_t idle;
  // BEGIN-STITCH
  jpeg_output_out_t o;
  o.outport_valid = valid;
  o.outport_pixel_x = pixel_x;
  o.outport_pixel_y = pixel_y;
  o.outport_pixel_r = pixel_r;
  o.outport_pixel_g = pixel_g;
  o.outport_pixel_b = pixel_b;
  o.idle = idle;
  o.outport_width = img_width_i;
  o.outport_height = img_height_i;
  // END-STITCH

  // Samples go to their kind's buffer, end-of-image blocks' to all three; each Y block's id, with its first sample,
  // to the FIFO. A block's pixels are popped one per cycle that the output register is free.
  block_id_t in_id;
  in_id.kind = inport_id_i >> 30;
  in_id.y = inport_id_i >> 16;
  in_id.x = inport_id_i;
  uint1_t eoi = in_id.kind == KIND_EOI;
  uint1_t push_y = inport_valid_i & ((in_id.kind == KIND_Y) | eoi);
  uint1_t push_cb = inport_valid_i & ((in_id.kind == KIND_CB) | eoi);
  uint1_t push_cr = inport_valid_i & ((in_id.kind == KIND_CR) | eoi);
  uint1_t upsample = img_mode_i == MODE_YCBCR_420;
  uint1_t pop = active & (!valid | outport_accept_i);

  // BEGIN-STITCH
  output_buffer_t y = y_buffer(rst_i, img_start_i, 0, push_y, inport_idx_i, inport_data_i, pop);
  output_buffer_t cb = cx_buffer(rst_i, img_start_i, upsample, push_cb, inport_idx_i, inport_data_i, pop);
  output_buffer_t cr = cx_buffer(rst_i, img_start_i, upsample, push_cr, inport_idx_i, inport_data_i, pop);
  id_fifo_t ids = id_fifo(rst_i, img_start_i, push_y & (inport_idx_i == 0), in_id, pop & (pix == 63));
  block_id_t id = ids.data;  // The oldest Y block's: the one being output.
  // END-STITCH

  // Blocks are taken while there's room for two more Y blocks and a chroma block's worth of 4:2:0 pixels, and
  // always once idle. (Original: the Cr level stands for both chroma buffers'.)
  o.inport_accept = ((y.level <= 384) & (cr.level <= 128)) | idle;

  // Color conversion (JFIF YCbCr to RGB, coefficients in 1/4096ths; samples are centered on 0), saturated. (Each
  // product cast to 32 bits, as the original's: PipelineC would widen it.)
  int32_t luma = 128 + y.data;
  int32_t r = luma;
  int32_t g = luma;
  int32_t b = luma;
  if (img_mode_i != MODE_MONOCHROME) {
    r = luma + ((int32_t)(cr.data * 5743) >> 12);                                       // 1.402 Cr
    g = luma - ((int32_t)(cb.data * 1410) >> 12) - ((int32_t)(cr.data * 2925) >> 12);  // 0.34414 Cb, 0.71414 Cr
    b = luma + ((int32_t)(cb.data * 7258) >> 12);                                       // 1.772 Cb
  }

  // The output pixel, registered as it's popped (at its block's position x 8, plus its column and row), valid
  // unless it's an end-of-image block's.
  if (rst_i) {
    valid = 0;
  } else if (!valid | outport_accept_i) {
    valid = active & (id.kind != KIND_EOI);
  }
  if (pop) {
    uint13_t block_x = id.x;
    uint13_t block_y = id.y;
    pixel_x = uint13_uint3(block_x, pix(2, 0));
    pixel_y = uint13_uint3(block_y, pix(5, 3));
    pixel_r = saturate(r);
    pixel_g = saturate(g);
    pixel_b = saturate(b);
  }

  // Read-out: a block's 64 pixels, from when it's buffered (4:2:0: its whole MCU, for the first of the MCU's four
  // Y blocks, counted by quad). (Original: an unsupported mode waits as 4:2:0 does.)
  if (rst_i | img_start_i) {
    active = 0;
    pix = 0;
    quad = 0;
  } else if (!active) {
    if (img_mode_i == MODE_MONOCHROME) {
      active = y.level >= 64;
    } else if (img_mode_i == MODE_YCBCR_444) {
      active = (y.level >= 64) & (cb.level >= 64) & (cr.level >= 64);
    } else {
      active = (quad != 0) | ((y.level >= 256) & (cb.level >= 256) & (cr.level >= 256));
    }
  } else if (pop) {
    if (pix == 63) {
      active = 0;
      if (upsample) {
        quad += 1;
      }
    }
    pix += 1;
  }

  // Idle from reset, and from when an end-of-image block is the oldest, until the next image.
  if (rst_i) {
    idle = 1;
  } else if (img_start_i) {
    idle = 0;
  } else if (ids.valid & (id.kind == KIND_EOI)) {
    idle = 1;
  }
  return o;
}
// END-CORE
// END-COMPONENT

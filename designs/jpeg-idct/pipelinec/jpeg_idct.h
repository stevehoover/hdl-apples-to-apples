// core_jpeg's 1-D IDCT (../SPEC.md) in PipelineC, written once as macros and specialized into the host's two modules
// by jpeg_idct_x.c and jpeg_idct_y.c.
//
// Reuse: C has no templates or generics, and a PipelineC function's static locals are its registers, so a component
// that varies by type or constant is a macro declaring a function per specialization, as PipelineC's libraries do
// (DECL_STREAM_TYPE, FIFO_FWFT) and as ../../ring/pipelinec@generic does. DECL_JPEG_IDCT(name, in_t, out_shift,
// transposed) declares the IDCT as function `name`, its three differences being its arguments: the coefficients'
// type in_t (int16_t or int32_t, sign-extended to 32 bits by C's conversion), the results' arithmetic right shift
// out_shift, and whether the output index is transposed (a constant condition, which PipelineC reduces to one
// side). JPEG_IDCT_MODULE(name, in_t, out_shift, transposed) wraps it as a module with the originals' ports
// (DECL_INPUT/DECL_OUTPUT globals, named as declared; the clock declared by CLK_MHZ). Ports are global names, so
// one PipelineC build holds one such module: each module is its own source file and build
// (../../../toolchains/pipelinec/build.sh).
//
// Clock by clock: the function's body is a cycle, with C's sequential semantics, so it runs the pipeline from its
// end back to its start, each stage reading the registers of the stage before it before they're updated. The C
// front end has no reset: rst_i is ordinary logic.
// BEGIN-COMPONENT
#pragma once
#include "uintN_t.h"
#include "intN_t.h"
#include "compiler.h"

// A result: its index in the 8x8 block (row-major, or transposed).
typedef struct jpeg_idct_out_t {
  uint1_t valid;
  int32_t data;
  uint6_t idx;
} jpeg_idct_out_t;

// BEGIN-CORE
// cos(k pi/16) x 4096.
#define C1 4017
#define C2 3784
#define C3 3406
#define C4 2896
#define C5 2276
#define C6 1567
#define C7 799

// x * 181/256 (1/sqrt(2)), the product 32 bits as in the original (it can overflow), the quotient rounded toward
// zero as by C's division (which PipelineC would build as a divider).
int32_t inv_sqrt2(int32_t x) {
  int32_t p = x * 181;
  return (p + (p < 0 ? 255 : 0)) >> 8;
}
// END-CORE

// A row's coefficients arrive four a cycle, as pairs (0/1, 2/3, 4/5, 6/7), over eight cycles: the input index
// chooses the five multipliers' operands (a, b), whose products pass through two registers (prod, mul) to the
// butterflies (s, t), three stages behind; results are registered a stage later, and leave one a cycle.
#define DECL_JPEG_IDCT(name, in_t, out_shift, transposed) \
jpeg_idct_out_t name(uint1_t rst, uint1_t img_start, uint1_t valid, in_t coef[4], uint3_t idx) { \
  /* BEGIN-CORE */ \
  static int32_t i0; /* Coefficient 0 + 4, then 0 - 4, for multiplier 4. */ \
  static int32_t a[5]; \
  static int16_t b[5]; \
  static int32_t prod[5]; \
  static int32_t mul[5]; \
  static uint1_t stage_valid[4]; \
  static uint3_t stage_idx[4]; \
  static int32_t s5, s6, s7, t0, t1, t2, t3, t4, t5, t6, t7, t6_5, t5_6; \
  static int32_t result[8]; \
  static int32_t result7; /* Until the previous row's has been output. */ \
  static uint7_t pending; /* Results to output. */ \
  static uint6_t ptr; /* The output's index. */ \
  \
  /* Output, seven cycles after the results; a reset or image start clears its sequencing. */ \
  jpeg_idct_out_t o; \
  uint7_t p = pending; \
  uint6_t i = ptr; \
  o.valid = p(6, 6); \
  o.data = result[i(2, 0)]; \
  o.idx = transposed ? uint3_uint3(i(2, 0), i(5, 3)) : i; \
  pending = uint6_uint1(p(5, 0), stage_valid[3]); \
  ptr += o.valid; \
  if (rst | img_start) { \
    pending = 0; \
    ptr = 0; \
  } \
  /* Results: four after index 3, four after 7. */ \
  if (stage_valid[3]) { \
    if (stage_idx[3] == 3) { \
      result[0] = (t0 + t7) >> out_shift; \
      result7 = (t0 - t7) >> out_shift; \
      result[3] = (t3 + t4) >> out_shift; \
      result[4] = (t3 - t4) >> out_shift; \
    } else if (stage_idx[3] == 6) { \
      result[7] = result7; \
    } else if (stage_idx[3] == 7) { \
      result[2] = (t2 + s5) >> out_shift; \
      result[5] = (t2 - s5) >> out_shift; \
      result[1] = (t1 + s6) >> out_shift; \
      result[6] = (t1 - s6) >> out_shift; \
    } \
  } \
  /* Butterflies, on the products of the input three cycles before. */ \
  uint3_t at = stage_idx[2]; \
  if (at == 0) { \
    t3 = mul[0] + mul[1]; \
  } else if (at == 1) { \
    s7 = mul[0] + mul[1]; \
    s6 = mul[2] + mul[3]; \
    t0 = mul[4]; \
  } else if (at == 2) { \
    int32_t s0 = t0; \
    t0 = s0 + t3; \
    t3 = s0 - t3; \
    t7 = s6 + s7; \
  } else if (at == 3) { \
    t4 = (mul[0] - mul[1]) + (mul[2] - mul[3]); \
  } else if (at == 4) { \
    t0 = mul[0] - mul[1]; \
    s5 = mul[2] - mul[3]; \
  } else if (at == 5) { \
    t3 = mul[0] - mul[1]; \
    t4 = mul[4]; \
    t5 = t0 - s5; \
    t6 = s7 - s6; \
  } else if (at == 6) { \
    t1 = t4 + t3; \
    t2 = t4 - t3; \
    t6_5 = t6 - t5; \
    t5_6 = t5 + t6; \
  } else { \
    s5 = inv_sqrt2(t6_5); \
    s6 = inv_sqrt2(t5_6); \
  } \
  uint32_t k; \
  for (k = 3; k > 0; k -= 1) { \
    stage_valid[k] = stage_valid[k - 1]; \
    stage_idx[k] = stage_idx[k - 1]; \
  } \
  stage_valid[0] = valid; \
  stage_idx[0] = idx; \
  for (k = 0; k < 5; k += 1) { \
    mul[k] = prod[k]; \
    prod[k] = a[k] * b[k]; \
  } \
  /* Multiplier operands, by input index (3 and 4 alike; 6 and 7 none). */ \
  int32_t x[4]; \
  for (k = 0; k < 4; k += 1) { \
    x[k] = coef[k]; \
  } \
  if (idx == 0) { \
    i0 = x[0] + x[2]; \
    a[0] = x[1]; b[0] = C2; \
    a[1] = x[3]; b[1] = C6; \
  } else if (idx == 1) { \
    a[0] = x[0]; b[0] = C1; \
    a[1] = x[3]; b[1] = C7; \
    a[2] = x[2]; b[2] = C5; \
    a[3] = x[1]; b[3] = C3; \
    a[4] = i0; b[4] = C4; \
  } else if (idx == 2) { \
    i0 = x[0] - x[2]; \
  } else if ((idx == 3) | (idx == 4)) { \
    a[0] = x[0]; b[0] = C7; \
    a[1] = x[3]; b[1] = C1; \
    a[2] = x[2]; b[2] = C3; \
    a[3] = x[1]; b[3] = C5; \
  } else if (idx == 5) { \
    a[0] = x[1]; b[0] = C6; \
    a[1] = x[3]; b[1] = C2; \
    a[4] = i0; b[4] = C4; \
  } \
  \
  /* Reset clears only the sequencing: the next row overwrites the data. */ \
  if (rst) { \
    for (k = 0; k < 4; k += 1) { \
      stage_valid[k] = 0; \
    } \
  } \
  /* END-CORE */ \
  return o; \
}
// END-COMPONENT

// The module: the originals' ports, coefficients of type in_t.
#define JPEG_IDCT_MODULE(name, in_t, out_shift, transposed) \
DECL_JPEG_IDCT(PPCAT(name, _idct), in_t, out_shift, transposed) \
DECL_INPUT(uint1_t, clk_i) \
CLK_MHZ(clk_i, 100.0) \
DECL_INPUT(uint1_t, rst_i) \
DECL_INPUT(uint1_t, img_start_i) \
DECL_INPUT(uint1_t, img_end_i) \
DECL_INPUT(uint1_t, inport_valid_i) \
DECL_INPUT(in_t, inport_data0_i) \
DECL_INPUT(in_t, inport_data1_i) \
DECL_INPUT(in_t, inport_data2_i) \
DECL_INPUT(in_t, inport_data3_i) \
DECL_INPUT(uint3_t, inport_idx_i) \
DECL_OUTPUT(uint1_t, outport_valid_o) \
DECL_OUTPUT(int32_t, outport_data_o) \
DECL_OUTPUT(uint6_t, outport_idx_o) \
MAIN_MHZ(name, 100.0) \
void name() { \
  in_t coef[4]; \
  coef[0] = inport_data0_i; \
  coef[1] = inport_data1_i; \
  coef[2] = inport_data2_i; \
  coef[3] = inport_data3_i; \
  jpeg_idct_out_t o = PPCAT(name, _idct)(rst_i, img_start_i, inport_valid_i, coef, inport_idx_i); \
  outport_valid_o = o.valid; \
  outport_data_o = o.data; \
  outport_idx_o = o.idx; \
}

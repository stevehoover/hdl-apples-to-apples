// core_jpeg's jpeg_core (../SPEC.md) in PipelineC: the whole baseline JPEG decoder, JPEG file bytes in and RGB pixels
// with their coordinates out, as a pipeline of the original's modules, each a function (every call an instance; its
// static locals are its registers) taking its inputs and returning a struct of its outputs:
//
//   jpeg_input      markers and segments: DQT bodies to jpeg_dqt, the frame header's fields to the stages, scan bytes
//   jpeg_bitbuffer  the scan's next 32 bits, from any bit position
//   jpeg_mcu_proc   Huffman decoding of each block's coefficients (with jpeg_dht, the standard tables generated from
//                   T.81 Annex K at compile time, and jpeg_mcu_id, each block's kind and position)
//   jpeg_dqt        dequantization, and zig-zag order to row-major
//   jpeg_idct2d     the 2-D IDCT (block buffers and the 1-D IDCT, for rows and for columns)
//   jpeg_output     YCbCr to RGB (4:2:0 chroma upsampled) and the pixel output
//
// Flow control: the bit buffer holds back scan bytes when full; a block's decoding starts only when the IDCT can take
// it; the output stage holds back IDCT blocks when its buffers are full. Reused as a team reuses its own modules:
// jpeg_input (jpeg-input), jpeg_idct2d and the 1-D IDCT (jpeg-idct2d, jpeg-idct) and jpeg_output (jpeg-output),
// each a MAIN with port globals made a function (each file's header says). The entropy decoding is new. Reset (and an
// image start) clears only control state; the C front end has no reset, so rst_i is ordinary logic.
//
// This is a drop-in module, written clock by clock: the MAIN function's body is one cycle. Its ports are global wires
// marked as top-level inputs and outputs (DECL_INPUT/DECL_OUTPUT, after the stages, whose same-named parameters they'd
// otherwise shadow), named as the original's; pipelinec.args names the top entity. The stages are called in data-flow
// order, within a cycle in C's sequential order, so the signals flowing back (accepts, the bits consumed, lookup
// results) are read before the call that produces them: #pragma FEEDBACK makes such a local a wire whose value is the
// one assigned later in the cycle (none is combinational from its own use: no loop).
// BEGIN-COMPONENT
#include "uintN_t.h"
#include "intN_t.h"
#include "compiler.h"
#include "jpeg_input.h"
#include "jpeg_bitbuffer.h"
#include "jpeg_dht.h"
#include "jpeg_mcu_proc.h"
#include "jpeg_dqt.h"
#include "jpeg_idct.h"
#include "jpeg_output.h"

DECL_INPUT(uint1_t, clk_i)
CLK_MHZ(clk_i, 100.0)
DECL_INPUT(uint1_t, rst_i)
DECL_INPUT(uint1_t, inport_valid_i)  // JPEG file bytes, four per word (AXI-Stream).
DECL_INPUT(uint32_t, inport_data_i)
DECL_INPUT(uint4_t, inport_strb_i)
DECL_INPUT(uint1_t, inport_last_i)
DECL_INPUT(uint1_t, outport_accept_i)
DECL_OUTPUT(uint1_t, inport_accept_o)
DECL_OUTPUT(uint1_t, outport_valid_o)  // A pixel.
DECL_OUTPUT(uint16_t, outport_width_o)
DECL_OUTPUT(uint16_t, outport_height_o)
DECL_OUTPUT(uint16_t, outport_pixel_x_o)
DECL_OUTPUT(uint16_t, outport_pixel_y_o)
DECL_OUTPUT(uint8_t, outport_pixel_r_o)
DECL_OUTPUT(uint8_t, outport_pixel_g_o)
DECL_OUTPUT(uint8_t, outport_pixel_b_o)
DECL_OUTPUT(uint1_t, idle_o)

MAIN_MHZ(jpeg_core, 100.0)
void jpeg_core() {
  // BEGIN-CORE
  // BEGIN-STITCH
  uint1_t scan_accept;
  #pragma FEEDBACK scan_accept
  uint6_t bits_pop;
  #pragma FEEDBACK bits_pop
  jpeg_dht_out_t lookup;
  #pragma FEEDBACK lookup
  uint1_t blk_space;
  #pragma FEEDBACK blk_space
  uint1_t idct_accept;
  #pragma FEEDBACK idct_accept
  uint1_t output_accept;
  #pragma FEEDBACK output_accept

  jpeg_input_out_t parse = jpeg_input(rst_i, inport_valid_i, inport_data_i, inport_strb_i, inport_last_i, 1, 1,
                                   scan_accept);
  jpeg_bitbuffer_out_t bits = jpeg_bitbuffer(rst_i, parse.img_start, parse.data_valid, parse.data_data, parse.data_last,
                                             bits_pop);
  scan_accept = bits.inport_accept;
  jpeg_mcu_proc_out_t mcu = jpeg_mcu_proc(rst_i, parse.img_start, parse.img_end, parse.img_width, parse.img_mode,
                                          bits.outport_valid, bits.outport_data, lookup.lookup_valid,
                                          lookup.lookup_width, lookup.lookup_value, blk_space);
  bits_pop = mcu.inport_pop;
  lookup = jpeg_dht(rst_i, mcu.lookup_req, mcu.lookup_table, mcu.lookup_input);
  jpeg_dqt_out_t dq = jpeg_dqt(rst_i, parse.img_start, parse.img_dqt_table_y, parse.img_dqt_table_cb, parse.img_dqt_table_cr,
                               parse.dqt_cfg_valid, parse.dqt_cfg_data, parse.dqt_cfg_last, mcu.outport_valid,
                               mcu.outport_data, mcu.outport_idx, mcu.outport_id, mcu.outport_eob, idct_accept);
  blk_space = dq.inport_blk_space;
  jpeg_idct2d_out_t idct = jpeg_idct2d(rst_i, parse.img_start, parse.img_end, dq.outport_valid, dq.outport_data,
                                       dq.outport_idx, dq.outport_eob, dq.outport_id, output_accept);
  idct_accept = idct.inport_accept;
  jpeg_output_out_t pixels = jpeg_output(rst_i, parse.img_start, parse.img_end, parse.img_width, parse.img_height, parse.img_mode,
                                      idct.outport_valid, idct.outport_data, idct.outport_idx, idct.outport_id,
                                      outport_accept_i);
  output_accept = pixels.inport_accept;

  inport_accept_o = parse.inport_accept;
  outport_valid_o = pixels.outport_valid;
  outport_width_o = pixels.outport_width;
  outport_height_o = pixels.outport_height;
  outport_pixel_x_o = pixels.outport_pixel_x;
  outport_pixel_y_o = pixels.outport_pixel_y;
  outport_pixel_r_o = pixels.outport_pixel_r;
  outport_pixel_g_o = pixels.outport_pixel_g;
  outport_pixel_b_o = pixels.outport_pixel_b;
  idle_o = pixels.idle;
  // END-STITCH
  // END-CORE
}
// END-COMPONENT

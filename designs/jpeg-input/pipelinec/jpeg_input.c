// core_jpeg's jpeg_input (../SPEC.md) in PipelineC, a drop-in module, written clock by clock: the MAIN function's
// body is one cycle, its static locals are registers and other locals are wires. The ports are global wires
// marked as top-level inputs and outputs (DECL_INPUT/DECL_OUTPUT), named as the original's; the clock is such an
// input, declared a clock by CLK_MHZ (PipelineC otherwise names it for its rate, clk_100p0); pipelinec.args names
// the top entity. The C front end has no reset: rst_i is ordinary logic.
// BEGIN-COMPONENT
#include "uintN_t.h"
#include "compiler.h"
#include "arrays.h"

DECL_INPUT(uint1_t, clk_i)
CLK_MHZ(clk_i, 100.0)
DECL_INPUT(uint1_t, rst_i)
DECL_INPUT(uint1_t, inport_valid_i)
DECL_INPUT(uint32_t, inport_data_i)
DECL_INPUT(uint4_t, inport_strb_i)
DECL_INPUT(uint1_t, inport_last_i)
DECL_INPUT(uint1_t, dqt_cfg_accept_i)
DECL_INPUT(uint1_t, dht_cfg_accept_i)
DECL_INPUT(uint1_t, data_accept_i)
DECL_OUTPUT(uint1_t, inport_accept_o)
DECL_OUTPUT(uint1_t, img_start_o)
DECL_OUTPUT(uint1_t, img_end_o)
DECL_OUTPUT(uint16_t, img_width_o)
DECL_OUTPUT(uint16_t, img_height_o)
DECL_OUTPUT(uint2_t, img_mode_o)
DECL_OUTPUT(uint2_t, img_dqt_table_y_o)
DECL_OUTPUT(uint2_t, img_dqt_table_cb_o)
DECL_OUTPUT(uint2_t, img_dqt_table_cr_o)
DECL_OUTPUT(uint1_t, dqt_cfg_valid_o)
DECL_OUTPUT(uint8_t, dqt_cfg_data_o)
DECL_OUTPUT(uint1_t, dqt_cfg_last_o)
DECL_OUTPUT(uint1_t, dht_cfg_valid_o)
DECL_OUTPUT(uint8_t, dht_cfg_data_o)
DECL_OUTPUT(uint1_t, dht_cfg_last_o)
DECL_OUTPUT(uint1_t, data_valid_o)
DECL_OUTPUT(uint8_t, data_data_o)
DECL_OUTPUT(uint1_t, data_last_o)

// BEGIN-CORE
// Where the parser is: between images, between segments, in a segment (its length, then its body), or in the
// entropy-coded data after SOS. (Enum constants are prefixed: VHDL, which they become, is case-insensitive.)
typedef enum phase_t { PH_IDLE, PH_ACTIVE, PH_LEN_HI, PH_LEN_LO, PH_BODY, PH_SCAN } phase_t;
typedef enum segment_t { SEG_SKIP, SEG_DQT, SEG_DHT, SEG_SOF, SEG_SOS } segment_t;

#define JPEG_MONOCHROME 0
#define JPEG_YCBCR_444 1
#define JPEG_YCBCR_420 2
#define JPEG_UNSUPPORTED 3

// The frame header (SOF0) fields used, per component (Y, Cb, Cr) its sampling factors and quantization table.
typedef struct frame_t {
  uint16_t height;
  uint16_t width;
  uint8_t components;
  uint8_t factors[3];
  uint2_t tables[3];
  uint2_t mode;
} frame_t;
// END-CORE

MAIN_MHZ(jpeg_input, 100.0)
void jpeg_input() {
  // BEGIN-CORE
  static uint2_t byte_idx;  // The input word's byte being read.
  static uint8_t prev;      // The byte before (0 after a word with last).
  static phase_t phase;
  static segment_t seg;     // The segment being read.
  static uint16_t length;   // Its body's bytes left.
  static uint6_t idx;       // Its body's bytes read.
  static frame_t frame;
  static uint1_t eof;
  static uint1_t start;
  static uint1_t scan_valid;  // The entropy-coded byte in scan_data is still to be sent.
  static uint8_t scan_data;
  // END-CORE
  img_start_o = start;
  img_width_o = frame.width;
  img_height_o = frame.height;
  img_mode_o = frame.mode;
  img_dqt_table_y_o = frame.tables[0];
  img_dqt_table_cb_o = frame.tables[1];
  img_dqt_table_cr_o = frame.tables[2];
  data_data_o = scan_data;
  // BEGIN-CORE

  // The byte: the word's byte_idx'th, if its strobe is set; and markers (FF xx) it completes.
  uint8_t bytes[4];
  UINT_TO_BYTE_ARRAY(bytes, 4, inport_data_i)
  uint1_t strobes[4];
  UINT_TO_BIT_ARRAY(strobes, 4, inport_strb_i)
  uint8_t b = strobes[byte_idx] ? bytes[byte_idx] : 0;
  uint1_t marker = prev == 0xFF;
  uint1_t soi = marker & (b == 0xD8);
  uint1_t eoi = marker & (b == 0xD9);
  uint1_t sos = marker & (b == 0xDA);
  uint1_t pad = marker & (b == 0x00);  // The 00 stuffed after an FF data byte.

  // Handshakes: a byte is taken when its stream accepts it (stuffing is dropped); the word, with its last byte.
  uint1_t in_body = phase == PH_BODY;
  uint1_t in_dqt = in_body & (seg == SEG_DQT);
  uint1_t in_dht = in_body & (seg == SEG_DHT);
  uint1_t in_sof = in_body & (seg == SEG_SOF);
  uint1_t in_scan = phase == PH_SCAN;
  uint1_t accept = 1;
  if (in_dqt) {
    accept = dqt_cfg_accept_i;
  } else if (in_dht) {
    accept = dht_cfg_accept_i;
  } else if (in_scan) {
    accept = data_accept_i | pad;
  }
  uint1_t take = inport_valid_i & accept;
  uint1_t body_end = in_body & take & (length <= 1);
  inport_accept_o = accept & ((byte_idx == 3) | inport_last_i);
  dqt_cfg_valid_o = in_dqt & inport_valid_i;
  dht_cfg_valid_o = in_dht & inport_valid_i;
  dqt_cfg_last_o = inport_last_i | (length == 1);
  // END-CORE
  dqt_cfg_data_o = b;
  dht_cfg_data_o = b;
  dht_cfg_last_o = dqt_cfg_last_o;
  // BEGIN-CORE

  // Entropy-coded data, a byte behind (so that EOI can mark the last), with the stuffing removed.
  data_valid_o = scan_valid & inport_valid_i & !eoi;
  data_last_o = scan_valid & inport_valid_i & eoi;
  if (inport_valid_i & data_accept_i) {
    scan_valid = in_scan & !pad & !eoi;
    scan_data = b;
  } else if (!in_scan) {
    scan_valid = 0;
  }

  img_end_o = eof | (inport_valid_i & eoi);
  if ((phase == PH_IDLE) & soi) {
    eof = 0;
  } else if (img_end_o) {
    eof = 1;
  }
  if (inport_valid_i & sos) {
    start = 0;
  } else if ((phase == PH_IDLE) & soi) {
    start = 1;
  }

  // The frame header: its mode from the sampling factors at its end; fields by position; cleared by SOF0.
  if (in_sof & body_end & !inport_last_i) {
    if (frame.components == 1) {
      frame.mode = JPEG_MONOCHROME;
    } else if (frame.components == 3) {
      uint1_t chroma_11 = (frame.factors[1] == 0x11) & (frame.factors[2] == 0x11);
      if (chroma_11 & (frame.factors[0] == 0x11)) {
        frame.mode = JPEG_YCBCR_444;
      } else if (chroma_11 & (frame.factors[0] == 0x22)) {
        frame.mode = JPEG_YCBCR_420;
      }
    }
  }
  if (in_sof) {
    uint16_t height = frame.height;
    uint16_t width = frame.width;
    if (idx == 1) {
      frame.height = uint8_uint8(b, 0);
    } else if (idx == 2) {
      frame.height = uint8_uint8(height(15, 8), b);
    } else if (idx == 3) {
      frame.width = uint8_uint8(b, 0);
    } else if (idx == 4) {
      frame.width = uint8_uint8(width(15, 8), b);
    } else if (idx == 5) {
      frame.components = b;
    }
    uint32_t c;
    for (c = 0; c < 3; c += 1) {
      if (idx == 7 + 3 * c) {
        frame.factors[c] = b;
      }
      if (idx == 8 + 3 * c) {
        frame.tables[c] = b;
      }
    }
  }
  frame_t no_frame = {0};
  no_frame.mode = JPEG_UNSUPPORTED;
  if (marker & (b == 0xC0)) {
    frame = no_frame;
  }

  if (take) {
    byte_idx = inport_last_i ? 0 : byte_idx + 1;
    prev = inport_last_i ? 0 : b;
  }

  // The parser.
  if (phase == PH_IDLE) {
    if (soi) {
      phase = PH_ACTIVE;
    }
  } else if (phase == PH_ACTIVE) {
    if (eoi) {
      phase = PH_IDLE;
    } else if (marker) {
      phase = PH_LEN_HI;
      if (b == 0xDB) {
        seg = SEG_DQT;
      } else if (b == 0xC4) {
        seg = SEG_DHT;
      } else if (b == 0xC0) {
        seg = SEG_SOF;
      } else if (b == 0xDA) {
        seg = SEG_SOS;
      } else if ((b == 0xC2) | (b == 0xDD) | ((b >= 0xD0) & (b <= 0xD7)) | ((b >= 0xE0) & (b <= 0xEF)) |
                 (b == 0xFE)) {
        seg = SEG_SKIP;  // SOF2, DRI, RSTn, APPn, COM.
      } else {
        phase = PH_ACTIVE;
      }
    }
  } else if (phase == PH_LEN_HI) {
    idx = 0;
    if (inport_valid_i) {
      phase = PH_LEN_LO;
    }
  } else if (phase == PH_LEN_LO) {
    if (inport_valid_i) {
      length = b - 2;  // (The original's: the high byte is ignored.)
      phase = PH_BODY;
    }
  } else if (in_body) {
    if (take) {
      length -= 1;
      idx += 1;
    }
    if (body_end) {
      phase = seg == SEG_SOS ? PH_SCAN : PH_ACTIVE;
    }
  } else if (eoi) {
    phase = PH_IDLE;
  }
  if (take & inport_last_i) {
    phase = PH_IDLE;
  }

  if (rst_i) {
    byte_idx = 0;
    prev = 0;
    phase = PH_IDLE;
    frame = no_frame;
    eof = 1;
    start = 0;
    scan_valid = 0;
  }
  // END-CORE
}
// END-COMPONENT

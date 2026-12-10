// core_jpeg's jpeg_input (../../jpeg-input/SPEC.md) in PipelineC: a byte stream from the input words, a marker/segment
// state machine (the segment kind held apart from the parse phase), the frame header's fields, and the scan data
// delayed a byte so that EOI's FF is dropped. The jpeg-input design's (../../jpeg-input/pipelinec/jpeg_input.c),
// copied as a team reuses its own modules, here a sub-block of jpeg_core: its MAIN, which read and wrote port globals,
// is a function taking the inputs (same names) and returning the outputs as a struct (fields named as the ports,
// without _o), the usual PipelineC component form; its interface and its outputs' wiring are stitching (METRICS.md
// "Code tiers"). The logic is unchanged.
// BEGIN-COMPONENT
#pragma once
#include "uintN_t.h"
#include "compiler.h"
#include "arrays.h"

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

// BEGIN-STITCH
typedef struct jpeg_input_out_t {
  uint1_t inport_accept;
  uint1_t img_start;
  uint1_t img_end;
  uint16_t img_width;
  uint16_t img_height;
  uint2_t img_mode;
  uint2_t img_dqt_table_y;
  uint2_t img_dqt_table_cb;
  uint2_t img_dqt_table_cr;
  uint1_t dqt_cfg_valid;
  uint8_t dqt_cfg_data;
  uint1_t dqt_cfg_last;
  uint1_t dht_cfg_valid;
  uint8_t dht_cfg_data;
  uint1_t dht_cfg_last;
  uint1_t data_valid;
  uint8_t data_data;
  uint1_t data_last;
} jpeg_input_out_t;
jpeg_input_out_t jpeg_input(uint1_t rst_i, uint1_t inport_valid_i, uint32_t inport_data_i, uint4_t inport_strb_i,
                            uint1_t inport_last_i, uint1_t dqt_cfg_accept_i, uint1_t dht_cfg_accept_i,
                            uint1_t data_accept_i) {
  // END-STITCH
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
  // BEGIN-STITCH
  jpeg_input_out_t o;
  o.img_start = start;
  o.img_width = frame.width;
  o.img_height = frame.height;
  o.img_mode = frame.mode;
  o.img_dqt_table_y = frame.tables[0];
  o.img_dqt_table_cb = frame.tables[1];
  o.img_dqt_table_cr = frame.tables[2];
  o.data_data = scan_data;
  // END-STITCH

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
  o.inport_accept = accept & ((byte_idx == 3) | inport_last_i);
  o.dqt_cfg_valid = in_dqt & inport_valid_i;
  o.dht_cfg_valid = in_dht & inport_valid_i;
  o.dqt_cfg_last = inport_last_i | (length == 1);
  // BEGIN-STITCH
  o.dqt_cfg_data = b;
  o.dht_cfg_data = b;
  o.dht_cfg_last = o.dqt_cfg_last;
  // END-STITCH

  // Entropy-coded data, a byte behind (so that EOI can mark the last), with the stuffing removed.
  o.data_valid = scan_valid & inport_valid_i & !eoi;
  o.data_last = scan_valid & inport_valid_i & eoi;
  if (inport_valid_i & data_accept_i) {
    scan_valid = in_scan & !pad & !eoi;
    scan_data = b;
  } else if (!in_scan) {
    scan_valid = 0;
  }

  o.img_end = eof | (inport_valid_i & eoi);
  if ((phase == PH_IDLE) & soi) {
    eof = 0;
  } else if (o.img_end) {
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
  return o;
}
// END-CORE
// END-COMPONENT

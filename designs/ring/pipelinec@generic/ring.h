// The ring (../SPEC.md) in PipelineC, generic over the payload. C has no templates, so, like PipelineC's own
// libraries (stream.h, handshake.h), a macro declares the types and function for given types:
// DECL_RING(name, n, dest_t, data_t) declares ring function `name` with n stops carrying data_t payloads (any type
// with a stream(data_t), from DECL_STREAM_TYPE).
// BEGIN-COMPONENT
#pragma once
#include "uintN_t.h"
#include "stream/stream.h"

#define ring_pkt_t(name) PPCAT(name,_pkt_t)
#define ring_out_t(name) PPCAT(name,_out_t)
#define DECL_RING(name, n, dest_t, data_t) \
/* BEGIN-CORE */ \
typedef struct ring_pkt_t(name) { \
  dest_t dest; \
  data_t data; \
} ring_pkt_t(name); \
DECL_STREAM_TYPE(ring_pkt_t(name)) \
/* END-CORE */ \
typedef struct ring_out_t(name) { \
  uint1_t in_ready[n]; \
  stream(data_t) output[n]; \
} ring_out_t(name); \
ring_out_t(name) name(uint1_t reset, stream(ring_pkt_t(name)) input[n]) { \
  ring_out_t(name) o; \
  /* BEGIN-CORE */ \
  static stream(ring_pkt_t(name)) ring_regs[n]; /* Written by each stop, for the next. */ \
  stream(ring_pkt_t(name)) next[n]; \
  uint32_t i; \
  for (i = 0; i < n; i += 1) { \
    stream(ring_pkt_t(name)) up = ring_regs[(i + n - 1) % n]; \
    stream(ring_pkt_t(name)) pkt = up.valid ? up : input[i]; \
    uint1_t exits = pkt.valid & (pkt.data.dest == i); \
    o.in_ready[i] = !up.valid; \
    next[i] = pkt; \
    next[i].valid = pkt.valid & !exits & !reset; \
    /* END-CORE */ \
    o.output[i].valid = exits; \
    o.output[i].data = pkt.data.data; \
    /* BEGIN-CORE */ \
  } \
  ring_regs = next; \
  /* END-CORE */ \
  return o; \
}
// END-COMPONENT

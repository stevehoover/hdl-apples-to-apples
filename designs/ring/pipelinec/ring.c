// The ring (../SPEC.md) in PipelineC: function ring, with stream ports, and the module ring_dut wrapping it, a MAIN
// (its body is one clock cycle) whose flat ports are DECL_INPUT/DECL_OUTPUT globals, its clock named by CLK_MHZ
// (PipelineC otherwise names it for its rate, clk_100p0); pipelinec.args names the top entity.
// BEGIN-COMPONENT
#include "uintN_t.h"
#include "stream/stream.h"

#define N 4  // Stops (dest is uint2_t: log2(N) bits).

// BEGIN-CORE
typedef struct packet_t {
  uint2_t dest;
  uint16_t data;
} packet_t;
DECL_STREAM_TYPE(packet_t)  // stream(packet_t): {packet_t data; uint1_t valid;}
// END-CORE
DECL_STREAM_TYPE(uint16_t)

typedef struct ring_out_t {
  uint1_t in_ready[N];
  stream(uint16_t) output[N];
} ring_out_t;

ring_out_t ring(uint1_t reset, stream(packet_t) input[N]) {
  ring_out_t o;
  // BEGIN-CORE
  static stream(packet_t) ring_regs[N];  // Written by each stop, for the next.
  stream(packet_t) next[N];
  uint32_t i;
  for (i = 0; i < N; i += 1) {
    stream(packet_t) up = ring_regs[(i + N - 1) % N];
    stream(packet_t) pkt = up.valid ? up : input[i];
    uint1_t exits = pkt.valid & (pkt.data.dest == i);
    o.in_ready[i] = !up.valid;
    next[i] = pkt;
    next[i].valid = pkt.valid & !exits & !reset;
    // END-CORE
    o.output[i].valid = exits;
    o.output[i].data = pkt.data.data;
    // BEGIN-CORE
  }
  ring_regs = next;
  // END-CORE
  return o;
}
// END-COMPONENT

#include "compiler.h"

DECL_INPUT(uint1_t, clk)
CLK_MHZ(clk, 100.0)
DECL_INPUT(uint1_t, reset)
DECL_INPUT(uint4_t, in_valid)
DECL_INPUT(uint8_t, in_dest)
DECL_INPUT(uint64_t, in_data)
DECL_OUTPUT(uint4_t, in_ready)
DECL_OUTPUT(uint4_t, out_valid)
DECL_OUTPUT(uint64_t, out_data)

#pragma MAIN_MHZ ring_dut 100.0
void ring_dut() {
  stream(packet_t) input[N];
  uint32_t i;
  for (i = 0; i < N; i += 1) {
    input[i].valid = in_valid >> i;
    input[i].data.dest = in_dest >> (2 * i);
    input[i].data.data = in_data >> (16 * i);
  }
  ring_out_t o = ring(reset, input);
  uint1_t valid[N];
  uint16_t data[N];
  for (i = 0; i < N; i += 1) {
    valid[i] = o.output[i].valid;
    data[i] = o.output[i].data;
  }
  in_ready = uint1_array4_le(o.in_ready);
  out_valid = uint1_array4_le(valid);
  out_data = uint16_array4_le(data);
}

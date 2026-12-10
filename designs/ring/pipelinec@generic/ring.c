// The generic ring (ring.h) instantiated with the spec's 16-bit data, as function ring, and the module ring_dut
// wrapping it as in ../pipelinec/ring.c.
#include "ring.h"
#include "compiler.h"

#define N 4
DECL_STREAM_TYPE(uint16_t)
DECL_RING(ring, N, uint2_t, uint16_t)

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
  stream(ring_pkt_t(ring)) input[N];
  uint32_t i;
  for (i = 0; i < N; i += 1) {
    input[i].valid = in_valid >> i;
    input[i].data.dest = in_dest >> (2 * i);
    input[i].data.data = in_data >> (16 * i);
  }
  ring_out_t(ring) o = ring(reset, input);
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

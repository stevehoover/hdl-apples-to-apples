// The ring (../SPEC.md) in SystemVerilog, generic over the payload: a type parameter, T (any packed type).
// BEGIN-COMPONENT
module ring #(parameter int N = 4, parameter type T = logic, localparam int DW = $clog2(N)) (
   input  logic clk, reset,
   input  logic [N-1:0] in_valid,
   input  logic [N-1:0][DW-1:0] in_dest,
   input  T [N-1:0] in_data,
   output logic [N-1:0] in_ready,
   output logic [N-1:0] out_valid,
   output T [N-1:0] out_data
);
   // BEGIN-CORE
   typedef struct packed {logic [DW-1:0] dest; T data;} pkt_t;
   logic [N-1:0] ring_valid;  // Written by each stop, for the next.
   pkt_t ring_pkt [N];

   for (genvar i = 0; i < N; i++) begin : stop
      localparam int UP = (i + N - 1) % N;
      logic up, valid, exits;
      pkt_t pkt;
      assign up = ring_valid[UP];
      assign pkt = up ? ring_pkt[UP] : {in_dest[i], in_data[i]};
      assign valid = up || in_valid[i];
      assign exits = valid && pkt.dest == DW'(i);
      assign in_ready[i] = ! up;
      always_ff @(posedge clk) begin
         ring_valid[i] <= ! reset && valid && ! exits;
         ring_pkt[i] <= pkt;
      end
      // END-CORE
      assign out_valid[i] = exits;
      assign out_data[i] = pkt.data;
   // BEGIN-CORE
   end
   // END-CORE
endmodule
// END-COMPONENT

// The spec's ring_dut: N=4, 16-bit payloads, with flat ports.
module ring_dut (input logic clk, reset, input logic [3:0] in_valid, input logic [7:0] in_dest,
                 input logic [63:0] in_data, output logic [3:0] in_ready, output logic [3:0] out_valid,
                 output logic [63:0] out_data);
   ring #(.N(4), .T(logic [15:0])) ring (.*);
endmodule

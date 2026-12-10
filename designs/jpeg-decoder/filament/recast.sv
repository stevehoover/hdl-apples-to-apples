// The Recast primitive of jpeg_core.fil (whose header says why): a wire, which Filament types as a value at one
// time, in, and the same value at another, out.
// BEGIN-COMPONENT
// BEGIN-CORE
// BEGIN-STITCH
module Recast #(parameter WIDTH = 1) (input wire [WIDTH-1:0] in, output wire [WIDTH-1:0] out);
   assign out = in;
endmodule
// END-STITCH
// END-CORE
// END-COMPONENT

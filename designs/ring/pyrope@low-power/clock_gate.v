// The clock gate for ring.prp's gated clocks (see toolchains/pyrope/build.sh): sky130's integrated clock gate cell,
// or its behavior.
module clock_gate(input CLK, input EN, output GCLK);
`ifdef SYNTHESIS
   sky130_fd_sc_hd__dlclkp_1 icg (.GCLK(GCLK), .CLK(CLK), .GATE(EN));
`else
   reg en_latched;
   always @(CLK or EN) if (! CLK) en_latched = EN;
   assign GCLK = CLK & en_latched;
`endif
endmodule

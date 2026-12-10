// A clock gate (imported by ring.si): sky130's integrated clock gate cell, or its behavior.
// BEGIN-COMPONENT
module clk_gate(input clk, input en, output gclk);
`ifdef SYNTHESIS
  sky130_fd_sc_hd__dlclkp_1 icg(.GCLK(gclk), .CLK(clk), .GATE(en));
`else
  reg en_latched;
  always @* if (!clk) en_latched = en;
  assign gclk = clk & en_latched;
`endif
endmodule
// END-COMPONENT

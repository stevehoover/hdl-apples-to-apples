\m5_TLV_version 1d --clkGate: tl-x.org
\m5
   // The ring (../SPEC.md) in TL-Verilog, low-power (@low-power): the base code with when-conditions, compiled with
   // --clkGate (line 1), so SandPiper clock-gates the staging flip-flops of invalid transactions. The copy forwarded
   // to the next stop (/continue) is under ?$continue, so its flip-flops are clocked only when a packet moves on. (Just
   // `?$valid` over the stop's logic, one line, gates more coarsely: only idle stops.)
   // BEGIN-COMPONENT
   use(m5-1.0)
\SV
   // The clock gate SandPiper's --clkGate instantiates: sky130's integrated clock gate cell, or its behavior.
   module clk_gate (output wire gated_clk, input wire free_clk, func_en, pwr_en, gating_override);
      wire en = func_en && (pwr_en || gating_override);
   `ifdef SYNTHESIS
      sky130_fd_sc_hd__dlclkp_1 icg (.GCLK(gated_clk), .CLK(free_clk), .GATE(en));
   `else
      logic latched_en;
      always_latch if (! free_clk) latched_en = en;
      assign gated_clk = free_clk && latched_en;
   `endif
   endmodule
\TLV ring(#_n, $_reset)
   // #_n stops, /port[*]. Each takes the transaction in its |ring@1/in ($valid, $dest and any other fields), when
   // $in_ready, and delivers it at its destination stop, as |ring@1$out_valid and the transaction's fields.
   // BEGIN-CORE
   /port[m5_calc(#_n-1):0]
      |ring
         @1
            /upstream
               $continue = /port[(#port + #_n - 1) % #_n]|ring/continue>>1$continue;
               $ANY = /port[(#port + #_n - 1) % #_n]|ring/continue>>1$ANY;
            $valid = /in$valid || /upstream$continue;
            ?$valid
               $ANY = /upstream$continue ? /upstream$ANY : /in$ANY;
               $exit = $dest == #port;
            /continue  // The transaction, as forwarded to the next stop.
               $continue = ! $_reset && |ring$valid && ! |ring$exit;
               ?$continue
                  $ANY = |ring$ANY;
            $in_ready = ! /upstream$continue;
            $out_valid = $valid && $exit;
   // END-CORE
// END-COMPONENT
\SV
   module ring_dut (input logic clk, reset, input logic [3:0] in_valid, input logic [7:0] in_dest,
                    input logic [63:0] in_data, output logic [3:0] in_ready, output logic [3:0] out_valid,
                    output logic [63:0] out_data);
\TLV
   m5+ring(4, *reset)
   /port[*]
      |ring
         @1
            /in
               $valid = *in_valid[port];
               $dest[1:0] = *in_dest[port * 2 +: 2];
               $data[15:0] = *in_data[port * 16 +: 16];
            *in_ready[port] = $in_ready;
            *out_valid[port] = $out_valid;
            *out_data[port * 16 +: 16] = $data;
\SV
   endmodule

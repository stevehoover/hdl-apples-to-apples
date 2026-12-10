\m5_TLV_version 1d: tl-x.org
\m5
   // The ring (../SPEC.md) in TL-Verilog: the DAC 2020 code, as a macro, instantiated in ring_dut.
   // BEGIN-COMPONENT
   use(m5-1.0)
\TLV ring(#_n, $_reset)
   // #_n stops, /port[*]. Each takes the transaction in its |ring@1/in ($valid, $dest and any other fields), when
   // $in_ready, and delivers it at its destination stop, as |ring@1$exit and the transaction's fields.
   // BEGIN-CORE
   /port[m5_calc(#_n-1):0]
      |ring
         @1
            /upstream
               $ANY = /port[(#port + #_n - 1) % #_n]|ring>>1$ANY;
            $ANY = /upstream$continue ? /upstream$ANY : /in$ANY;
            $valid = /in$valid || /upstream$continue;
            $exit = $valid && $dest == #port;
            $continue = ! $_reset && $valid && ! $exit;
            $in_ready = ! /upstream$continue;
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
            *out_valid[port] = $exit;
            *out_data[port * 16 +: 16] = $data;
\SV
   endmodule

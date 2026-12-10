\m5_TLV_version 1d: tl-x.org
\SV
   // core_jpeg's 1-D IDCT (../SPEC.md), written once as a TL-Verilog macro, which jpeg_idct_x.tlv and jpeg_idct_y.tlv
   // each instantiate in a module with the original's ports (SandPiper makes one module per file, so the macro is a
   // library they include). The differences are where TL-Verilog puts them:
   // - input width: the module's port declarations; the macro sign-extends whatever it's given ($signed);
   // - output shift: a macro argument (#_shift), substituted as text;
   // - output index: the macro gives the running index $Ptr, and jpeg_idct_y wires it to its port transposed.
   // Macro arguments are text, so inputs are passed as their port references; they're read in the stage that uses
   // them, as the original reads its inputs and reset.
// BEGIN-COMPONENT
\TLV jpeg_idct($_reset, $_start, $_valid, $_idx, $_data0, $_data1, $_data2, $_data3, #_shift)
   // |idct: a row of coefficients, four a cycle for eight cycles (@1 $_valid, $_idx 0-7), feeds five multipliers
   // (@2, products used @4) on a schedule the index selects, and butterflies (@4) whose results go out (@4) a cycle
   // each, six cycles after the row: $out_valid, $out_data and the row-major index $Ptr. $_start clears the output
   // sequencing.
   \SV_plus
      // BEGIN-CORE
      // Ck: cos(k pi/16) x4096.
      localparam [11:0] C1 = 4017, C2 = 3784, C3 = 3406, C4 = 2896, C5 = 2276, C6 = 1567, C7 = 799;
      function automatic logic [31:0] scale(logic signed [31:0] v); return v >>> #_shift; endfunction
      function automatic logic [31:0] rsqrt2(logic signed [31:0] v); return v * 181 / 256; endfunction  // 1/sqrt(2)
   |idct
      @1
         // END-CORE
         $valid = $_valid;
         $idx[2:0] = $_idx;
         $in0[31:0] = \$signed($_data0);
         $in1[31:0] = \$signed($_data1);
         $in2[31:0] = \$signed($_data2);
         $in3[31:0] = \$signed($_data3);
         // BEGIN-CORE
         // (The sum, then the difference, of inputs 0 and 2, for multiplier 4.)
         $Isum[31:0] <= $idx == 0 ? $in0 + $in2 : $idx == 2 ? $in0 - $in2 : $Isum;
         // Multiplier operands (input and coefficient), loaded at the indices whose products are used, else held
         // (recirculated from the previous transaction).
         $load01 = $idx <= 5 && $idx != 2;
         $load23 = $idx == 1 || $idx == 3 || $idx == 4;
         $load4 = $idx == 1 || $idx == 5;
         $op0[31:0] = ! $load01 ? >>1$op0 : $idx == 0 || $idx == 5 ? $in1 : $in0;
         $co0[11:0] = ! $load01 ? >>1$co0 : $idx == 0 ? C2 : $idx == 1 ? C1 : $idx == 5 ? C6 : C7;
         $op1[31:0] = ! $load01 ? >>1$op1 : $in3;
         $co1[11:0] = ! $load01 ? >>1$co1 : $idx == 0 ? C6 : $idx == 1 ? C7 : $idx == 5 ? C2 : C1;
         $op2[31:0] = ! $load23 ? >>1$op2 : $in2;
         $co2[11:0] = ! $load23 ? >>1$co2 : $idx == 1 ? C5 : C3;
         $op3[31:0] = ! $load23 ? >>1$op3 : $in1;
         $co3[11:0] = ! $load23 ? >>1$co3 : $idx == 1 ? C3 : C5;
         $op4[31:0] = ! $load4 ? >>1$op4 : $Isum;
      @2
         $m0[31:0] = $op0 * $co0;
         $m1[31:0] = $op1 * $co1;
         $m2[31:0] = $op2 * $co2;
         $m3[31:0] = $op3 * $co3;
         $m4[31:0] = $op4 * C4;
      @4
         // A reset drops the rows in flight.
         $reset = $_reset;
         $d01[31:0] = $m0 - $m1;
         $d23[31:0] = $m2 - $m3;
         $Ot0[31:0] <= $idx == 1 ? $m4 : $idx == 2 ? $Ot0 + $Ot3 : $idx == 4 ? $d01 : $Ot0;
         $Ot1[31:0] <= $idx == 6 ? $Ot4 + $Ot3 : $Ot1;
         $Ot2[31:0] <= $idx == 6 ? $Ot4 - $Ot3 : $Ot2;
         $Ot3[31:0] <= $idx == 0 ? $m0 + $m1 : $idx == 2 ? $Ot0 - $Ot3 : $idx == 5 ? $d01 : $Ot3;
         $Ot4[31:0] <= $idx == 3 ? $d01 + $d23 : $idx == 5 ? $m4 : $Ot4;
         $Ot5[31:0] <= $idx == 5 ? $Ot0 - $Os5 : $Ot5;
         $Ot6[31:0] <= $idx == 5 ? $Os7 - $Os6 : $Ot6;
         $Ot7[31:0] <= $idx == 2 ? $Os6 + $Os7 : $Ot7;
         $Os5[31:0] <= $idx == 4 ? $d23 : $idx == 7 ? rsqrt2($Ot65) : $Os5;
         $Os6[31:0] <= $idx == 1 ? $m2 + $m3 : $idx == 7 ? rsqrt2($Ot56) : $Os6;
         $Os7[31:0] <= $idx == 1 ? $m0 + $m1 : $Os7;
         $Ot65[31:0] <= $idx == 6 ? $Ot6 - $Ot5 : $Ot65;
         $Ot56[31:0] <= $idx == 6 ? $Ot5 + $Ot6 : $Ot56;
         // Final butterflies, results i and 7 - i, in the next cycle (from the previous transaction, as for the
         // original's next stage): 0, 3, 4 and 7 after index 3 (7 held back until index 6, as the previous row's is
         // still to go out), 1, 2, 5 and 6 after index 7.
         $live = $valid && ! ($reset || >>1$reset || >>2$reset || >>3$reset);
         $outer = >>1$live && >>1$idx == 3;
         $last = >>1$live && >>1$idx == 6;
         $inner = >>1$live && >>1$idx == 7;
         ?$outer
            $Out0[31:0] <= scale($Ot0 + $Ot7);
            $Out3[31:0] <= scale($Ot3 + $Ot4);
            $Out4[31:0] <= scale($Ot3 - $Ot4);
            $Held[31:0] <= scale($Ot0 - $Ot7);
         ?$last
            $Out7[31:0] <= $Held;
         ?$inner
            $Out1[31:0] <= scale($Ot1 + $Os6);
            $Out2[31:0] <= scale($Ot2 + $Os5);
            $Out5[31:0] <= scale($Ot2 - $Os5);
            $Out6[31:0] <= scale($Ot1 - $Os6);
         // Output: rows come out seven cycles on, a result a cycle.
         $Pending[6:0] <= $reset || $_start ? 7'b0 : {$Pending[5:0], >>1$live};
         $out_valid = $Pending[6];
         $Ptr[5:0] <= $reset || $_start ? 6'b0 : $Ptr + $out_valid;
         $out_data[31:0] = $Ptr[2:0] == 0 ? $Out0 : $Ptr[2:0] == 1 ? $Out1 : $Ptr[2:0] == 2 ? $Out2 :
                           $Ptr[2:0] == 3 ? $Out3 : $Ptr[2:0] == 4 ? $Out4 : $Ptr[2:0] == 5 ? $Out5 :
                           $Ptr[2:0] == 6 ? $Out6 : $Out7;
         // END-CORE
// END-COMPONENT

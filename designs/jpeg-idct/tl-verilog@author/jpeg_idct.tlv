\m5_TLV_version 1d --clkEnable: tl-x.org
\SV
   // core_jpeg's 1-D IDCTs, jpeg_idct_x (rows) and jpeg_idct_y (columns) (../SPEC.md), structured as
   // ../systemverilog/jpeg_idct_xy.sv: one parameterized module, idct_1d, here in TL-Verilog, and two thin wrappers
   // giving it the host's names and ports, specializing it by value parameters (INPUT_WIDTH, OUT_SHIFT, TRANSPOSE).
   // Values are computed under when-conditions (the indexes that use them), so the schedule reads as which values
   // are computed at which indexes. (@author: the TL-Verilog author's version, outside the study's AI-written
   // implementations. --clkEnable: a when-condition enables the flip-flops after its assignments, so what it
   // doesn't need holds, as the other implementations' registers do.)

   // BEGIN-COMPONENT
   module idct_1d #(parameter int INPUT_WIDTH = 16, parameter int OUT_SHIFT = 11, parameter bit TRANSPOSE = 0) (
      input  logic clk_i, rst_i,
      input  logic img_start_i,               // Restarts the output index.
      input  logic inport_valid_i,
      input  logic signed [INPUT_WIDTH-1:0] inport_data_i [4],
      input  logic [2:0] inport_idx_i,        // Of the row's eight input cycles.
      output logic outport_valid_o,
      output logic [31:0] outport_data_o,
      output logic [5:0] outport_idx_o
   );
   wire clk = clk_i;  // (SandPiper's flip-flops use clk.)
   // BEGIN-CORE
   localparam [11:0] C1 = 4017, C2 = 3784, C3 = 3406, C4 = 2896, C5 = 2276, C6 = 1567, C7 = 799;  // cos(k pi/16) 4096
   function automatic logic [31:0] scale(logic signed [31:0] v); return v >>> OUT_SHIFT; endfunction
   function automatic logic [31:0] rsqrt2(logic signed [31:0] v); return v * 181 / 256; endfunction  // 1/sqrt(2)
   // END-CORE
\TLV
   // BEGIN-CORE
   // Each input cycle (|idct transaction): @0 loads the multipliers' operands, @1-2 multiply (the products
   // registered twice), @3 the butterflies, and the next transaction's @3 the results, by the transaction's index.
   |idct
      @0
         $reset = *rst_i;
         $valid = *inport_valid_i;
         $idx[2:0] = *inport_idx_i;
         $x0[31:0] = *inport_data_i[0];  // (Sign-extended.)
         $x1[31:0] = *inport_data_i[1];
         $x2[31:0] = *inport_data_i[2];
         $x3[31:0] = *inport_data_i[3];
         // The multipliers' operands, by index (Isum, state, as it carries from index 0 to 1 and 2 to 5: inputs 0 and
         // 2's sum, then difference, for multiplier 4).
         $load_i0 = $idx == 0 || $idx == 2;
         $load01 = $idx <= 5 && $idx != 2;  // 0, 1, 3, 4, 5
         $load23 = $idx == 1 || $idx == 3 || $idx == 4;
         $load4 = $idx == 1 || $idx == 5;
         ?$load_i0
            $Isum[31:0] <= $idx == 0 ? $x0 + $x2 : $x0 - $x2;
         ?$load01
            $op0[31:0] = $idx == 0 || $idx == 5 ? $x1 : $x0;
            $co0[11:0] = $idx == 0 ? C2 : $idx == 1 ? C1 : $idx == 5 ? C6 : C7;
            $op1[31:0] = $x3;
            $co1[11:0] = $idx == 0 ? C6 : $idx == 1 ? C7 : $idx == 5 ? C2 : C1;
         ?$load23
            $op2[31:0] = $x2;
            $co2[11:0] = $idx == 1 ? C5 : C3;
            $op3[31:0] = $x1;
            $co3[11:0] = $idx == 1 ? C3 : C5;
         ?$load4
            $op4[31:0] = $Isum;
      @1
         ?$load01
            $mul0[31:0] = $op0 * $co0;
            $mul1[31:0] = $op1 * $co1;
         ?$load23
            $mul2[31:0] = $op2 * $co2;
            $mul3[31:0] = $op3 * $co3;
         ?$load4
            $mul4[31:0] = $op4 * C4;
      @3
         // The butterflies, by index (registers reused: Ot0 holds s0, then t0, then s4; Ot3 holds s3, t3, then s2; Ot4
         // holds s1 last; Os5 and Os6 end scaled by 1/sqrt(2)).
         $at1 = $idx == 1;
         $at2 = $idx == 2;
         $at5 = $idx == 5;
         $at6 = $idx == 6;
         $load_t0 = $idx == 1 || $idx == 2 || $idx == 4;
         $load_t3 = $idx == 0 || $idx == 2 || $idx == 5;
         $load_t4 = $idx == 3 || $idx == 5;
         $load_s5 = $idx == 4 || $idx == 7;
         $load_s6 = $idx == 1 || $idx == 7;
         ?$at1
            $Os7[31:0] <= $mul0 + $mul1;
         ?$at2
            $Ot7[31:0] <= $Os6 + $Os7;
         ?$at5
            $Ot5[31:0] <= $Ot0 - $Os5;
            $Ot6[31:0] <= $Os7 - $Os6;
         ?$at6
            $Ot1[31:0] <= $Ot4 + $Ot3;
            $Ot2[31:0] <= $Ot4 - $Ot3;
            $Ot65[31:0] <= $Ot6 - $Ot5;
            $Ot56[31:0] <= $Ot5 + $Ot6;
         ?$load_t0
            $Ot0[31:0] <= $idx == 1 ? $mul4 : $idx == 2 ? $Ot0 + $Ot3 : $mul0 - $mul1;
         ?$load_t3
            $Ot3[31:0] <= $idx == 0 ? $mul0 + $mul1 : $idx == 2 ? $Ot0 - $Ot3 : $mul0 - $mul1;
         ?$load_t4
            $Ot4[31:0] <= $idx == 3 ? $mul0 - $mul1 + $mul2 - $mul3 : $mul4;
         ?$load_s5
            $Os5[31:0] <= $idx == 4 ? $mul2 - $mul3 : rsqrt2($Ot65);
         ?$load_s6
            $Os6[31:0] <= $idx == 1 ? $mul2 + $mul3 : rsqrt2($Ot56);
         // The results, from the butterflies as the previous transaction's index left them (result 7 held in Held
         // until the previous row's has been read), of rows not abandoned by a reset in flight.
         $live = $valid && ! ($reset || <<1$reset || <<2$reset || <<3$reset);
         $outer = >>1$live && >>1$idx == 3;
         $last = >>1$live && >>1$idx == 6;
         $inner = >>1$live && >>1$idx == 7;
         ?$outer
            $Res0[31:0] <= scale($Ot0 + $Ot7);
            $Held[31:0] <= scale($Ot0 - $Ot7);
            $Res3[31:0] <= scale($Ot3 + $Ot4);
            $Res4[31:0] <= scale($Ot3 - $Ot4);
         ?$last
            $Res7[31:0] <= $Held;
         ?$inner
            $Res1[31:0] <= scale($Ot1 + $Os6);
            $Res6[31:0] <= scale($Ot1 - $Os6);
            $Res2[31:0] <= scale($Ot2 + $Os5);
            $Res5[31:0] <= scale($Ot2 - $Os5);
         // Read-out: eight results per row, seven cycles after its results, in order; the index runs on across rows.
         $OutValid[6:0] <= *rst_i || *img_start_i ? 7'b0 : {$OutValid[5:0], >>1$live};
         $Ptr[5:0] <= *rst_i || *img_start_i ? 6'b0 : $Ptr + $OutValid[6];
         *outport_valid_o = $OutValid[6];
         *outport_data_o = $Ptr[2:0] == 0 ? $Res0 : $Ptr[2:0] == 1 ? $Res1 : $Ptr[2:0] == 2 ? $Res2 :
                           $Ptr[2:0] == 3 ? $Res3 : $Ptr[2:0] == 4 ? $Res4 : $Ptr[2:0] == 5 ? $Res5 :
                           $Ptr[2:0] == 6 ? $Res6 : $Res7;
         *outport_idx_o = TRANSPOSE ? {$Ptr[2:0], $Ptr[5:3]} : $Ptr;
   // END-CORE
\SV
   endmodule
   // END-COMPONENT

   // The host's two modules.
   module jpeg_idct_x (
      input  logic clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
      input  logic [15:0] inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i,
      input  logic [2:0] inport_idx_i,
      output logic outport_valid_o,
      output logic [31:0] outport_data_o,
      output logic [5:0] outport_idx_o
   );
      idct_1d #(.INPUT_WIDTH(16), .OUT_SHIFT(11), .TRANSPOSE(0)) u_idct (
         .inport_data_i('{inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i}), .*);
   endmodule

   module jpeg_idct_y (
      input  logic clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
      input  logic [31:0] inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i,
      input  logic [2:0] inport_idx_i,
      output logic outport_valid_o,
      output logic [31:0] outport_data_o,
      output logic [5:0] outport_idx_o
   );
      idct_1d #(.INPUT_WIDTH(32), .OUT_SHIFT(15), .TRANSPOSE(1)) u_idct (
         .inport_data_i('{inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i}), .*);
   endmodule

\m5_TLV_version 1d --clkGate: tl-x.org
\m5
   // The five-stage RV32I pipeline (../SPEC.md) in TL-Verilog, low-power (@low-power): the base code, unchanged,
   // compiled with --clkGate (line 1), so SandPiper clock-gates the staging flip-flops of each stage's when-conditioned
   // logic (?$valid) for bubbles and squashed instructions, and each register of the register file (?$wr) except
   // when written.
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
\TLV cpu($_reset, $_imem_data, $_dmem_rdata)
   // The pipeline, |cpu: instructions are fetched from $_imem_data (the word at @0$fetch_pc), and MEM (@3)
   // accesses data memory at $result, reading $_dmem_rdata, and writing $wdata's bytes $wstrb.
   // BEGIN-CORE
   |cpu
      @0  // IF
         $reset = $_reset;
         $fetch_pc[31:0] = >>1$reset ? 0 : >>1$next_pc;
         // Next, fetch sequentially, from a taken branch or jump's target (resolved in EX, two transactions back), or
         // again after a load-use stall (in ID).
         $next_pc[31:0] = >>2$redirect ? >>2$target :
                          >>1$stall ? $fetch_pc :
                                      $fetch_pc + 4;
         // ID holds a stalled or squashed instruction by passing it to the next transaction.
         $pc[31:0] = >>1$stall || >>2$redirect ? >>1$pc : $fetch_pc;
         $instr[31:0] = >>1$stall || >>2$redirect ? >>1$instr : $_imem_data;
         $fetched = ! $reset;
      @1  // ID
         // Squashed if a taken branch or jump was in EX when this was in IF or ID.
         $live = $fetched && ! >>1$redirect && ! >>2$redirect;
         $opcode[6:0] = $instr[6:0];
         $funct3[2:0] = $instr[14:12];
         $is_op = $opcode == 7'b0110011;
         $is_op_imm = $opcode == 7'b0010011;
         $is_load = $opcode == 7'b0000011;
         $is_store = $opcode == 7'b0100011;
         $is_branch = $opcode == 7'b1100011;
         $is_jal = $opcode == 7'b1101111;
         $is_jalr = $opcode == 7'b1100111;
         $is_lui = $opcode == 7'b0110111;
         $is_auipc = $opcode == 7'b0010111;
         // $rd is 0 if unused, so hazard checks need no separate write flag.
         $rd[4:0] = $is_op || $is_op_imm || $is_load || $is_jal || $is_jalr || $is_lui || $is_auipc ? $instr[11:7] : 5'b0;
         $alt = $instr[30] && ($is_op || $funct3 == 3'b101);  // SUB, SRA, SRAI
         $imm[31:0] = $is_store ? {{20{$instr[31]}}, $instr[31:25], $instr[11:7]} :
                      $is_branch ? {{19{$instr[31]}}, $instr[31], $instr[7], $instr[30:25], $instr[11:8], 1'b0} :
                      $is_lui || $is_auipc ? {$instr[31:12], 12'b0} :
                      $is_jal ? {{11{$instr[31]}}, $instr[31], $instr[19:12], $instr[20], $instr[30:21], 1'b0} :
                                {{20{$instr[31]}}, $instr[31:20]};
         // Source operands: rs1 and rs2, read from the register file (seeing this cycle's write, in WB).
         /src[2:1]
            $read = #src == 1 ? ! (|cpu$is_jal || |cpu$is_lui || |cpu$is_auipc || |cpu$opcode == 7'b0001111) :
                                |cpu$is_op || |cpu$is_store || |cpu$is_branch;
            $reg[4:0] = #src == 1 ? |cpu$instr[19:15] : |cpu$instr[24:20];
            // (The register file's state is the cycle before WB's write, so bypass that write here.)
            $reg_value[31:0] = $reg == 0 ? 32'b0 :
                               |cpu>>3$valid && |cpu>>3$rd == $reg ? |cpu>>3$wb_value :
                                                                    |cpu/xreg[$reg]>>3$Value;
         // Load-use hazard: stall a cycle for a load in EX.
         $stall = $live && >>1$valid && >>1$is_load && >>1$rd != 0 &&
                  (/src[1]$read && /src[1]$reg == >>1$rd || /src[2]$read && /src[2]$reg == >>1$rd);
         $valid = $live && ! $stall;
      @2  // EX
         ?$valid
            // Forward from MEM, else WB.
            /src[2:1]
               $value[31:0] = $reg != 0 && |cpu>>1$valid && |cpu>>1$rd == $reg ? |cpu>>1$result :
                              $reg != 0 && |cpu>>2$valid && |cpu>>2$rd == $reg ? |cpu>>2$wb_value :
                                                                                $reg_value;
            $src1[31:0] = /src[1]$value;
            $src2[31:0] = /src[2]$value;
            $op2[31:0] = $is_op ? $src2 : $imm;
            $sra[31:0] = \$signed($src1) >>> $op2[4:0];
            $alu[31:0] = $funct3 == 3'b000 ? ($alt ? $src1 - $op2 : $src1 + $op2) :
                         $funct3 == 3'b001 ? $src1 << $op2[4:0] :
                         $funct3 == 3'b010 ? {31'b0, \$signed($src1) < \$signed($op2)} :
                         $funct3 == 3'b011 ? {31'b0, $src1 < $op2} :
                         $funct3 == 3'b100 ? $src1 ^ $op2 :
                         $funct3 == 3'b101 ? ($alt ? $sra : $src1 >> $op2[4:0]) :
                         $funct3 == 3'b110 ? $src1 | $op2 :
                                             $src1 & $op2;
            $taken = $funct3 == 3'b000 ? $src1 == $src2 :
                     $funct3 == 3'b001 ? $src1 != $src2 :
                     $funct3 == 3'b100 ? \$signed($src1) < \$signed($src2) :
                     $funct3 == 3'b101 ? \$signed($src1) >= \$signed($src2) :
                     $funct3 == 3'b110 ? $src1 < $src2 :
                                         $src1 >= $src2;
            $target[31:0] = $is_jalr ? ($src1 + $imm) & ~32'b1 : $pc + $imm;
            // ALU result, link address, or load/store address.
            $result[31:0] = $is_load || $is_store ? $src1 + $imm :
                            $is_jal || $is_jalr ? $pc + 4 :
                            $is_lui ? $imm :
                            $is_auipc ? $pc + $imm :
                                        $alu;
         $redirect = $valid && ($is_jal || $is_jalr || $is_branch && $taken);
      @3  // MEM
         ?$valid
            $word[31:0] = $_dmem_rdata >> {$result[1:0], 3'b0};
            $wb_value[31:0] = ! $is_load ? $result :
                              $funct3 == 3'b000 ? {{24{$word[7]}}, $word[7:0]} :
                              $funct3 == 3'b001 ? {{16{$word[15]}}, $word[15:0]} :
                              $funct3 == 3'b100 ? {24'b0, $word[7:0]} :
                              $funct3 == 3'b101 ? {16'b0, $word[15:0]} :
                                                  $word;
         $wstrb[3:0] = ! ($valid && $is_store) ? 4'b0 :
                       $funct3[1:0] == 2'b00 ? 4'b0001 << $result[1:0] :
                       $funct3[1:0] == 2'b01 ? 4'b0011 << $result[1:0] :
                                               4'b1111;
         $wdata[31:0] = $funct3[1:0] == 2'b00 ? {4{$src2[7:0]}} :
                        $funct3[1:0] == 2'b01 ? {2{$src2[15:0]}} :
                                                $src2;
      @4  // WB
         // Each register is state written under a when-condition (so --clkGate clocks it only when written).
         /xreg[31:1]
            $wr = |cpu$valid && |cpu$rd == #xreg;
            ?$wr
               <<1$Value[31:0] = |cpu$wb_value;
   // END-CORE
// END-COMPONENT
\SV
   module riscv_dut (input logic clk, input logic reset,
                     output logic [31:0] imem_addr, input logic [31:0] imem_data,
                     output logic [31:0] dmem_addr, output logic [3:0] dmem_wstrb, output logic [31:0] dmem_wdata,
                     input logic [31:0] dmem_rdata);
\TLV
   m5+cpu(*reset, *imem_data, *dmem_rdata)
   |cpu
      @0
         *imem_addr = $fetch_pc;
      @3
         *dmem_addr = $result;
         *dmem_wstrb = $wstrb;
         *dmem_wdata = $wdata;
\SV
   endmodule

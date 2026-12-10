\m5_TLV_version 1d --clkAlways: tl-x.org
\m5
   // The five-stage RV32I/RV32E pipeline with Zba and Zbb (../SPEC.md) in TL-Verilog: one |cpu pipeline, with each
   // instruction a transaction flowing through @0 (IF) to @4 (WB); hazards are references to older transactions (>>N).
   // EX, MEM and WB work on their own scopes (/ex, /mem, /wb), whose instruction ($ANY) holds while the pipeline holds.
   // (--clkAlways: when-conditions don't gate clocks here; tl-verilog@low-power is this code with clock gating.)
   // BEGIN-COMPONENT
   use(m5-1.0)
\TLV cpu($_reset, $_imem_data, $_dmem_rdata, $_dmem_ready, #_nregs)
   // The pipeline, |cpu: instructions are fetched from $_imem_data (the word at @0$fetch_pc), and MEM (@3)
   // accesses data memory at /mem$result, reading $_dmem_rdata, and writing /mem$wdata's bytes /mem$wstrb; it
   // completes in a cycle with $_dmem_ready, and the whole pipeline holds ($hold) until it does. #_nregs is the
   // number of registers (NREGS): 32 (RV32I) if omitted, 16 for RV32E; register indices are $clog2 of it wide.
   m5_var(NRegs, m5_if_eq(['#_nregs'], [''], 32, #_nregs))
   m5_var(RegBits, \$clog2(m5_NRegs))
   // BEGIN-CORE
   |cpu
      @0  // IF
         $reset = $_reset;
         $fetch_pc[31:0] = >>1$reset ? 0 : >>1$next_pc;
         // Next, fetch sequentially, from a taken branch or jump's target (decided in EX, redirecting from MEM, three
         // transactions back), or again after a stall (in ID) or during a hold (in MEM).
         $next_pc[31:0] = /mem>>3$redirect ? /mem>>3$target :
                          >>1$stall || >>3$hold ? $fetch_pc :
                                                  $fetch_pc + 4;
         // ID holds a stalled, held or squashed instruction by passing it to the next transaction.
         $id_hold = >>1$stall || >>3$hold || /ex>>2$redirect || /mem>>3$redirect;
         $pc[31:0] = $id_hold ? >>1$pc : $fetch_pc;
         $instr[31:0] = $id_hold ? >>1$instr : $_imem_data;
         $fetched = ! $reset;
      @1  // ID
         // Squashed if a taken branch or jump was in MEM when this was in IF or ID, or will be when this is in EX.
         $live = $fetched && ! /ex>>1$redirect && ! /mem>>2$redirect && ! /mem>>3$redirect;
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
         $rd[m5_RegBits-1:0] = $is_op || $is_op_imm || $is_load || $is_jal || $is_jalr || $is_lui || $is_auipc ? $instr[7 +: m5_RegBits] : '0;
         $alt = $instr[30] && ($is_op || $funct3 == 3'b101);  // SUB, SRA, SRAI; ANDN, ORN, XNOR (~rs2)
         // The other Zba and Zbb instructions.
         $funct7[6:0] = $instr[31:25];
         $is_shadd = $is_op && $funct7 == 7'b0010000;  // SH1ADD, SH2ADD, SH3ADD (by $funct3)
         $is_minmax = $is_op && $funct7 == 7'b0000101;  // MIN, MINU, MAX, MAXU (by $funct3)
         $is_zexth = $is_op && $funct7 == 7'b0000100;
         $is_rotate = ($is_op || $is_op_imm && $funct3 == 3'b101) && $funct7 == 7'b0110000;  // ROL, ROR, RORI
         $is_unary = $is_op_imm && $funct3 == 3'b001 && $funct7 == 7'b0110000;  // CLZ, CTZ, CPOP, SEXT.B, SEXT.H (by rs2)
         $is_orcb = $is_op_imm && $funct3 == 3'b101 && $instr[31:20] == 12'h287;
         $is_rev8 = $is_op_imm && $funct3 == 3'b101 && $instr[31:20] == 12'h698;
         $imm[31:0] = $is_store ? {{20{$instr[31]}}, $instr[31:25], $instr[11:7]} :
                      $is_branch ? {{19{$instr[31]}}, $instr[31], $instr[7], $instr[30:25], $instr[11:8], 1'b0} :
                      $is_lui || $is_auipc ? {$instr[31:12], 12'b0} :
                      $is_jal ? {{11{$instr[31]}}, $instr[31], $instr[19:12], $instr[20], $instr[30:21], 1'b0} :
                                {{20{$instr[31]}}, $instr[31:20]};
         // Source operands: rs1 and rs2, read from the register file (seeing this cycle's write, in WB).
         /src[2:1]
            $read = #src == 1 ? ! (|cpu$is_jal || |cpu$is_lui || |cpu$is_auipc || |cpu$opcode == 7'b0001111) :
                                |cpu$is_op || |cpu$is_store || |cpu$is_branch;
            $reg[m5_RegBits-1:0] = #src == 1 ? |cpu$instr[15 +: m5_RegBits] : |cpu$instr[20 +: m5_RegBits];
            // (The register file's state is the cycle before WB's write, so bypass that write here.)
            $reg_value[31:0] = $reg == 0 ? 32'b0 :
                               |cpu/wb>>3$valid && |cpu/wb>>3$rd == $reg ? |cpu/wb>>3$wb_value :
                                                                             |cpu/xreg[$reg]>>3$Value;
         // Stall a cycle for a dependency on the instruction in EX (whose result isn't forwarded from MEM).
         $stall = $live && /ex>>1$valid && /ex>>1$rd != 0 &&
                  (/src[1]$read && /src[1]$reg == /ex>>1$rd || /src[2]$read && /src[2]$reg == /ex>>1$rd);
         $valid = $live && ! $stall;
         // EX's next instruction: this one, unless the pipeline holds.
         /ex
            $ANY = |cpu>>2$hold ? >>1$ANY : |cpu$ANY;
            /src[2:1]
               $ANY = |cpu>>2$hold ? >>1$ANY : |cpu/src$ANY;
      @2  // EX
         /ex
            ?$valid
               // Forward from WB.
               /src[2:1]
                  $value[31:0] = $reg != 0 && |cpu/wb>>2$valid && |cpu/wb>>2$rd == $reg ? |cpu/wb>>2$wb_value :
                                                                                         $reg_value;
               $src1[31:0] = /src[1]$value;
               $src2[31:0] = /src[2]$value;
               $op2[31:0] = $is_op ? $src2 : $imm;
               $sra[31:0] = \$signed($src1) >>> $op2[4:0];
               $op2_inv[31:0] = $alt ? ~$op2 : $op2;  // (For XOR/XNOR, OR/ORN, AND/ANDN.)
               $less = $funct3[0] ? $src1 < $src2 : \$signed($src1) < \$signed($src2);  // (For MIN[U], MAX[U].)
               // ROR, RORI, and ROL as a rotate right by -shamt.
               $ror_by[4:0] = $funct3 == 3'b001 ? - $op2[4:0] : $op2[4:0];
               $ror_x2[63:0] = {$src1, $src1} >> $ror_by;
               // CPOP, else CTZ as the count of the ones below the lowest one (for CLZ, of $src1 reversed).
               $src1_rev[31:0] = {<<{$src1}};
               $ctz_of[31:0] = $instr[20] ? $src1 : $src1_rev;
               $count[5:0] = \$countones($instr[21] ? $src1 : ~$ctz_of & ($ctz_of - 1));
               $alu[31:0] = $is_shadd ? ($src1 << $funct3[2:1]) + $src2 :
                            $is_minmax ? ($less ^ $funct3[1] ? $src1 : $src2) :
                            $is_zexth ? {16'b0, $src1[15:0]} :
                            $is_rotate ? $ror_x2[31:0] :
                            $is_unary ? ($instr[22] ? ($instr[20] ? {{16{$src1[15]}}, $src1[15:0]} : {{24{$src1[7]}}, $src1[7:0]}) :
                                                      {26'b0, $count}) :
                            $is_orcb ? {{8{| $src1[31:24]}}, {8{| $src1[23:16]}}, {8{| $src1[15:8]}}, {8{| $src1[7:0]}}} :
                            $is_rev8 ? {$src1[7:0], $src1[15:8], $src1[23:16], $src1[31:24]} :
                            $funct3 == 3'b000 ? ($alt ? $src1 - $op2 : $src1 + $op2) :
                            $funct3 == 3'b001 ? $src1 << $op2[4:0] :
                            $funct3 == 3'b010 ? {31'b0, \$signed($src1) < \$signed($op2)} :
                            $funct3 == 3'b011 ? {31'b0, $src1 < $op2} :
                            $funct3 == 3'b100 ? $src1 ^ $op2_inv :
                            $funct3 == 3'b101 ? ($alt ? $sra : $src1 >> $op2[4:0]) :
                            $funct3 == 3'b110 ? $src1 | $op2_inv :
                                                $src1 & $op2_inv;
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
            // Decided here; fetch is redirected (to $target) from MEM, from the flip-flops these are staged into.
            $redirect = $valid && ($is_jal || $is_jalr || $is_branch && $taken);
         // MEM's next instruction: EX's, unless the pipeline holds.
         /mem
            $ANY = |cpu>>1$hold ? >>1$ANY : |cpu/ex$ANY;
      @3  // MEM
         /mem
            // (SandPiper sizes $ANY's signals by their ranged uses, so a signal also used whole has a whole range.)
            ?$valid
               $word[31:0] = $_dmem_rdata >> {$result[1:0], 3'b0};
               $wb_value[31:0] = ! $is_load ? $result[31:0] :
                                 $funct3[2:0] == 3'b000 ? {{24{$word[7]}}, $word[7:0]} :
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
                                                   $src2[31:0];
         // Hold the pipeline while a load or store waits for memory (except in reset, which empties the pipeline).
         $hold = /mem$valid && (/mem$is_load || /mem$is_store) && ! $_dmem_ready && ! $_reset;
         // WB's next instruction: MEM's, unless the pipeline holds (repeating WB's write).
         /wb
            $ANY = |cpu$hold ? >>1$ANY : |cpu/mem$ANY;
      @4  // WB
         // Each register is state written under a when-condition (so --clkGate clocks it only when written).
         /xreg[m5_calc(m5_NRegs-1):1]
            $wr = |cpu/wb$valid && |cpu/wb$rd == #xreg;
            ?$wr
               <<1$Value[31:0] = |cpu/wb$wb_value;
   // END-CORE
// END-COMPONENT
\SV
   module riscv_dut (input logic clk, input logic reset,
                     output logic [31:0] imem_addr, input logic [31:0] imem_data,
                     output logic [31:0] dmem_addr, output logic [3:0] dmem_wstrb, output logic [31:0] dmem_wdata,
                     input logic [31:0] dmem_rdata, input logic dmem_ready);
\TLV
   m5+cpu(*reset, *imem_data, *dmem_rdata, *dmem_ready, 16)  // RV32E
   |cpu
      @0
         *imem_addr = $fetch_pc;
      @3
         *dmem_addr = /mem$result;
         *dmem_wstrb = /mem$wstrb;
         *dmem_wdata = /mem$wdata;
\SV
   endmodule

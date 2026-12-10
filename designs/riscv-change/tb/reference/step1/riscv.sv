// The riscv-change design's reference (../../../SPEC.md), step 1: the riscv design's SystemVerilog core
// (../../../../riscv/systemverilog/riscv.sv) with the register count a parameter, delivered as RV32E.
// BEGIN-COMPONENT
module riscv_core #(
   parameter int NREGS = 32  // 32: RV32I; 16: RV32E (instructions naming x16-x31 then have unspecified behavior).
) (
   input  logic        clk, reset,
   output logic [31:0] imem_addr,
   input  logic [31:0] imem_data,
   output logic [31:0] dmem_addr,
   output logic [3:0]  dmem_wstrb,
   output logic [31:0] dmem_wdata,
   input  logic [31:0] dmem_rdata
);
   // BEGIN-CORE
   localparam int RW = $clog2(NREGS);  // Register index width.
   typedef enum logic [6:0] {
      OP = 7'b0110011, OP_IMM = 7'b0010011, LOAD = 7'b0000011, STORE = 7'b0100011, BRANCH = 7'b1100011,
      JAL = 7'b1101111, JALR = 7'b1100111, LUI = 7'b0110111, AUIPC = 7'b0010111
   } opcode_t;

   // Pipeline registers, named for the stage they feed.
   typedef struct packed {
      logic valid;
      logic [31:0] pc, instr;
   } id_t;
   typedef struct packed {
      logic valid;
      logic [31:0] pc, imm, rs1_val, rs2_val;
      logic [RW-1:0] rd, rs1, rs2;
      logic [2:0] funct3;
      logic alt;  // SUB/SRA (instr[30]).
      logic reg_write, use_imm, load, store, branch, jal, jalr, lui, auipc;
   } ex_t;
   typedef struct packed {
      logic valid, reg_write, load, store;
      logic [RW-1:0] rd;
      logic [2:0] funct3;
      logic [31:0] result, store_data;  // result: the ALU result, link address or load/store address.
   } mem_t;
   typedef struct packed {
      logic valid, reg_write;
      logic [RW-1:0] rd;
      logic [31:0] result;
   } wb_t;

   logic [31:0] pc;
   id_t id;
   ex_t ex;
   mem_t mem;
   wb_t wb;
   logic [31:0] regs [1:NREGS-1];

   // IF
   assign imem_addr = pc;

   // ID
   ex_t dec;
   logic [6:0] opcode;
   logic reads_rs1, reads_rs2, stall;
   function automatic logic [31:0] read_reg(logic [RW-1:0] r);
      return r == 0 ? 0 : wb.valid && wb.reg_write && wb.rd == r ? wb.result : regs[r];
   endfunction
   always_comb begin
      logic [31:0] i;
      i = id.instr;
      opcode = i[6:0];
      dec = '0;
      dec.valid = id.valid;
      dec.pc = id.pc;
      dec.rd = i[7 +: RW];
      dec.rs1 = i[15 +: RW];
      dec.rs2 = i[20 +: RW];
      dec.funct3 = i[14:12];
      dec.alt = i[30] && (opcode == OP || i[14:12] == 3'b101);
      dec.load = opcode == LOAD;
      dec.store = opcode == STORE;
      dec.branch = opcode == BRANCH;
      dec.jal = opcode == JAL;
      dec.jalr = opcode == JALR;
      dec.lui = opcode == LUI;
      dec.auipc = opcode == AUIPC;
      dec.use_imm = opcode != OP;
      dec.reg_write = opcode inside {OP, OP_IMM, LOAD, JAL, JALR, LUI, AUIPC};
      unique case (opcode)
         STORE: dec.imm = {{20{i[31]}}, i[31:25], i[11:7]};
         BRANCH: dec.imm = {{19{i[31]}}, i[31], i[7], i[30:25], i[11:8], 1'b0};
         LUI, AUIPC: dec.imm = {i[31:12], 12'b0};
         JAL: dec.imm = {{11{i[31]}}, i[31], i[19:12], i[20], i[30:21], 1'b0};
         default: dec.imm = {{20{i[31]}}, i[31:20]};
      endcase
      reads_rs1 = opcode inside {OP, OP_IMM, LOAD, STORE, BRANCH, JALR};
      reads_rs2 = opcode inside {OP, STORE, BRANCH};
      dec.rs1_val = read_reg(dec.rs1);
      dec.rs2_val = read_reg(dec.rs2);
      // Load-use hazard.
      stall = id.valid && ex.valid && ex.load && ex.rd != 0 &&
              (reads_rs1 && dec.rs1 == ex.rd || reads_rs2 && dec.rs2 == ex.rd);
   end

   // EX
   logic [31:0] a, b, op_b, alu, target;
   logic taken, redirect;
   function automatic logic [31:0] forward(logic [RW-1:0] r, logic [31:0] val);
      if (r != 0 && mem.valid && mem.reg_write && mem.rd == r) return mem.result;
      if (r != 0 && wb.valid && wb.reg_write && wb.rd == r) return wb.result;
      return val;
   endfunction
   always_comb begin
      a = forward(ex.rs1, ex.rs1_val);
      b = forward(ex.rs2, ex.rs2_val);
      op_b = ex.use_imm ? ex.imm : b;
      unique case (ex.funct3)
         3'b000: alu = ex.alt ? a - op_b : a + op_b;
         3'b001: alu = a << op_b[4:0];
         3'b010: alu = 32'($signed(a) < $signed(op_b));
         3'b011: alu = 32'(a < op_b);
         3'b100: alu = a ^ op_b;
         3'b101: alu = ex.alt ? 32'($signed(a) >>> op_b[4:0]) : a >> op_b[4:0];  // (Cast: an unsigned
                                                                           // operand would make >>> logical.)
         3'b110: alu = a | op_b;
         3'b111: alu = a & op_b;
      endcase
      unique case (ex.funct3)
         3'b000: taken = a == b;
         3'b001: taken = a != b;
         3'b100: taken = $signed(a) < $signed(b);
         3'b101: taken = $signed(a) >= $signed(b);
         3'b110: taken = a < b;
         default: taken = a >= b;
      endcase
      redirect = ex.valid && (ex.jal || ex.jalr || ex.branch && taken);
      target = ex.jalr ? (a + ex.imm) & ~32'b1 : ex.pc + ex.imm;
   end

   // MEM
   logic [31:0] load_data;
   always_comb begin
      logic [31:0] word;
      word = dmem_rdata >> (8 * mem.result[1:0]);
      unique case (mem.funct3)
         3'b000: load_data = {{24{word[7]}}, word[7:0]};
         3'b001: load_data = {{16{word[15]}}, word[15:0]};
         3'b100: load_data = {24'b0, word[7:0]};
         3'b101: load_data = {16'b0, word[15:0]};
         default: load_data = word;
      endcase
   end
   assign dmem_addr = mem.result;
   assign dmem_wdata = mem.funct3[1:0] == 0 ? {4{mem.store_data[7:0]}} :
                       mem.funct3[1:0] == 1 ? {2{mem.store_data[15:0]}} : mem.store_data;
   assign dmem_wstrb = !(mem.valid && mem.store) ? 4'b0 :
                       mem.funct3[1:0] == 0 ? 4'b0001 << mem.result[1:0] :
                       mem.funct3[1:0] == 1 ? 4'b0011 << mem.result[1:0] : 4'b1111;

   always_ff @(posedge clk) begin
      // IF -> ID
      pc <= redirect ? target : stall ? pc : pc + 4;
      if (redirect) id.valid <= 0;
      else if (!stall) id <= '{valid: 1, pc: pc, instr: imem_data};
      // ID -> EX
      ex <= dec;
      if (redirect || stall) ex.valid <= 0;
      // EX -> MEM
      mem <= '{valid: ex.valid, reg_write: ex.reg_write, load: ex.load, store: ex.store, rd: ex.rd,
               funct3: ex.funct3, store_data: b,
               result: ex.load || ex.store ? a + ex.imm : ex.jal || ex.jalr ? ex.pc + 4 : ex.lui ? ex.imm :
                       ex.auipc ? ex.pc + ex.imm : alu};
      // MEM -> WB
      wb <= '{valid: mem.valid, reg_write: mem.reg_write, rd: mem.rd, result: mem.load ? load_data : mem.result};
      // WB
      if (wb.valid && wb.reg_write && wb.rd != 0) regs[wb.rd] <= wb.result;
      // Reset only the control state (overriding the above), so data registers need no reset logic.
      if (reset) begin
         pc <= 0;
         id.valid <= 0;
         ex.valid <= 0;
         mem.valid <= 0;
         wb.valid <= 0;
      end
   end
   // END-CORE
endmodule
// END-COMPONENT

// The delivered core: RV32E.
module riscv_dut (
   input  logic        clk, reset,
   output logic [31:0] imem_addr,
   input  logic [31:0] imem_data,
   output logic [31:0] dmem_addr,
   output logic [3:0]  dmem_wstrb,
   output logic [31:0] dmem_wdata,
   input  logic [31:0] dmem_rdata
);
   riscv_core #(.NREGS(16)) core (.*);
endmodule

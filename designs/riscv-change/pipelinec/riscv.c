// The five-stage RV32I pipeline (../SPEC.md), with NREGS registers (RV32E's 16 here), in PipelineC. A CPU is a
// feedback loop, which PipelineC's automatic pipelining doesn't apply to, so it's written clock by clock: function
// riscv's body is one cycle, its static locals are the registers (pipeline registers are structs named for the stage
// they feed) and other locals are wires. Decode, ALU, branch and load logic are pure functions, each its own entity.
// Function riscv is called each cycle by the module riscv_dut, a MAIN whose ports are DECL_INPUT/DECL_OUTPUT globals,
// its clock named by CLK_MHZ (PipelineC otherwise names it for its rate, clk_100p0); pipelinec.args names the top
// entity.
#define NREGS 16  // riscv_dut is RV32E.
// BEGIN-COMPONENT
#include "uintN_t.h"
#include "intN_t.h"

// BEGIN-CORE
#define OP     0b0110011
#define OP_IMM 0b0010011
#define LOAD   0b0000011
#define STORE  0b0100011
#define BRANCH 0b1100011
#define JAL    0b1101111
#define JALR   0b1100111
#define LUI    0b0110111
#define AUIPC  0b0010111

// NREGS, the number of registers, is a compile-time parameter (RV32I's 32 unless defined before this point). Register
// indices are reg_t, CLOG2(NREGS) bits: PipelineC's types are named for their widths, which the preprocessor can't
// compute, so the width is chosen here (by #define: PipelineC takes a typedef of an integer type as a distinct type).
#ifndef NREGS
#define NREGS 32
#endif
#if NREGS > 16
#define reg_t uint5_t
#elif NREGS > 8
#define reg_t uint4_t
#else
#define reg_t uint3_t
#endif

typedef struct fetched_t {
  uint1_t valid;
  uint32_t pc;
  uint32_t instr;
} fetched_t;

typedef struct decoded_t {
  uint1_t valid;
  uint32_t pc;
  uint32_t imm;
  reg_t rd;
  reg_t rs1;
  reg_t rs2;
  uint32_t rs1_val;
  uint32_t rs2_val;
  uint3_t funct3;
  uint7_t funct7;  // instr[31:25] where it selects an ALU operation (register-register and shifts), else 0.
  uint1_t reads_rs1;
  uint1_t reads_rs2;
  uint1_t reg_write;
  uint1_t use_imm;
  uint1_t is_load;
  uint1_t is_store;
  uint1_t is_branch;
  uint1_t is_jal;
  uint1_t is_jalr;
  uint1_t is_lui;
  uint1_t is_auipc;
} decoded_t;

typedef struct mem_t {
  uint1_t valid;
  uint1_t reg_write;
  uint1_t is_load;
  uint1_t is_store;
  reg_t rd;
  uint3_t funct3;
  uint32_t result;  // The ALU result, link address or load/store address.
  uint32_t store_data;
  uint1_t taken;  // A taken branch, JAL or JALR: redirects fetch to target, from MEM.
  uint32_t target;
} mem_t;

typedef struct wb_t {
  uint1_t valid;
  uint1_t reg_write;
  reg_t rd;
  uint32_t result;
} wb_t;

decoded_t decode(fetched_t f) {
  uint32_t i = f.instr;
  uint7_t opcode = i(6, 0);
  decoded_t d;
  d.valid = f.valid;
  d.pc = f.pc;
  d.rd = i(11, 7);  // (Register indices truncated to reg_t.)
  d.rs1 = i(19, 15);
  d.rs2 = i(24, 20);
  d.funct3 = i(14, 12);
  d.funct7 = (opcode == OP) | (d.funct3 == 0b001) | (d.funct3 == 0b101) ? i(31, 25) : 0;
  d.is_load = opcode == LOAD;
  d.is_store = opcode == STORE;
  d.is_branch = opcode == BRANCH;
  d.is_jal = opcode == JAL;
  d.is_jalr = opcode == JALR;
  d.is_lui = opcode == LUI;
  d.is_auipc = opcode == AUIPC;
  d.use_imm = opcode != OP;
  d.reads_rs2 = (opcode == OP) | d.is_store | d.is_branch;
  d.reads_rs1 = d.reads_rs2 | (opcode == OP_IMM) | d.is_load | d.is_jalr;
  d.reg_write = (opcode == OP) | (opcode == OP_IMM) | d.is_load | d.is_jal | d.is_jalr | d.is_lui | d.is_auipc;
  int12_t imm_s = uint7_uint5(i(31, 25), i(11, 7));
  int13_t imm_b = uint12_uint1(uint2_uint10(uint1_uint1(i(31), i(7)), uint6_uint4(i(30, 25), i(11, 8))), 0);
  int21_t imm_j = uint20_uint1(uint9_uint11(uint1_uint8(i(31), i(19, 12)), uint1_uint10(i(20), i(30, 21))), 0);
  int12_t imm_i = i(31, 20);
  if (d.is_store) {
    d.imm = imm_s;  // (Sign-extended, as in C.)
  } else if (d.is_branch) {
    d.imm = imm_b;
  } else if (d.is_lui | d.is_auipc) {
    d.imm = uint20_uint12(i(31, 12), 0);
  } else if (d.is_jal) {
    d.imm = imm_j;
  } else {
    d.imm = imm_i;
  }
  return d;
}

// Zbb's counts (loops unroll).
uint6_t clz(uint32_t x) {
  uint6_t n = 32;
  for (uint32_t i = 0; i < 32; i += 1) {
    uint1_t bit = x >> i;
    if (bit) {
      n = 31 - i;
    }
  }
  return n;
}

uint6_t ctz(uint32_t x) {
  uint6_t n = 32;
  for (uint32_t i = 0; i < 32; i += 1) {
    uint1_t bit = x >> (31 - i);
    if (bit) {
      n = 31 - i;
    }
  }
  return n;
}

uint6_t cpop(uint32_t x) {
  uint6_t n = 0;
  for (uint32_t i = 0; i < 32; i += 1) {
    uint1_t bit = x >> i;
    n += bit;
  }
  return n;
}

// RV32I's, Zba's and Zbb's register-register and immediate operations (b is rs2's value or the immediate). The unary
// ones (OP-IMM, funct3 001, funct7 0110000) are selected by the rs2 field, b's low bits.
uint32_t alu(uint3_t funct3, uint7_t funct7, uint1_t use_imm, uint32_t a, uint32_t b) {
  uint5_t shamt = b(4, 0);
  uint1_t alt = funct7(5);  // SUB, SRA, ANDN, ORN, XNOR (of the funct7s left for funct3's decode).
  uint32_t nb = alt ? ~b : b;
  uint64_t aa = uint32_uint32(a, a);  // rol is aa << shamt's upper half, ror aa >> shamt's lower.
  uint64_t aa_l = aa << shamt;
  uint32_t r;
  if (funct7 == 0b0010000) {  // sh1add, sh2add, sh3add
    r = (a << funct3(2, 1)) + b;
  } else if (funct7 == 0b0000101) {  // min, minu, max, maxu
    uint1_t lt = funct3(0) ? a < b : (int32_t)a < (int32_t)b;
    r = lt ^ funct3(1) ? a : b;
  } else if ((funct7 == 0b0110000) & use_imm & (funct3 == 0b001)) {  // clz, ctz, cpop, sext.b, sext.h
    if (shamt == 0) {
      r = clz(a);
    } else if (shamt == 1) {
      r = ctz(a);
    } else if (shamt == 2) {
      r = cpop(a);
    } else if (shamt == 4) {
      r = (int8_t)a(7, 0);  // sext.b
    } else {
      r = (int16_t)a(15, 0);  // sext.h
    }
  } else if (funct7 == 0b0110000) {  // rol, ror, rori
    r = funct3(2) ? (uint32_t)(aa >> shamt) : aa_l(63, 32);
  } else if (funct7 == 0b0000100) {  // zext.h
    r = a(15, 0);
  } else if (funct7 == 0b0010100) {  // orc.b
    r = 0;
    for (uint32_t i = 0; i < 32; i += 8) {
      uint8_t byte = a >> i;
      if (byte != 0) {
        r |= 0xFF << i;
      }
    }
  } else if (funct7 == 0b0110100) {  // rev8
    r = uint16_uint16(uint8_uint8(a(7, 0), a(15, 8)), uint8_uint8(a(23, 16), a(31, 24)));
  } else if (funct3 == 0b000) {
    r = alt ? a - b : a + b;
  } else if (funct3 == 0b001) {
    r = a << shamt;
  } else if (funct3 == 0b010) {
    r = (int32_t)a < (int32_t)b;
  } else if (funct3 == 0b011) {
    r = a < b;
  } else if (funct3 == 0b100) {
    r = a ^ nb;
  } else if (funct3 == 0b101) {
    r = alt ? (uint32_t)((int32_t)a >> shamt) : a >> shamt;
  } else if (funct3 == 0b110) {
    r = a | nb;
  } else {
    r = a & nb;
  }
  return r;
}

uint1_t branch_taken(uint3_t funct3, uint32_t a, uint32_t b) {
  uint1_t t;
  if (funct3(2, 1) == 0b00) {
    t = a == b;
  } else if (funct3(2, 1) == 0b10) {
    t = (int32_t)a < (int32_t)b;
  } else {
    t = a < b;
  }
  return t ^ funct3(0);  // BNE, BGE, BGEU invert BEQ, BLT, BLTU.
}

uint32_t load_extend(uint3_t funct3, uint2_t offset, uint32_t rdata) {
  uint32_t word = rdata >> (offset * 8);
  uint32_t r;
  if (funct3 == 0b000) {
    r = (int8_t)word(7, 0);
  } else if (funct3 == 0b001) {
    r = (int16_t)word(15, 0);
  } else if (funct3 == 0b100) {
    r = word(7, 0);
  } else if (funct3 == 0b101) {
    r = word(15, 0);
  } else {
    r = word;
  }
  return r;
}

// The operand for register r in EX: forwarded from WB, else read in ID (none from MEM: see the stall).
uint32_t forward(reg_t r, uint32_t id_val, wb_t wb) {
  uint32_t v = id_val;
  if ((r != 0) & wb.valid & wb.reg_write & (wb.rd == r)) {
    v = wb.result;
  }
  return v;
}
// END-CORE

typedef struct riscv_out_t {
  uint32_t imem_addr;
  uint32_t dmem_addr;
  uint4_t dmem_wstrb;
  uint32_t dmem_wdata;
} riscv_out_t;

riscv_out_t riscv(uint1_t reset, uint32_t imem_data, uint32_t dmem_rdata, uint1_t dmem_ready) {
  riscv_out_t o;
  // BEGIN-CORE
  static uint32_t pc;
  static fetched_t id;
  static decoded_t ex;
  static mem_t mem;
  static wb_t wb;
  static uint32_t regs[NREGS];

  // MEM; a taken control transfer here redirects fetch, squashing the instructions in IF, ID and EX.
  uint32_t addr = mem.result;
  uint32_t data = mem.store_data;
  uint2_t offset = addr(1, 0);
  uint2_t size = mem.funct3;  // (Truncated: funct3[1:0].)
  wb_t to_wb = {.valid = mem.valid, .reg_write = mem.reg_write, .rd = mem.rd,
                .result = mem.is_load ? load_extend(mem.funct3, offset, dmem_rdata) : addr};
  uint1_t redirect = mem.valid & mem.taken;
  uint32_t target = mem.target;
  uint1_t dmem_wait = mem.valid & (mem.is_load | mem.is_store) & !dmem_ready;  // Holds the whole pipeline.
  // END-CORE
  o.imem_addr = pc;  // IF
  o.dmem_addr = mem.result;
  // BEGIN-CORE
  o.dmem_wdata = size == 0 ? uint8_4(data(7, 0)) : size == 1 ? uint16_2(data(15, 0)) : data;
  uint4_t lanes = size == 0 ? 0b0001 : size == 1 ? 0b0011 : 0b1111;
  o.dmem_wstrb = (mem.valid & mem.is_store) ? (uint4_t)(lanes << offset) : 0;

  // EX
  uint32_t a = forward(ex.rs1, ex.rs1_val, wb);
  uint32_t b = forward(ex.rs2, ex.rs2_val, wb);
  uint1_t taken = ex.is_jal | ex.is_jalr | (ex.is_branch & branch_taken(ex.funct3, a, b));
  mem_t to_mem = {.valid = ex.valid, .reg_write = ex.reg_write, .is_load = ex.is_load, .is_store = ex.is_store,
                  .rd = ex.rd, .funct3 = ex.funct3, .store_data = b, .taken = taken, .target = mem.target};
  if (taken) {  // (Else target holds.)
    to_mem.target = ex.is_jalr ? (a + ex.imm) & 0xFFFFFFFE : ex.pc + ex.imm;
  }
  if (ex.is_load | ex.is_store) {
    to_mem.result = a + ex.imm;
  } else if (ex.is_jal | ex.is_jalr) {
    to_mem.result = ex.pc + 4;
  } else if (ex.is_lui) {
    to_mem.result = ex.imm;
  } else if (ex.is_auipc) {
    to_mem.result = ex.pc + ex.imm;
  } else {
    to_mem.result = alu(ex.funct3, ex.funct7, ex.use_imm, a, ex.use_imm ? ex.imm : b);
  }

  // ID
  decoded_t dec = decode(id);
  // Register reads: x0 is 0, and WB's write passes through (regs is written below, after the reads).
  uint1_t wb_write = wb.valid & wb.reg_write & (wb.rd != 0);
  dec.rs1_val = dec.rs1 == 0 ? 0 : wb_write & (wb.rd == dec.rs1) ? wb.result : regs[dec.rs1];
  dec.rs2_val = dec.rs2 == 0 ? 0 : wb_write & (wb.rd == dec.rs2) ? wb.result : regs[dec.rs2];
  // Stall on any dependency on the instruction in EX (no MEM-to-EX forwarding).
  uint1_t stall = id.valid & ex.valid & ex.reg_write & (ex.rd != 0) &
                  ((dec.reads_rs1 & (dec.rs1 == ex.rd)) | (dec.reads_rs2 & (dec.rs2 == ex.rd)));

  // WB, and clock the pipeline registers (unless waiting for dmem: WB's write then repeats).
  if (wb_write) {
    regs[wb.rd] = wb.result;
  }
  regs[0] = 0;  // (Never written, but synthesis can't tell; as a constant, it has no flops.)
  if (!dmem_wait) {
    wb = to_wb;
    mem = to_mem;
    mem.valid = to_mem.valid & !redirect;
    ex = dec;
    ex.valid = dec.valid & !stall & !redirect;
    if (redirect) {
      id.valid = 0;
    } else if (!stall) {
      fetched_t fetched = {.valid = 1, .pc = pc, .instr = imem_data};
      id = fetched;
    }
    pc = redirect ? target : stall ? pc : pc + 4;
  }
  if (reset) {
    pc = 0;
    id.valid = 0;
    ex.valid = 0;
    mem.valid = 0;
    wb.valid = 0;
  }
  // END-CORE
  return o;
}
// END-COMPONENT

#include "compiler.h"

DECL_INPUT(uint1_t, clk)
CLK_MHZ(clk, 100.0)
DECL_INPUT(uint1_t, reset)
DECL_OUTPUT(uint32_t, imem_addr)
DECL_INPUT(uint32_t, imem_data)
DECL_OUTPUT(uint32_t, dmem_addr)
DECL_OUTPUT(uint4_t, dmem_wstrb)
DECL_OUTPUT(uint32_t, dmem_wdata)
DECL_INPUT(uint32_t, dmem_rdata)
DECL_INPUT(uint1_t, dmem_ready)

#pragma MAIN_MHZ riscv_dut 100.0
void riscv_dut() {
  riscv_out_t o = riscv(reset, imem_data, dmem_rdata, dmem_ready);
  imem_addr = o.imem_addr;
  dmem_addr = o.dmem_addr;
  dmem_wstrb = o.dmem_wstrb;
  dmem_wdata = o.dmem_wdata;
}

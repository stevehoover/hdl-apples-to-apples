// The five-stage RV32I pipeline (../SPEC.md) in Bluespec SystemVerilog: a rule per stage. Stages pass instructions
// forward through pipeline registers (a valid bit and an unreset payload), and signals backward (WB's register write
// for write-through and forwarding, EX's redirect, ID's stall) through wires, so bsc schedules the stages in reverse
// order (WB, MEM, EX, ID, IF): each stage reads the register it consumes before the stage before writes it.
package Riscv;

import Clocks::*;
// BEGIN-COMPONENT
import RegFile::*;

// BEGIN-CORE
typedef Bit#(32) Word;
typedef Bit#(5) RIdx;

typedef enum {
   Op = 7'b0110011, OpImm = 7'b0010011, Load = 7'b0000011, Store = 7'b0100011, Branch = 7'b1100011,
   Jal = 7'b1101111, Jalr = 7'b1100111, Lui = 7'b0110111, Auipc = 7'b0010111, MiscMem = 7'b0001111  // FENCE: no-op.
} Opcode deriving (Bits, Eq);

typedef struct {Bit#(7) funct7; RIdx rs2; RIdx rs1; Bit#(3) funct3; RIdx rd; Opcode opcode;} Instr deriving (Bits);

// Pipeline registers' contents, named for the stage they feed.
typedef struct {Word pc; Word instr;} ToId deriving (Bits);
typedef struct {
   Opcode op;
   Word pc;
   Word imm;
   Bit#(3) funct3;
   Bool alt;  // SUB/SRA (instr[30]).
   Maybe#(RIdx) src1;  // The registers read and written (Invalid if none, or for x0 as destination).
   Maybe#(RIdx) src2;
   Maybe#(RIdx) dst;
   Word val1;  // src1 and src2 as read in ID.
   Word val2;
} ToEx deriving (Bits);
typedef struct {
   Opcode op;
   Bit#(3) funct3;
   Maybe#(RIdx) dst;
   Word result;  // The ALU result, link address or load/store address.
   Word storeData;
} ToMem deriving (Bits);
typedef struct {RIdx rd; Word value;} RegWrite deriving (Bits);  // To WB.

function ToEx decode(ToId f);
   Instr i = unpack(f.instr);
   Word b = f.instr;
   Bool readsRs1 = case (i.opcode) Op, OpImm, Load, Store, Branch, Jalr: True; default: False; endcase;
   Bool readsRs2 = case (i.opcode) Op, Store, Branch: True; default: False; endcase;
   Bool writes = case (i.opcode) Store, Branch, MiscMem: False; default: i.rd != 0; endcase;
   return ToEx {
      op: i.opcode,
      pc: f.pc,
      imm: case (i.opcode)
              Store: signExtend({b[31:25], b[11:7]});
              Branch: signExtend({b[31], b[7], b[30:25], b[11:8], 1'b0});
              Lui, Auipc: {b[31:12], 12'b0};
              Jal: signExtend({b[31], b[19:12], b[20], b[30:21], 1'b0});
              default: signExtend(b[31:20]);
           endcase,
      funct3: i.funct3,
      alt: b[30] == 1 && (i.opcode == Op || i.funct3 == 3'b101),
      src1: readsRs1 ? tagged Valid i.rs1 : tagged Invalid,
      src2: readsRs2 ? tagged Valid i.rs2 : tagged Invalid,
      dst: writes ? tagged Valid i.rd : tagged Invalid,
      val1: ?,
      val2: ?};
endfunction

function Word alu(Bit#(3) funct3, Bool alt, Word a, Word b);
   Bit#(5) shamt = b[4:0];
   return case (funct3)
      3'b000: alt ? a - b : a + b;
      3'b001: a << shamt;
      3'b010: zeroExtend(pack(signedLT(a, b)));
      3'b011: zeroExtend(pack(a < b));
      3'b100: a ^ b;
      3'b101: alt ? signedShiftRight(a, shamt) : a >> shamt;
      3'b110: a | b;
      default: a & b;
   endcase;
endfunction

function Bool taken(Bit#(3) funct3, Word a, Word b) = case (funct3)
   3'b000: a == b;
   3'b001: a != b;
   3'b100: signedLT(a, b);
   3'b101: signedGE(a, b);
   3'b110: a < b;
   default: a >= b;
endcase;

function Word loadValue(Bit#(3) funct3, Word addr, Word data);
   Word w = data >> {addr[1:0], 3'b0};
   return case (funct3)
      3'b000: signExtend(w[7:0]);
      3'b001: signExtend(w[15:0]);
      3'b100: zeroExtend(w[7:0]);
      3'b101: zeroExtend(w[15:0]);
      default: w;
   endcase;
endfunction
// END-CORE

// Combinational instruction and data memories: each address is answered in the same cycle.
interface Riscv;
   (* always_ready *) method Word imemAddr;
   (* always_ready, always_enabled *) method Action imemData(Word data);
   (* always_ready *) method Word dmemAddr;
   (* always_ready *) method Bit#(4) dmemWstrb;
   (* always_ready *) method Word dmemWdata;
   (* always_ready, always_enabled *) method Action dmemRdata(Word data);
endinterface

(* synthesize *)
module mkRiscv(Riscv);
   // BEGIN-CORE
   Reg#(Word) pc <- mkReg(0);
   Reg#(Bool) idValid <- mkReg(False);
   Reg#(ToId) id <- mkRegU;
   Reg#(Bool) exValid <- mkReg(False);
   Reg#(ToEx) ex <- mkRegU;
   Reg#(Bool) memValid <- mkReg(False);
   Reg#(ToMem) mem <- mkRegU;
   Reg#(Bool) wbValid <- mkReg(False);
   Reg#(RegWrite) wb <- mkRegU;
   RegFile#(RIdx, Word) rf <- mkRegFileWCF(1, 31);  // x1-x31. (WCF: sub and upd are conflict-free.)
   Wire#(Word) imem <- mkBypassWire;
   Wire#(Word) dmem <- mkBypassWire;
   RWire#(RegWrite) wbWrite <- mkRWire;  // WB's register write, for write-through (ID) and forwarding (EX).
   RWire#(Word) redirect <- mkRWire;  // To the target of a taken control transfer in EX.
   PulseWire stall <- mkPulseWire;  // The load-use stall.

   function Word readReg(RIdx r);
      if (r == 0) return 0;
      else if (wbWrite.wget matches tagged Valid .w &&& w.rd == r) return w.value;
      else return rf.sub(r);
   endfunction

   // An EX operand (if src is Invalid, it's unused).
   function Word forward(Maybe#(RIdx) src, Word v);
      if (memValid && mem.dst == src) return mem.result;
      else if (wbWrite.wget matches tagged Valid .w &&& tagged Valid w.rd == src) return w.value;
      else return v;
   endfunction

   rule doWriteBack (wbValid);
      rf.upd(wb.rd, wb.value);
      wbWrite.wset(wb);
   endrule

   rule doMemory;
      wbValid <= memValid && isValid(mem.dst);
      wb <= RegWrite {rd: validValue(mem.dst),
                      value: mem.op == Load ? loadValue(mem.funct3, mem.result, dmem) : mem.result};
   endrule

   rule doExecute;
      Word a = forward(ex.src1, ex.val1);
      Word b = forward(ex.src2, ex.val2);
      Word result = case (ex.op)
         Load, Store: a + ex.imm;
         Jal, Jalr: ex.pc + 4;
         Lui: ex.imm;
         Auipc: ex.pc + ex.imm;
         default: alu(ex.funct3, ex.alt, a, ex.op == Op ? b : ex.imm);
      endcase;
      if (exValid && (ex.op == Jal || ex.op == Jalr || ex.op == Branch && taken(ex.funct3, a, b)))
         redirect.wset(ex.op == Jalr ? (a + ex.imm) & ~1 : ex.pc + ex.imm);
      memValid <= exValid;
      mem <= ToMem {op: ex.op, funct3: ex.funct3, dst: ex.dst, result: result, storeData: b};
   endrule

   rule doDecode;
      Instr i = unpack(id.instr);
      ToEx d = decode(id);
      d.val1 = readReg(i.rs1);
      d.val2 = readReg(i.rs2);
      Bool hazard = idValid && exValid && ex.op == Load && isValid(ex.dst) && (ex.dst == d.src1 || ex.dst == d.src2);
      if (hazard) stall.send;
      exValid <= idValid && !hazard && !isValid(redirect.wget);
      ex <= d;
   endrule

   rule doFetch (!stall);  // On a stall, pc and id hold.
      if (redirect.wget matches tagged Valid .target) begin
         pc <= target;
         idValid <= False;
      end else begin
         pc <= pc + 4;
         idValid <= True;
         id <= ToId {pc: pc, instr: imem};
      end
   endrule

   method Bit#(4) dmemWstrb;
      if (memValid && mem.op == Store)
         return (case (mem.funct3[1:0]) 0: 4'b0001; 1: 4'b0011; default: 4'b1111; endcase) << mem.result[1:0];
      else return 0;
   endmethod
   method Word dmemWdata;
      Bit#(8) b = mem.storeData[7:0];
      Bit#(16) h = mem.storeData[15:0];
      return case (mem.funct3[1:0]) 0: {b, b, b, b}; 1: {h, h}; default: mem.storeData; endcase;
   endmethod
   // END-CORE
   method Word imemAddr = pc;
   method Action imemData(Word data);
      imem <= data;
   endmethod
   method Word dmemAddr = mem.result;
   method Action dmemRdata(Word data);
      dmem <= data;
   endmethod
endmodule
// END-COMPONENT

// The spec's ports, as always-enabled methods.
interface RiscvDut;
   method Word imem_addr;
   (* prefix = "" *) method Action imem(Word imem_data);
   method Word dmem_addr;
   method Bit#(4) dmem_wstrb;
   method Word dmem_wdata;
   (* prefix = "" *) method Action dmem(Word dmem_rdata);
endinterface

// reset is active high, and BSV's resets active low (unless the Verilog defines BSV_POSITIVE_RESET): invert it.
(* synthesize, always_ready, always_enabled, default_clock_osc = "clk", default_reset = "reset" *)
module riscv_dut(RiscvDut);
   Reset reset <- exposeCurrentReset;
   Reset rst <- mkResetInverter(reset);
   Riscv cpu <- mkRiscv(reset_by rst);
   method imem_addr = cpu.imemAddr;
   method Action imem(Word imem_data) = cpu.imemData(imem_data);
   method dmem_addr = cpu.dmemAddr;
   method dmem_wstrb = cpu.dmemWstrb;
   method dmem_wdata = cpu.dmemWdata;
   method Action dmem(Word dmem_rdata) = cpu.dmemRdata(dmem_rdata);
endmodule

endpackage

// The five-stage RV32I pipeline (../SPEC.md) in DSLX (XLS): one proc whose state is the PC, the pipeline registers
// and the register file, with request/response channels to the instruction and data memories. Each stage is a pure
// function from its pipeline register (and the forwarding sources) to the next one. codegen.flags schedules the proc
// as one stage without I/O flops: each activation is one cycle and the memories are read combinationally.
//
// That's not XLS's own pipelining: the pinned microarchitecture's feedback (PC redirect from EX, forwarding from MEM
// and WB, the load-use stall) is cycle-level control that XLS's scheduler doesn't synthesize. Scheduled into
// stages, an ISA-level proc (one instruction per activation) runs an instruction every few cycles
// (`--worst_case_throughput`), since its state (PC, registers) is read and written in different stages (see
// toolchains/xls/README.md).
// BEGIN-COMPONENT
#![feature(explicit_state_access)]

// BEGIN-CORE
enum Opcode : u7 {
    LOAD = 0b0000011,
    MISC_MEM = 0b0001111,  // FENCE
    OP_IMM = 0b0010011,
    AUIPC = 0b0010111,
    STORE = 0b0100011,
    OP = 0b0110011,
    LUI = 0b0110111,
    BRANCH = 0b1100011,
    JALR = 0b1100111,
    JAL = 0b1101111,
}

enum AluOp : u3 { ADD = 0, SLL = 1, SLT = 2, SLTU = 3, XOR = 4, SR = 5, OR = 6, AND = 7 }

enum BranchOp : u3 { BEQ = 0, BNE = 1, BLT = 4, BGE = 5, BLTU = 6, BGEU = 7 }

// Pipeline registers, named for the stage they feed. A register index is 0 if the instruction doesn't use it.
struct Fetched { valid: bool, pc: u32, instr: u32 }

struct Decoded {
    valid: bool,
    pc: u32,
    op: Opcode,
    funct3: u3,
    alt: bool,  // SUB/SRA (instr[30])
    rd: u5,
    rs1: u5,
    rs2: u5,
    imm: u32,
    rs1_val: u32,
    rs2_val: u32,
}

struct Executed {
    valid: bool,
    op: Opcode,
    funct3: u3,
    rd: u5,
    result: u32,  // The ALU result, link address or load/store address.
    store_data: u32,
}

struct Retired { valid: bool, rd: u5, result: u32 }

// END-CORE
// A data memory access: the bytes of `wdata` selected by `wstrb` are written at the end of the cycle; the response
// is the aligned word containing `addr`.
struct DmemReq { addr: u32, wstrb: u4, wdata: u32 }

// BEGIN-CORE
// x0 reads as 0; WB's write is seen (write-through).
fn read_reg(regs: u32[32], wb: Retired, r: u5) -> u32 {
    if r == u5:0 { u32:0 } else if wb.valid && wb.rd == r { wb.result } else { regs[r] }
}

fn decode(f: Fetched, regs: u32[32], wb: Retired) -> Decoded {
    let i = f.instr;
    let op = i[0:7] as Opcode;
    let funct3 = i[12:15];
    let imm = match op {
        Opcode::STORE => signex(i[25:32] ++ i[7:12], u32:0),
        Opcode::BRANCH => signex(i[31:32] ++ i[7:8] ++ i[25:31] ++ i[8:12] ++ u1:0, u32:0),
        Opcode::LUI | Opcode::AUIPC => i[12:32] ++ u12:0,
        Opcode::JAL => signex(i[31:32] ++ i[12:20] ++ i[20:21] ++ i[21:31] ++ u1:0, u32:0),
        _ => signex(i[20:32], u32:0),
    };
    let (writes_rd, reads_rs1, reads_rs2) = match op {
        Opcode::OP => (true, true, true),
        Opcode::OP_IMM | Opcode::LOAD | Opcode::JALR => (true, true, false),
        Opcode::STORE | Opcode::BRANCH => (false, true, true),
        Opcode::LUI | Opcode::AUIPC | Opcode::JAL => (true, false, false),
        _ => (false, false, false),
    };
    Decoded {
        valid: f.valid,
        pc: f.pc,
        op,
        funct3,
        alt: i[30:31] && (op == Opcode::OP || funct3 == AluOp::SR as u3),
        rd: if writes_rd { i[7:12] } else { u5:0 },
        rs1: if reads_rs1 { i[15:20] } else { u5:0 },
        rs2: if reads_rs2 { i[20:25] } else { u5:0 },
        imm,
        rs1_val: read_reg(regs, wb, i[15:20]),
        rs2_val: read_reg(regs, wb, i[20:25]),
    }
}

// The value of register `r` in EX, from the youngest older instruction that writes it.
fn forward(r: u5, val: u32, mem: Executed, wb: Retired) -> u32 {
    if r == u5:0 {
        val
    } else if mem.valid && r == mem.rd {
        mem.result
    } else if wb.valid && r == wb.rd {
        wb.result
    } else {
        val
    }
}

fn alu(op: AluOp, alt: bool, a: u32, b: u32) -> u32 {
    let shamt = b[0:5];
    match op {
        AluOp::ADD => if alt { a - b } else { a + b },
        AluOp::SLL => a << shamt,
        AluOp::SLT => ((a as s32) < (b as s32)) as u32,
        AluOp::SLTU => (a < b) as u32,
        AluOp::XOR => a ^ b,
        AluOp::SR => if alt { ((a as s32) >> shamt) as u32 } else { a >> shamt },
        AluOp::OR => a | b,
        AluOp::AND => a & b,
    }
}

fn taken(op: BranchOp, a: u32, b: u32) -> bool {
    match op {
        BranchOp::BEQ => a == b,
        BranchOp::BNE => a != b,
        BranchOp::BLT => (a as s32) < (b as s32),
        BranchOp::BGE => (a as s32) >= (b as s32),
        BranchOp::BLTU => a < b,
        _ => a >= b,
    }
}

// EX: the instruction's result, and the fetch redirect (if any) of a taken branch or jump.
fn execute(ex: Decoded, mem: Executed, wb: Retired) -> (Executed, bool, u32) {
    let a = forward(ex.rs1, ex.rs1_val, mem, wb);
    let b = forward(ex.rs2, ex.rs2_val, mem, wb);
    let result = match ex.op {
        Opcode::LUI => ex.imm,
        Opcode::AUIPC => ex.pc + ex.imm,
        Opcode::JAL | Opcode::JALR => ex.pc + u32:4,
        Opcode::LOAD | Opcode::STORE => a + ex.imm,
        Opcode::OP => alu(ex.funct3 as AluOp, ex.alt, a, b),
        _ => alu(ex.funct3 as AluOp, ex.alt, a, ex.imm),
    };
    let (redirect, target) = match ex.op {
        Opcode::JAL => (true, ex.pc + ex.imm),
        Opcode::JALR => (true, (a + ex.imm) & !u32:1),
        Opcode::BRANCH => (taken(ex.funct3 as BranchOp, a, b), ex.pc + ex.imm),
        _ => (false, ex.pc + ex.imm),
    };
    (Executed { valid: ex.valid, op: ex.op, funct3: ex.funct3, rd: ex.rd, result, store_data: b },
     ex.valid && redirect, target)
}

// MEM: the store request (funct3[1:0] being the size: byte, half or word), then the load's result.
fn store(m: Executed) -> DmemReq {
    let lane = m.result[0:2];
    let (wstrb, wdata) = match m.funct3[0:2] {
        u2:0 => (u4:0b0001 << lane, m.store_data[0:8] ++ m.store_data[0:8] ++ m.store_data[0:8] ++ m.store_data[0:8]),
        u2:1 => (u4:0b0011 << lane, m.store_data[0:16] ++ m.store_data[0:16]),
        _ => (u4:0b1111, m.store_data),
    };
    DmemReq { addr: m.result, wstrb: if m.valid && m.op == Opcode::STORE { wstrb } else { u4:0 }, wdata }
}

fn load(m: Executed, rdata: u32) -> Retired {
    let word = rdata >> (m.result[0:2] ++ u3:0);
    let data = match m.funct3 {
        u3:0b000 => signex(word[0:8], u32:0),
        u3:0b001 => signex(word[0:16], u32:0),
        u3:0b100 => word[0:8] as u32,
        u3:0b101 => word[0:16] as u32,
        _ => word,
    };
    Retired { valid: m.valid, rd: m.rd, result: if m.op == Opcode::LOAD { data } else { m.result } }
}

// END-CORE
pub proc riscv {
    imem_addr: chan<u32> out,
    imem_data: chan<u32> in,
    dmem_req: chan<DmemReq> out,
    dmem_rdata: chan<u32> in,
    // BEGIN-CORE
    pc: u32,
    id: Fetched,
    ex: Decoded,
    mem: Executed,
    wb: Retired,
    regs: u32[32],
    // END-CORE
}

impl riscv {
    fn new(imem_addr: chan<u32> out, imem_data: chan<u32> in, dmem_req: chan<DmemReq> out,
           dmem_rdata: chan<u32> in) -> Self {
        // BEGIN-CORE
        Self {
            imem_addr,
            imem_data,
            dmem_req,
            dmem_rdata,
            pc: u32:0,
            id: zero!<Fetched>(),
            ex: Decoded { valid: false, pc: u32:0, op: Opcode::OP_IMM, funct3: u3:0, alt: false, rd: u5:0, rs1: u5:0,
                          rs2: u5:0, imm: u32:0, rs1_val: u32:0, rs2_val: u32:0 },
            mem: Executed { valid: false, op: Opcode::OP_IMM, funct3: u3:0, rd: u5:0, result: u32:0,
                            store_data: u32:0 },
            wb: zero!<Retired>(),
            regs: zero!<u32[32]>(),
        }
        // END-CORE
    }

    // BEGIN-CORE
    fn next(self) {
        let (pc, id, ex, mem, wb, regs) =
            (read(self.pc), read(self.id), read(self.ex), read(self.mem), read(self.wb), read(self.regs));
        // IF. (Each memory's request and response are unordered (no token between them): ordering a receive after
        // a send puts it in a later cycle.)
        send(join(), self.imem_addr, pc);
        let (_, instr) = recv(join(), self.imem_data);
        // ID, holding with a bubble into EX if EX's load writes a register it reads.
        let decoded = decode(id, regs, wb);
        let stall = id.valid && ex.valid && ex.op == Opcode::LOAD && ex.rd != u5:0 &&
                    (decoded.rs1 == ex.rd || decoded.rs2 == ex.rd);
        // EX, squashing the two younger instructions on a redirect.
        let (executed, redirect, target) = execute(ex, mem, wb);
        // MEM
        send(join(), self.dmem_req, store(mem));
        let (_, rdata) = recv(join(), self.dmem_rdata);

        write(self.pc, if redirect { target } else if stall { pc } else { pc + u32:4 });
        write(self.id, if redirect { Fetched { valid: false, ..id } } else if stall { id }
                       else { Fetched { valid: true, pc, instr } });
        write(self.ex, Decoded { valid: decoded.valid && !redirect && !stall, ..decoded });
        write(self.mem, executed);
        write(self.wb, load(mem, rdata));
        // WB
        if wb.valid && wb.rd != u5:0 { write(self.regs, update(regs, wb.rd, wb.result)) } else { () };
    }
    // END-CORE
}
// END-COMPONENT

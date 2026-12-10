// The five-stage RISC-V pipeline (../SPEC.md: RV32I or RV32E, with Zba and Zbb) in DSLX (XLS): one proc whose state
// is the PC, the pipeline registers and the register file of NREGS registers (a parametric: 32 for RV32I, the
// default; the top `riscv` delivers RV32E's 16), with request/response channels to the instruction and data
// memories. Each stage is a pure function from its pipeline register (and the result forwarded from WB) to the next
// one. codegen.flags schedules the proc as one stage without I/O flops: each activation is one cycle and the memories
// are read combinationally.
//
// That's not XLS's own pipelining: the pinned microarchitecture's feedback (PC redirect from MEM, forwarding from WB,
// the stall on a dependency on EX) is cycle-level control that XLS's scheduler doesn't synthesize. Scheduled into
// stages, an ISA-level proc (one instruction per activation) runs an instruction every few cycles
// (`--worst_case_throughput`), since its state (PC, registers) is read and written in different stages (see
// toolchains/xls/README.md).
// BEGIN-COMPONENT
#![feature(explicit_state_access)]

import std;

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

// RV32I's register-register and immediate operations (numbered by their funct3), then SUB, SRA and Zba/Zbb's.
enum AluOp : u5 {
    ADD = 0, SLL = 1, SLT = 2, SLTU = 3, XOR = 4, SRL = 5, OR = 6, AND = 7,
    SUB = 8, SRA = 9, SH1ADD = 10, SH2ADD = 11, SH3ADD = 12, ANDN = 13, ORN = 14, XNOR = 15,
    CLZ = 16, CTZ = 17, CPOP = 18, MAX = 19, MAXU = 20, MIN = 21, MINU = 22, SEXT_B = 23,
    SEXT_H = 24, ZEXT_H = 25, ROL = 26, ROR = 27, ORC_B = 28, REV8 = 29,
}

enum BranchOp : u3 { BEQ = 0, BNE = 1, BLT = 4, BGE = 5, BLTU = 6, BGEU = 7 }

// Pipeline registers, named for the stage they feed. A register index (RW = clog2(NREGS) bits) is 0 if the
// instruction doesn't use it.
struct Fetched { valid: bool, pc: u32, instr: u32 }

struct Decoded<RW: u32> {
    valid: bool,
    pc: u32,
    op: Opcode,
    funct3: u3,
    alu: AluOp,  // For OP and OP_IMM.
    rd: uN[RW],
    rs1: uN[RW],
    rs2: uN[RW],
    imm: u32,
    rs1_val: u32,
    rs2_val: u32,
}

struct Executed<RW: u32> {
    valid: bool,
    op: Opcode,
    funct3: u3,
    rd: uN[RW],
    result: u32,  // The ALU result, link address or load/store address.
    store_data: u32,
    redirect: bool,  // A taken branch or jump, redirecting fetch to `target` from MEM.
    target: u32,
}

struct Retired<RW: u32> { valid: bool, rd: uN[RW], result: u32 }

// END-CORE
// A data memory access: the bytes of `wdata` selected by `wstrb` are written at the end of the cycle in which the
// memory responds (`dmem_rdata` valid: dmem_ready); the response is the aligned word containing `addr`.
struct DmemReq { addr: u32, wstrb: u4, wdata: u32 }

// BEGIN-CORE
// x0 reads as 0; WB's write is seen (write-through).
fn read_reg<NREGS: u32, RW: u32>(regs: u32[NREGS], wb: Retired<RW>, r: uN[RW]) -> u32 {
    if r == uN[RW]:0 { u32:0 } else if wb.valid && wb.rd == r { wb.result } else { regs[r] }
}

// The ALU operation of an OP (`reg`) or OP_IMM instruction, from its funct7 (an immediate's high bits), funct3 and
// rs2 field (the unary operations').
fn alu_op(reg: bool, funct7: u7, funct3: u3, rs2: u5) -> AluOp {
    match (reg, funct7, funct3) {
        (true, u7:0b0100000, u3:0b000) => AluOp::SUB,
        (true, u7:0b0100000, u3:0b100) => AluOp::XNOR,
        (true, u7:0b0100000, u3:0b110) => AluOp::ORN,
        (true, u7:0b0100000, u3:0b111) => AluOp::ANDN,
        (true, u7:0b0010000, u3:0b010) => AluOp::SH1ADD,
        (true, u7:0b0010000, u3:0b100) => AluOp::SH2ADD,
        (true, u7:0b0010000, u3:0b110) => AluOp::SH3ADD,
        (true, u7:0b0000101, u3:0b100) => AluOp::MIN,
        (true, u7:0b0000101, u3:0b101) => AluOp::MINU,
        (true, u7:0b0000101, u3:0b110) => AluOp::MAX,
        (true, u7:0b0000101, u3:0b111) => AluOp::MAXU,
        (true, u7:0b0000100, u3:0b100) => AluOp::ZEXT_H,
        (true, u7:0b0110000, u3:0b001) => AluOp::ROL,
        (false, u7:0b0110000, u3:0b001) => match rs2 {
            u5:0 => AluOp::CLZ,
            u5:1 => AluOp::CTZ,
            u5:2 => AluOp::CPOP,
            u5:4 => AluOp::SEXT_B,
            _ => AluOp::SEXT_H,
        },
        (_, u7:0b0100000, u3:0b101) => AluOp::SRA,
        (_, u7:0b0110000, u3:0b101) => AluOp::ROR,
        (false, u7:0b0010100, u3:0b101) => AluOp::ORC_B,
        (false, u7:0b0110100, u3:0b101) => AluOp::REV8,
        _ => funct3 as u5 as AluOp,
    }
}

fn decode<NREGS: u32, RW: u32>(f: Fetched, regs: u32[NREGS], wb: Retired<RW>) -> Decoded<RW> {
    let i = f.instr;
    let op = i[0:7] as Opcode;
    let funct3 = i[12:15];
    let (rd, rs1, rs2) = (i[7:12] as uN[RW], i[15:20] as uN[RW], i[20:25] as uN[RW]);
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
        alu: alu_op(op == Opcode::OP, i[25:32], funct3, i[20:25]),
        rd: if writes_rd { rd } else { uN[RW]:0 },
        rs1: if reads_rs1 { rs1 } else { uN[RW]:0 },
        rs2: if reads_rs2 { rs2 } else { uN[RW]:0 },
        imm,
        rs1_val: read_reg(regs, wb, rs1),
        rs2_val: read_reg(regs, wb, rs2),
    }
}

// The value of register `r` in EX: WB's result if it writes it (the stall leaves MEM none that EX reads).
fn forward<RW: u32>(r: uN[RW], val: u32, wb: Retired<RW>) -> u32 {
    if r == uN[RW]:0 {
        val
    } else if wb.valid && r == wb.rd {
        wb.result
    } else {
        val
    }
}

fn orc_byte(b: u8) -> u8 { if b == u8:0 { u8:0 } else { u8:0xff } }

fn alu(op: AluOp, a: u32, b: u32) -> u32 {
    let shamt = b[0:5];
    match op {
        AluOp::ADD => a + b,
        AluOp::SUB => a - b,
        AluOp::SLL => a << shamt,
        AluOp::SLT => ((a as s32) < (b as s32)) as u32,
        AluOp::SLTU => (a < b) as u32,
        AluOp::XOR => a ^ b,
        AluOp::SRL => a >> shamt,
        AluOp::SRA => ((a as s32) >> shamt) as u32,
        AluOp::OR => a | b,
        AluOp::AND => a & b,
        AluOp::SH1ADD => (a << 1) + b,
        AluOp::SH2ADD => (a << 2) + b,
        AluOp::SH3ADD => (a << 3) + b,
        AluOp::ANDN => a & !b,
        AluOp::ORN => a | !b,
        AluOp::XNOR => !(a ^ b),
        AluOp::CLZ => clz(a),
        AluOp::CTZ => ctz(a),
        AluOp::CPOP => std::popcount(a),
        AluOp::MAX => std::max(a as s32, b as s32) as u32,
        AluOp::MAXU => std::max(a, b),
        AluOp::MIN => std::min(a as s32, b as s32) as u32,
        AluOp::MINU => std::min(a, b),
        AluOp::SEXT_B => signex(a[0:8], u32:0),
        AluOp::SEXT_H => signex(a[0:16], u32:0),
        AluOp::ZEXT_H => a[0:16] as u32,
        AluOp::ROL => std::rotl(a, shamt as u32),
        AluOp::ROR => std::rotr(a, shamt as u32),
        AluOp::ORC_B => map(a as u8[4], orc_byte) as u32,
        AluOp::REV8 => a[0:8] ++ a[8:16] ++ a[16:24] ++ a[24:32],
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

// EX: the instruction's result, and whether and where a taken branch or jump redirects fetch.
fn execute<RW: u32>(ex: Decoded<RW>, wb: Retired<RW>) -> Executed<RW> {
    let a = forward(ex.rs1, ex.rs1_val, wb);
    let b = forward(ex.rs2, ex.rs2_val, wb);
    let result = match ex.op {
        Opcode::LUI => ex.imm,
        Opcode::AUIPC => ex.pc + ex.imm,
        Opcode::JAL | Opcode::JALR => ex.pc + u32:4,
        Opcode::LOAD | Opcode::STORE => a + ex.imm,
        Opcode::OP => alu(ex.alu, a, b),
        _ => alu(ex.alu, a, ex.imm),
    };
    let (redirect, target) = match ex.op {
        Opcode::JAL => (true, ex.pc + ex.imm),
        Opcode::JALR => (true, (a + ex.imm) & !u32:1),
        Opcode::BRANCH => (taken(ex.funct3 as BranchOp, a, b), ex.pc + ex.imm),
        _ => (false, ex.pc + ex.imm),
    };
    Executed { valid: ex.valid, op: ex.op, funct3: ex.funct3, rd: ex.rd, result, store_data: b, redirect, target }
}

// MEM: the store request (funct3[1:0] being the size: byte, half or word), then the load's result.
fn store<RW: u32>(m: Executed<RW>) -> DmemReq {
    let lane = m.result[0:2];
    let (wstrb, wdata) = match m.funct3[0:2] {
        u2:0 => (u4:0b0001 << lane, m.store_data[0:8] ++ m.store_data[0:8] ++ m.store_data[0:8] ++ m.store_data[0:8]),
        u2:1 => (u4:0b0011 << lane, m.store_data[0:16] ++ m.store_data[0:16]),
        _ => (u4:0b1111, m.store_data),
    };
    DmemReq { addr: m.result, wstrb: if m.valid && m.op == Opcode::STORE { wstrb } else { u4:0 }, wdata }
}

fn load<RW: u32>(m: Executed<RW>, rdata: u32) -> Retired<RW> {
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
proc Riscv<NREGS: u32 = {u32:32}, RW: u32 = {std::clog2(NREGS)}> {
    imem_addr: chan<u32> out,
    imem_data: chan<u32> in,
    dmem_req: chan<DmemReq> out,
    dmem_rdata: chan<u32> in,
    // BEGIN-CORE
    pc: u32,
    id: Fetched,
    ex: Decoded<RW>,
    mem: Executed<RW>,
    wb: Retired<RW>,
    regs: u32[NREGS],
    // END-CORE
}

impl Riscv<NREGS, RW> {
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
            ex: Decoded<RW> {
                valid: false, pc: u32:0, op: Opcode::OP_IMM, funct3: u3:0, alu: AluOp::ADD, rd: uN[RW]:0, rs1: uN[RW]:0,
                rs2: uN[RW]:0, imm: u32:0, rs1_val: u32:0, rs2_val: u32:0 },
            mem: Executed<RW> { valid: false, op: Opcode::OP_IMM, funct3: u3:0, rd: uN[RW]:0, result: u32:0,
                                store_data: u32:0, redirect: false, target: u32:0 },
            wb: zero!<Retired<RW>>(),
            regs: zero!<u32[NREGS]>(),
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
        // ID, holding with a bubble into EX if EX writes a register it reads.
        let decoded = decode(id, regs, wb);
        let stall = id.valid && ex.valid && ex.rd != uN[RW]:0 &&
                    (decoded.rs1 == ex.rd || decoded.rs2 == ex.rd);
        // EX
        let executed = execute(ex, wb);
        // MEM, redirecting fetch and squashing the three younger instructions on a taken branch or jump.
        let redirect = mem.valid && mem.redirect;
        // A load or store waits for the memory's response: until it's valid, the activation (the whole pipeline)
        // can't complete, and no state is written.
        send(join(), self.dmem_req, store(mem));
        let access = mem.valid && (mem.op == Opcode::LOAD || mem.op == Opcode::STORE);
        let (_, rdata) = recv_if(join(), self.dmem_rdata, access, u32:0);

        write(self.pc, if redirect { mem.target } else if stall { pc } else { pc + u32:4 });
        write(self.id, if redirect { Fetched { valid: false, ..id } } else if stall { id }
                       else { Fetched { valid: true, pc, instr } });
        write(self.ex, Decoded { valid: decoded.valid && !redirect && !stall, ..decoded });
        write(self.mem, Executed { valid: executed.valid && !redirect, ..executed });
        write(self.wb, load(mem, rdata));
        // WB
        if wb.valid && wb.rd != uN[RW]:0 { write(self.regs, update(regs, wb.rd, wb.result)) } else { () };
    }
    // END-CORE
}

// The top: RV32E (codegen needs a concrete top).
pub proc riscv {}

impl riscv {
    fn new(imem_addr: chan<u32> out, imem_data: chan<u32> in, dmem_req: chan<DmemReq> out,
           dmem_rdata: chan<u32> in) -> Self {
        Riscv<u32:16>::new(imem_addr, imem_data, dmem_req, dmem_rdata).spawn();
        Self {}
    }

    fn next(self) {}
}
// END-COMPONENT

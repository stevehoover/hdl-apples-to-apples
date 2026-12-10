// The five-stage RV32I pipeline (../SPEC.md) in Kanagawa. The pipeline registers and the register file are class
// members, and a method, tick, computes one cycle combinationally, the caller calling it every cycle, and the memories
// are callbacks. As for the ring (toolchains/kanagawa/README.md), the spec's
// cycle-level pipeline is RTL in Kanagawa syntax: the compiler's own pipelining schedules a thread's operations
// into stages and handles the flow between them, but it doesn't synthesize forwarding, stalls or speculative fetch
// across threads, and a loop issuing an instruction per cycle can't call the memory callbacks.

// BEGIN-COMPONENT
// BEGIN-CORE
enum Opcode : uint7
{
    LOAD     = 0b0000011,
    MISC_MEM = 0b0001111,  // FENCE
    OP_IMM   = 0b0010011,
    AUIPC    = 0b0010111,
    STORE    = 0b0100011,
    OP       = 0b0110011,
    LUI      = 0b0110111,
    BRANCH   = 0b1100011,
    JALR     = 0b1100111,
    JAL      = 0b1101111
}

enum AluOp : uint3 { ADD, SLL, SLT, SLTU, XOR, SR, OR, AND }

enum BranchOp : uint3 { BEQ = 0, BNE = 1, BLT = 4, BGE = 5, BLTU = 6, BGEU = 7 }

// The instruction formats, fields from the LSB.
struct RType { Opcode opcode; uint5 rd; uint3 funct3; uint5 rs1; uint5 rs2; uint7 funct7; }
struct IType { Opcode opcode; uint5 rd; uint3 funct3; uint5 rs1; uint12 imm_11_0; }
struct SType { Opcode opcode; uint5 imm_4_0; uint3 funct3; uint5 rs1; uint5 rs2; uint7 imm_11_5; }
struct BType { Opcode opcode; uint1 imm_11; uint4 imm_4_1; uint3 funct3; uint5 rs1; uint5 rs2; uint6 imm_10_5; uint1 imm_12; }
struct UType { Opcode opcode; uint5 rd; uint20 imm_31_12; }
struct JType { Opcode opcode; uint5 rd; uint8 imm_19_12; uint1 imm_11; uint10 imm_10_1; uint1 imm_20; }
union Instr { RType r; IType i; SType s; BType b; UType u; JType j; }

enum Format : uint3 { R, I, S, B, U, J, None }

// Pipeline registers, named for the stage they feed. A register index is 0 if the instruction doesn't use it.
struct Fetched
{
    uint32 pc;
    Instr instr;
}

struct Decoded
{
    uint32 pc;
    Opcode op;
    uint3 funct3;
    bool alt;  // SUB/SRA (instr[30])
    uint5 rd;
    uint5 rs1;
    uint5 rs2;
    uint32 imm;
    uint32 rs1_val;
    uint32 rs2_val;
}

struct Executed
{
    Opcode op;
    uint3 funct3;
    uint5 rd;
    uint32 result;  // The ALU result, link address or load/store address.
    uint32 store_data;
}

struct Retired
{
    uint5 rd;
    uint32 result;
}

template <auto N>
inline uint32 sext(uint<N> x)
{
    return cast<int32>(cast<int<N>>(x));  // (Converting int<N> straight to uint32 zero-extends.)
}

inline Format format(Opcode op)
{
    return op == Opcode::OP ? Format::R
         : op == Opcode::OP_IMM || op == Opcode::LOAD || op == Opcode::JALR ? Format::I
         : op == Opcode::STORE ? Format::S
         : op == Opcode::BRANCH ? Format::B
         : op == Opcode::LUI || op == Opcode::AUIPC ? Format::U
         : op == Opcode::JAL ? Format::J
         : Format::None;
}

// Decode, but for the register values.
inline Decoded decode(Fetched f)
{
    const auto i = f.instr;
    const auto op = i.r.opcode;
    const auto fmt = format(op);
    Decoded d;
    d.pc = f.pc;
    d.op = op;
    d.funct3 = i.r.funct3;
    d.alt = (i.r.funct7 >> 5) == 1 && (op == Opcode::OP || i.r.funct3 == AluOp::SR);
    d.rd = fmt == Format::S || fmt == Format::B || fmt == Format::None ? 0 : i.r.rd;
    d.rs1 = fmt == Format::U || fmt == Format::J || fmt == Format::None ? 0 : i.r.rs1;
    d.rs2 = fmt == Format::R || fmt == Format::S || fmt == Format::B ? i.r.rs2 : 0;
    d.imm = mux(cast<uint3>(fmt),
        0,
        sext(i.i.imm_11_0),
        sext(concat(i.s.imm_11_5, i.s.imm_4_0)),
        sext(concat(i.b.imm_12, i.b.imm_11, i.b.imm_10_5, i.b.imm_4_1, 0u1)),
        concat(i.u.imm_31_12, 0u12),
        sext(concat(i.j.imm_20, i.j.imm_19_12, i.j.imm_11, i.j.imm_10_1, 0u1)),
        0,
        0);
    return d;
}

// The value of register r in EX, from the youngest older instruction that writes it.
inline uint32 forward(uint5 r, uint32 val, optional<Executed> mem, optional<Retired> wb)
{
    return r == 0 ? val
         : mem.is_valid && mem.value.rd == r ? mem.value.result
         : wb.is_valid && wb.value.rd == r ? wb.value.result
         : val;
}

inline uint32 alu(AluOp op, bool alt, uint32 a, uint32 b)
{
    const uint5 shamt = b;
    uint32 result;
    switch (op)
    {
    case AluOp::ADD:  result = alt ? a - b : a + b; break;
    case AluOp::SLL:  result = a << shamt; break;
    case AluOp::SLT:  result = cast<uint1>(cast<int32>(a) < cast<int32>(b)); break;
    case AluOp::SLTU: result = cast<uint1>(a < b); break;
    case AluOp::XOR:  result = a ^ b; break;
    case AluOp::SR:   result = alt ? cast<uint32>(cast<int32>(a) >> shamt) : a >> shamt; break;
    case AluOp::OR:   result = a | b; break;
    case AluOp::AND:  result = a & b; break;
    }
    return result;
}

inline bool taken(BranchOp op, uint32 a, uint32 b)
{
    bool result;
    switch (op)
    {
    case BranchOp::BEQ:  result = a == b; break;
    case BranchOp::BNE:  result = a != b; break;
    case BranchOp::BLT:  result = cast<int32>(a) < cast<int32>(b); break;
    case BranchOp::BGE:  result = cast<int32>(a) >= cast<int32>(b); break;
    case BranchOp::BLTU: result = a < b; break;
    default:             result = a >= b; break;
    }
    return result;
}

inline uint32 result(Decoded ex, uint32 a, uint32 b)
{
    return ex.op == Opcode::LUI ? ex.imm
         : ex.op == Opcode::AUIPC ? ex.pc + ex.imm
         : ex.op == Opcode::JAL || ex.op == Opcode::JALR ? ex.pc + 4
         : ex.op == Opcode::LOAD || ex.op == Opcode::STORE ? a + ex.imm
         : alu(cast<AluOp>(ex.funct3), ex.alt, a, ex.op == Opcode::OP ? b : ex.imm);
}

// Where a taken branch or jump redirects fetch.
inline optional<uint32> redirect(Decoded ex, uint32 a, uint32 b)
{
    const bool jump = ex.op == Opcode::JAL || ex.op == Opcode::JALR;
    return make_optional<uint32>(jump || ex.op == Opcode::BRANCH && taken(cast<BranchOp>(ex.funct3), a, b),
                                 ex.op == Opcode::JALR ? (a + ex.imm) & ~1 : ex.pc + ex.imm);
}

// A store's byte lanes and data (funct3[1:0] being its size: byte, half or word).
inline uint4 wstrb(Executed m)
{
    const uint2 lane = m.result;
    return mux(cast<uint2>(m.funct3), 0b0001 << lane, 0b0011 << lane, 0b1111, 0b1111);
}

inline uint32 wdata(Executed m)
{
    const uint8 byte = m.store_data;
    const uint16 half = m.store_data;
    return mux(cast<uint2>(m.funct3), concat(byte, byte, byte, byte), concat(half, half), m.store_data, m.store_data);
}

inline uint32 load(Executed m, uint32 rdata)
{
    const uint2 lane = m.result;
    const auto word = rdata >> (lane * 8);
    const uint8 byte = word;
    const uint16 half = word;
    return mux(m.funct3, sext(byte), sext(half), word, word, byte, half, word, word);
}

// END-CORE
class Riscv
{
private:
    (uint32 addr) -> uint32 imem;
    // Stores the bytes of wdata selected by wstrb (at the end of the cycle); returns the aligned word at addr.
    (uint32 addr, uint4 wstrb, uint32 wdata) -> uint32 dmem;

    // BEGIN-CORE
    uint32 _pc = 0;
    optional<Fetched> _id = {};
    optional<Decoded> _ex = {};
    optional<Executed> _mem = {};
    optional<Retired> _wb = {};
    uint32[32] _regs;

    inline uint32 read_reg(uint5 r)
    {
        return r == 0 ? 0 : _regs[r];
    }
    // END-CORE

public:
    // One cycle of the pipeline. (The spec's reset is an argument, not Kanagawa's reset; see the README.)
    inline void tick(bool reset)
    {
        // BEGIN-CORE
        // This cycle's pipeline registers. (Reads after the writes below would see the written values.)
        const auto pc = _pc;
        const auto id = _id;
        const auto ex = _ex;
        const auto mem = _mem;
        const auto wb = _wb;

        // WB, before ID's register read (write-through).
        if (wb.is_valid && wb.value.rd != 0)
        {
            _regs[wb.value.rd] = wb.value.result;
        }

        // IF
        const Fetched fetched = {pc, cast<Instr>(imem(pc))};

        // ID, holding with a bubble into EX if EX's load writes a register it reads.
        auto decoded = decode(id.value);
        decoded.rs1_val = read_reg(id.value.instr.r.rs1);
        decoded.rs2_val = read_reg(id.value.instr.r.rs2);
        const bool stall = id.is_valid && ex.is_valid && ex.value.op == Opcode::LOAD && ex.value.rd != 0 &&
                           (decoded.rs1 == ex.value.rd || decoded.rs2 == ex.value.rd);

        // EX, squashing the two younger instructions on a redirect.
        const auto a = forward(ex.value.rs1, ex.value.rs1_val, mem, wb);
        const auto b = forward(ex.value.rs2, ex.value.rs2_val, mem, wb);
        const auto target = redirect(ex.value, a, b);
        const bool squash = ex.is_valid && target.is_valid;
        const Executed executed = {ex.value.op, ex.value.funct3, ex.value.rd, result(ex.value, a, b), b};

        // MEM
        const auto m = mem.value;
        const auto rdata = dmem(m.result, mem.is_valid && m.op == Opcode::STORE ? wstrb(m) : 0, wdata(m));

        _pc = squash ? target.value : stall ? pc : pc + 4;
        if (squash)
        {
            _id.is_valid = false;
        }
        else if (!stall)
        {
            _id = make_optional(true, fetched);
        }
        _ex = make_optional(id.is_valid && !stall && !squash, decoded);
        _mem = make_optional(ex.is_valid, executed);
        _wb = make_optional(mem.is_valid, {m.rd, m.op == Opcode::LOAD ? load(m, rdata) : m.result});

        if (reset)
        {
            _pc = 0;
            _id.is_valid = false;
            _ex.is_valid = false;
            _mem.is_valid = false;
            _wb.is_valid = false;
        }
        // END-CORE
    }
}
// END-COMPONENT

// The module: one cycle per call of a [[latency(0)]] method (combinational, and not callable from Kanagawa), which
// adapter.sv calls every cycle, with [[latency(0)]] memory callbacks (allowed only in an exported class).
class RiscvDut
{
private:
    [[latency(0)]] (uint32 addr) -> uint32 imem;
    [[latency(0)]] (uint32 addr, uint4 wstrb, uint32 wdata) -> uint32 dmem;
    Riscv _riscv = {.imem = imem, .dmem = dmem};

public:
    [[latency(0)]] void tick(bool reset)
    {
        _riscv.tick(reset);
    }
}

[[name("riscv")]] export RiscvDut;

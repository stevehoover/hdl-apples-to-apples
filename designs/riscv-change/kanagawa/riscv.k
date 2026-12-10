// The five-stage RV32I/RV32E pipeline with Zba and Zbb (../SPEC.md) in Kanagawa, its register count NREGS a class
// template parameter. The pipeline registers and the register file are class members, and a method, tick, computes
// one cycle combinationally, the caller calling it every cycle, and the memories are callbacks. As for the ring
// (toolchains/kanagawa/README.md), the spec's cycle-level pipeline is RTL in Kanagawa syntax: the compiler's own
// pipelining schedules a thread's operations into stages and handles the flow between them, but it doesn't synthesize
// forwarding, stalls or speculative fetch across threads, and a loop issuing an instruction per cycle can't call the
// memory callbacks.

// BEGIN-COMPONENT
// BEGIN-CORE
import data.bits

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

enum AluOp : uint5
{
    ADD, SUB, SLL, SLT, SLTU, XOR, SRL, SRA, OR, AND,
    SH1ADD, SH2ADD, SH3ADD,                                                                  // Zba
    ANDN, ORN, XNOR, CLZ, CTZ, CPOP, MAX, MAXU, MIN, MINU, SEXT_B, SEXT_H, ZEXT_H, ROL, ROR, ORC_B, REV8  // Zbb
}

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

// Pipeline registers, named for the stage they feed, for NREGS registers. A register index is 0 if the instruction
// doesn't use it.
struct Fetched
{
    uint32 pc;
    Instr instr;
}

template <auto NREGS>
struct Decoded
{
    uint32 pc;
    Opcode op;
    uint3 funct3;
    AluOp alu_op;  // For OP and OP-IMM.
    index_t<NREGS> rd;
    index_t<NREGS> rs1;
    index_t<NREGS> rs2;
    uint32 imm;
    uint32 rs1_val;
    uint32 rs2_val;
}

template <auto NREGS>
struct Executed
{
    Opcode op;
    uint3 funct3;
    index_t<NREGS> rd;
    uint32 result;  // The ALU result, link address or load/store address.
    uint32 store_data;
    optional<uint32> target;  // Where a taken branch or jump redirects fetch (from MEM).
}

template <auto NREGS>
struct Retired
{
    index_t<NREGS> rd;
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

// An OP or OP-IMM instruction's ALU operation, from funct3 and funct7 (OP-IMM's unary operations by the rs2 field
// too). Other encodings are unspecified.
inline AluOp decode_alu_op(Opcode op, RType r)
{
    const uint3 f3 = r.funct3;
    // OP-IMM's funct7 is immediate bits, but for its shifts and the operations encoded like them.
    const uint7 f7 = op == Opcode::OP || f3 == 1 || f3 == 5 ? r.funct7 : 0;
    const bool imm = op == Opcode::OP_IMM;
    AluOp result;
    switch (f7)
    {
    case 0b0100000:
        result = mux(f3, AluOp::SUB, AluOp::SLL, AluOp::SLT, AluOp::SLTU, AluOp::XNOR, AluOp::SRA, AluOp::ORN, AluOp::ANDN);
        break;
    case 0b0110000:
        result = f3 == 5 ? AluOp::ROR
               : !imm ? AluOp::ROL
               : mux(cast<uint3>(r.rs2), AluOp::CLZ, AluOp::CTZ, AluOp::CPOP, AluOp::CLZ,
                     AluOp::SEXT_B, AluOp::SEXT_H, AluOp::CLZ, AluOp::CLZ);
        break;
    case 0b0000101: result = mux(cast<uint2>(f3), AluOp::MIN, AluOp::MINU, AluOp::MAX, AluOp::MAXU); break;
    case 0b0010000: result = mux(cast<uint2>(f3 >> 1), AluOp::ADD, AluOp::SH1ADD, AluOp::SH2ADD, AluOp::SH3ADD); break;
    case 0b0000100: result = AluOp::ZEXT_H; break;
    case 0b0010100: result = AluOp::ORC_B; break;
    case 0b0110100: result = AluOp::REV8; break;
    default:
        result = mux(f3, AluOp::ADD, AluOp::SLL, AluOp::SLT, AluOp::SLTU, AluOp::XOR, AluOp::SRL, AluOp::OR, AluOp::AND);
        break;
    }
    return result;
}

// Decode, but for the register values, narrowing register indices to NREGS's.
template <auto NREGS>
inline Decoded<NREGS> decode(Fetched f)
{
    const auto i = f.instr;
    const auto op = i.r.opcode;
    const auto fmt = format(op);
    Decoded<NREGS> d;
    d.pc = f.pc;
    d.op = op;
    d.funct3 = i.r.funct3;
    d.alu_op = decode_alu_op(op, i.r);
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

// The value of register r in EX: WB's result if it writes r, else the value read in ID. (EX doesn't forward from
// MEM: ID stalls instead.)
template <auto NREGS>
inline uint32 forward(index_t<NREGS> r, uint32 val, optional<Retired<NREGS>> wb)
{
    return r == 0 ? val
         : wb.is_valid && wb.value.rd == r ? wb.value.result
         : val;
}

// Each byte all ones if nonzero.
inline uint32 orc_b(uint32 a)
{
    const auto bytes = cast<uint8[4]>(a);
    uint8[4] result;
    static for (const auto i : 4)
    {
        result[i] = bytes[i] == 0 ? 0 : 0xFF;
    }
    return cast<uint32>(result);
}

inline uint32 alu(AluOp op, uint32 a, uint32 b)
{
    const uint5 shamt = b;
    const bool lt = cast<int32>(a) < cast<int32>(b);
    const auto msb = highest_one(a);  // (A call's result can't be member-accessed directly.)
    const auto lsb = lowest_one(a);
    uint32 result;
    switch (op)
    {
    case AluOp::ADD:    result = a + b; break;
    case AluOp::SUB:    result = a - b; break;
    case AluOp::SLL:    result = a << shamt; break;
    case AluOp::SLT:    result = cast<uint1>(lt); break;
    case AluOp::SLTU:   result = cast<uint1>(a < b); break;
    case AluOp::XOR:    result = a ^ b; break;
    case AluOp::SRL:    result = a >> shamt; break;
    case AluOp::SRA:    result = cast<uint32>(cast<int32>(a) >> shamt); break;
    case AluOp::OR:     result = a | b; break;
    case AluOp::AND:    result = a & b; break;
    case AluOp::SH1ADD: result = (a << 1) + b; break;
    case AluOp::SH2ADD: result = (a << 2) + b; break;
    case AluOp::SH3ADD: result = (a << 3) + b; break;
    case AluOp::ANDN:   result = a & ~b; break;
    case AluOp::ORN:    result = a | ~b; break;
    case AluOp::XNOR:   result = ~(a ^ b); break;
    case AluOp::CLZ:    result = msb.is_valid ? 31 - msb.value : 32; break;
    case AluOp::CTZ:    result = lsb.is_valid ? lsb.value : 32; break;
    case AluOp::CPOP:   result = pop_count(a); break;
    case AluOp::MAX:    result = lt ? b : a; break;
    case AluOp::MAXU:   result = a < b ? b : a; break;
    case AluOp::MIN:    result = lt ? a : b; break;
    case AluOp::MINU:   result = a < b ? a : b; break;
    case AluOp::SEXT_B: result = sext(cast<uint8>(a)); break;
    case AluOp::SEXT_H: result = sext(cast<uint16>(a)); break;
    case AluOp::ZEXT_H: result = cast<uint16>(a); break;
    case AluOp::ROL:    result = rotl(a, shamt); break;
    case AluOp::ROR:    result = rotr(a, shamt); break;
    case AluOp::ORC_B:  result = orc_b(a); break;
    case AluOp::REV8:   result = reverse_bytes(a); break;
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

template <auto NREGS>
inline uint32 result(Decoded<NREGS> ex, uint32 a, uint32 b)
{
    return ex.op == Opcode::LUI ? ex.imm
         : ex.op == Opcode::AUIPC ? ex.pc + ex.imm
         : ex.op == Opcode::JAL || ex.op == Opcode::JALR ? ex.pc + 4
         : ex.op == Opcode::LOAD || ex.op == Opcode::STORE ? a + ex.imm
         : alu(ex.alu_op, a, ex.op == Opcode::OP ? b : ex.imm);
}

// Where a taken branch or jump redirects fetch.
template <auto NREGS>
inline optional<uint32> redirect(Decoded<NREGS> ex, uint32 a, uint32 b)
{
    const bool jump = ex.op == Opcode::JAL || ex.op == Opcode::JALR;
    return make_optional<uint32>(jump || ex.op == Opcode::BRANCH && taken(cast<BranchOp>(ex.funct3), a, b),
                                 ex.op == Opcode::JALR ? (a + ex.imm) & ~1 : ex.pc + ex.imm);
}

// A store's byte lanes and data (funct3[1:0] being its size: byte, half or word).
template <auto NREGS>
inline uint4 wstrb(Executed<NREGS> m)
{
    const uint2 lane = m.result;
    return mux(cast<uint2>(m.funct3), 0b0001 << lane, 0b0011 << lane, 0b1111, 0b1111);
}

template <auto NREGS>
inline uint32 wdata(Executed<NREGS> m)
{
    const uint8 byte = m.store_data;
    const uint16 half = m.store_data;
    return mux(cast<uint2>(m.funct3), concat(byte, byte, byte, byte), concat(half, half), m.store_data, m.store_data);
}

template <auto NREGS>
inline uint32 load(Executed<NREGS> m, uint32 rdata)
{
    const uint2 lane = m.result;
    const auto word = rdata >> (lane * 8);
    const uint8 byte = word;
    const uint16 half = word;
    return mux(m.funct3, sext(byte), sext(half), word, word, byte, half, word, word);
}

// END-CORE
template <auto NREGS = 32>
class Riscv
{
private:
    (uint32 addr) -> uint32 imem;
    // Stores the bytes of wdata selected by wstrb (at the end of the cycle) and returns the aligned word at addr, valid
    // when the memory is ready: an access completes, and a store writes, only then.
    (uint32 addr, uint4 wstrb, uint32 wdata) -> optional<uint32> dmem;

    // BEGIN-CORE
    uint32 _pc = 0;
    optional<Fetched> _id = {};
    optional<Decoded<NREGS>> _ex = {};
    optional<Executed<NREGS>> _mem = {};
    optional<Retired<NREGS>> _wb = {};
    uint32[NREGS] _regs;

    inline uint32 read_reg(index_t<NREGS> r)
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

        // ID, holding with a bubble into EX if EX's instruction writes a register it reads.
        auto decoded = decode<NREGS>(id.value);
        decoded.rs1_val = read_reg(cast<index_t<NREGS>>(id.value.instr.r.rs1));
        decoded.rs2_val = read_reg(cast<index_t<NREGS>>(id.value.instr.r.rs2));
        const bool stall = id.is_valid && ex.is_valid && ex.value.rd != 0 &&
                           (decoded.rs1 == ex.value.rd || decoded.rs2 == ex.value.rd);

        // EX
        const auto a = forward(ex.value.rs1, ex.value.rs1_val, wb);
        const auto b = forward(ex.value.rs2, ex.value.rs2_val, wb);
        const Executed<NREGS> executed = {ex.value.op, ex.value.funct3, ex.value.rd, result(ex.value, a, b), b,
                                          redirect(ex.value, a, b)};

        // MEM, squashing the three younger instructions on a redirect, and holding the whole pipeline while its load or
        // store waits for the memory.
        const auto m = mem.value;
        const bool squash = mem.is_valid && m.target.is_valid;
        const auto rdata = dmem(m.result, mem.is_valid && m.op == Opcode::STORE ? wstrb(m) : 0, wdata(m));
        const bool hold = mem.is_valid && (m.op == Opcode::LOAD || m.op == Opcode::STORE) && !rdata.is_valid;

        if (!hold)
        {
            _pc = squash ? m.target.value : stall ? pc : pc + 4;
            if (squash)
            {
                _id.is_valid = false;
            }
            else if (!stall)
            {
                _id = make_optional(true, fetched);
            }
            _ex = make_optional(id.is_valid && !stall && !squash, decoded);
            _mem = make_optional(ex.is_valid && !squash, executed);
            _wb = make_optional(mem.is_valid, {m.rd, m.op == Opcode::LOAD ? load(m, rdata.value) : m.result});
        }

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
    [[latency(0)]] (uint32 addr, uint4 wstrb, uint32 wdata) -> optional<uint32> dmem;
    Riscv<16> _riscv = {.imem = imem, .dmem = dmem};  // RV32E

public:
    [[latency(0)]] void tick(bool reset)
    {
        _riscv.tick(reset);
    }
}

[[name("riscv")]] export RiscvDut;

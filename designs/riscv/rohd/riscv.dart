// The five-stage RV32I pipeline (../SPEC.md) in ROHD, built on its Pipeline abstraction: each signal flows down the
// stages with its instruction, and each stage's logic reads and rewrites its own copy (and peeks at later stages'
// for hazards). Pipeline flops have no reset: reset invalidates fetches, flushing the pipeline in 4 cycles.
import 'dart:io';

// BEGIN-COMPONENT
import 'package:rohd/rohd.dart';

// BEGIN-CORE
enum Opcode {
  load(0x03),
  opImm(0x13),
  auipc(0x17),
  store(0x23),
  op(0x33),
  lui(0x37),
  branch(0x63),
  jalr(0x67),
  jal(0x6f);

  const Opcode(this.code);
  final int code;
  Logic get bits => Const(code, width: 7);
}

/// An instruction's fields, and its formats' immediates.
class Instr extends LogicStructure {
  Logic get opcode => elements[0];
  Logic get rd => elements[1];
  Logic get funct3 => elements[2];
  Logic get rs1 => elements[3];
  Logic get rs2 => elements[4];
  Logic get funct7 => elements[5];

  Instr({String name = 'instr'})
      : super([
          Logic(name: 'opcode', width: 7),
          Logic(name: 'rd', width: 5),
          Logic(name: 'funct3', width: 3),
          Logic(name: 'rs1', width: 5),
          Logic(name: 'rs2', width: 5),
          Logic(name: 'funct7', width: 7)
        ], name: name);

  @override
  Instr clone({String? name}) => Instr(name: name ?? this.name);

  Logic isA(Opcode op) => opcode.eq(op.bits);
  Logic get immI => [funct7, rs2].concat().signExtend(32);
  Logic get immS => [funct7, rd].concat().signExtend(32);
  Logic get immB => [funct7[6], rd[0], funct7.getRange(0, 6), rd.getRange(1), Const(0)].concat().signExtend(32);
  Logic get immU => [funct7, rs2, rs1, funct3, Const(0, width: 12)].concat();
  Logic get immJ => [funct7[6], rs1, funct3, rs2[0], funct7.getRange(0, 6), rs2.getRange(1), Const(0)]
      .concat()
      .signExtend(32);
}
// END-CORE

class RiscV extends Module {
  RiscV(Logic clk, Logic reset, Logic imemData, Logic dmemRdata) : super(name: 'riscv', definitionName: 'riscv_dut') {
    clk = addInput('clk', clk);
    reset = addInput('reset', reset);
    imemData = addInput('imem_data', imemData, width: 32);
    dmemRdata = addInput('dmem_rdata', dmemRdata, width: 32);
    final imemAddr = addOutput('imem_addr', width: 32);
    final dmemAddr = addOutput('dmem_addr', width: 32);
    final dmemWstrb = addOutput('dmem_wstrb', width: 4);
    final dmemWdata = addOutput('dmem_wdata', width: 32);

    // BEGIN-CORE
    // Pipelined signals.
    final pc = Logic(name: 'pc', width: 32); // (In IF, the PC register.)
    final instr = Instr()..gets(imemData);
    final valid = Logic(name: 'valid');
    final rd = Logic(name: 'rd', width: 5); // 0 for instructions that write no register.
    final imm = Logic(name: 'imm', width: 32);
    final rs1Val = Logic(name: 'rs1_val', width: 32); // Read in ID, forwarded in EX.
    final rs2Val = Logic(name: 'rs2_val', width: 32);
    final result = Logic(name: 'result', width: 32); // From EX: the ALU result, link address or load/store address.
    final rdData = Logic(name: 'rd_data', width: 32); // From MEM: the value written to rd.

    // Other stage logic.
    final regs = [Const(0, width: 32), for (var r = 1; r < 32; r++) Logic(name: 'x$r', width: 32)];
    final readsRs1 = Logic(name: 'reads_rs1'), readsRs2 = Logic(name: 'reads_rs2'), stall = Logic(name: 'stall');
    Logic word(String name) => Logic(name: name, width: 32);
    final a = word('a'), b = word('b'), opB = word('op_b'), sum = word('sum'), alu = word('alu');
    final alt = Logic(name: 'alt'), taken = Logic(name: 'taken'), redirect = Logic(name: 'redirect');
    final target = word('target'), loaded = word('loaded'), strobe = Logic(name: 'strobe', width: 4);
    const wbFromId = 3, memFromEx = 1, wbFromEx = 2; // Stage distances.

    // In a stage, p.get(x) is the stage's x, or with an offset, a later stage's. (Each p.get() of a stage's own
    // signal can be used in only one Conditional, so reused values are stage-local signals.)
    final pipe = Pipeline(clk, signals: [pc, instr], stalls: [stall, null, null, null], stages: [
      // IF
      (p) => [p.get(valid) < ~(reset | redirect)],

      // ID
      (p) {
        Instr i() => p.get(instr);
        Logic read(Logic r) => mux(r.neq(0) & p.get(valid, wbFromId) & p.get(rd, wbFromId).eq(r),
            p.get(rdData, wbFromId), regs.selectIndex(r));
        final exRd = p.get(rd, 1);
        return [
          p.get(rd) < i().rd,
          p.get(imm) < i().immI,
          readsRs1 < 1,
          readsRs2 < 0,
          Case(i().opcode, [
            CaseItem(Opcode.op.bits, [readsRs2 < 1]),
            CaseItem(Opcode.opImm.bits, []),
            CaseItem(Opcode.load.bits, []),
            CaseItem(Opcode.jalr.bits, []),
            CaseItem(Opcode.store.bits, [p.get(rd) < 0, p.get(imm) < i().immS, readsRs2 < 1]),
            CaseItem(Opcode.branch.bits, [p.get(rd) < 0, p.get(imm) < i().immB, readsRs2 < 1]),
            CaseItem(Opcode.lui.bits, [p.get(imm) < i().immU, readsRs1 < 0]),
            CaseItem(Opcode.auipc.bits, [p.get(imm) < i().immU, readsRs1 < 0]),
            CaseItem(Opcode.jal.bits, [p.get(imm) < i().immJ, readsRs1 < 0]),
          ], defaultItem: [
            p.get(rd) < 0, // FENCE
            readsRs1 < 0,
          ]),
          p.get(rs1Val) < read(i().rs1),
          p.get(rs2Val) < read(i().rs2),
          stall < // Load-use.
              p.get(valid) &
                  p.get(valid, 1) &
                  p.get(instr, 1).isA(Opcode.load) &
                  exRd.neq(0) &
                  (readsRs1 & i().rs1.eq(exRd) | readsRs2 & i().rs2.eq(exRd)),
          p.get(valid) < p.get(valid) & ~stall & ~redirect,
        ];
      },

      // EX
      (p) {
        Instr i() => p.get(instr);
        Logic forward(Logic r, Logic val) => mux(r.neq(0) & p.get(valid, memFromEx) & p.get(rd, memFromEx).eq(r),
            p.get(result, memFromEx),
            mux(r.neq(0) & p.get(valid, wbFromEx) & p.get(rd, wbFromEx).eq(r), p.get(rdData, wbFromEx), val));
        final shamt = opB.getRange(0, 5);
        final sign = Const(0x80000000, width: 32); // (Signed comparison: flip the sign bits.)
        return [
          a < forward(i().rs1, p.get(rs1Val)),
          b < forward(i().rs2, p.get(rs2Val)),
          p.get(rs2Val) < b, // (Store data.)
          opB < mux(i().isA(Opcode.op), b, p.get(imm)),
          alt < i().funct7[5] & (i().isA(Opcode.op) | i().funct3.eq(5)),
          sum < a + p.get(imm), // Load/store address, and JALR's target.
          Case(i().funct3, [
            CaseItem(Const(0, width: 3), [alu < mux(alt, a - opB, a + opB)]),
            CaseItem(Const(1, width: 3), [alu < a << shamt]),
            CaseItem(Const(2, width: 3), [alu < (a ^ sign).lt(opB ^ sign).zeroExtend(32)]),
            CaseItem(Const(3, width: 3), [alu < a.lt(opB).zeroExtend(32)]),
            CaseItem(Const(4, width: 3), [alu < (a ^ opB)]),
            CaseItem(Const(5, width: 3), [alu < mux(alt, a >> shamt, a >>> shamt)]),
            CaseItem(Const(6, width: 3), [alu < (a | opB)]),
            CaseItem(Const(7, width: 3), [alu < (a & opB)]),
          ]),
          Case(i().funct3, [
            CaseItem(Const(0, width: 3), [taken < a.eq(b)]),
            CaseItem(Const(1, width: 3), [taken < a.neq(b)]),
            CaseItem(Const(4, width: 3), [taken < (a ^ sign).lt(b ^ sign)]),
            CaseItem(Const(5, width: 3), [taken < (a ^ sign).gte(b ^ sign)]),
            CaseItem(Const(6, width: 3), [taken < a.lt(b)]),
          ], defaultItem: [
            taken < a.gte(b)
          ]),
          redirect <
              p.get(valid) & (i().isA(Opcode.jal) | i().isA(Opcode.jalr) | i().isA(Opcode.branch) & taken),
          target < mux(i().isA(Opcode.jalr), [sum.getRange(1), Const(0)].concat(), p.get(pc) + p.get(imm)),
          If.block([
            Iff(i().isA(Opcode.load) | i().isA(Opcode.store), [p.get(result) < sum]),
            ElseIf(i().isA(Opcode.jal) | i().isA(Opcode.jalr), [p.get(result) < p.get(pc) + 4]),
            ElseIf(i().isA(Opcode.lui), [p.get(result) < p.get(imm)]),
            ElseIf(i().isA(Opcode.auipc), [p.get(result) < p.get(pc) + p.get(imm)]),
            Else([p.get(result) < alu]),
          ]),
        ];
      },

      // MEM
      (p) {
        Instr i() => p.get(instr);
        Logic data() => p.get(rs2Val);
        Logic offset() => p.get(result).getRange(0, 2);
        final aligned = dmemRdata >>> [offset(), Const(0, width: 3)].concat();
        return [
          loaded < aligned,
          dmemWdata < data(),
          strobe < 0xf,
          Case(i().funct3, [
            CaseItem(Const(0, width: 3), [
              loaded < aligned.getRange(0, 8).signExtend(32),
              dmemWdata < data().getRange(0, 8).replicate(4),
              strobe < 0x1
            ]),
            CaseItem(Const(1, width: 3), [
              loaded < aligned.getRange(0, 16).signExtend(32),
              dmemWdata < data().getRange(0, 16).replicate(2),
              strobe < 0x3
            ]),
            CaseItem(Const(4, width: 3), [loaded < aligned.getRange(0, 8).zeroExtend(32)]),
            CaseItem(Const(5, width: 3), [loaded < aligned.getRange(0, 16).zeroExtend(32)]),
          ]),
          dmemWstrb < mux(p.get(valid) & i().isA(Opcode.store), strobe << offset(), Const(0, width: 4)),
          p.get(rdData) < mux(i().isA(Opcode.load), loaded, p.get(result)),
        ];
      },
    ]);

    // WB
    final writes = pipe.get(valid) & pipe.get(rd).neq(0);
    Sequential(clk, [
      for (var r = 1; r < 32; r++) If(writes & pipe.get(rd).eq(r), then: [regs[r] < pipe.get(rdData)])
    ]);

    // IF
    pc <= flop(clk, mux(redirect, target, mux(stall, pc, pc + 4)), reset: reset);
    // END-CORE
    imemAddr <= pc;
    dmemAddr <= pipe.get(result, 3);
  }
}
// END-COMPONENT

Future<void> main(List<String> args) async {
  final cpu = RiscV(Logic(), Logic(), Logic(width: 32), Logic(width: 32));
  await cpu.build();
  File('${args[0]}/riscv.sv').writeAsStringSync(cpu.dumpSystemVerilog());
}

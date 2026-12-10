(* The five-stage RV32I pipeline (../SPEC.md) in Hardcaml. Prints the Verilog. *)
(* BEGIN-COMPONENT *)
open! Core
open Hardcaml
open Signal

module I = struct
  type 'a t =
    { clk : 'a
    ; reset : 'a
    ; imem_data : 'a [@bits 32]
    ; dmem_rdata : 'a [@bits 32]
    }
  [@@deriving hardcaml]
end

module O = struct
  type 'a t =
    { imem_addr : 'a [@bits 32]
    ; dmem_addr : 'a [@bits 32]
    ; dmem_wstrb : 'a [@bits 4]
    ; dmem_wdata : 'a [@bits 32]
    }
  [@@deriving hardcaml]
end

(* BEGIN-CORE *)
(* Instruction kinds (one-hot), with their opcodes. *)
module Kind = struct
  type 'a t =
    { op : 'a
    ; op_imm : 'a
    ; load : 'a
    ; store : 'a
    ; branch : 'a
    ; jal : 'a
    ; jalr : 'a
    ; lui : 'a
    ; auipc : 'a
    }
  [@@deriving hardcaml]

  let opcodes =
    { op = 0b0110011
    ; op_imm = 0b0010011
    ; load = 0b0000011
    ; store = 0b0100011
    ; branch = 0b1100011
    ; jal = 0b1101111
    ; jalr = 0b1100111
    ; lui = 0b0110111
    ; auipc = 0b0010111
    }
end

(* The contents of the pipeline registers. *)
module Fetched = struct
  type 'a t =
    { pc : 'a [@bits 32]
    ; instr : 'a [@bits 32]
    }
  [@@deriving hardcaml]
end

module Decoded = struct
  (* Registers the instruction doesn't read (rs1, rs2) or write (rd) are 0. *)
  type 'a t =
    { pc : 'a [@bits 32]
    ; kind : 'a Kind.t
    ; funct3 : 'a [@bits 3]
    ; alt : 'a (* SUB, SRA, SRAI *)
    ; imm : 'a [@bits 32]
    ; rd : 'a [@bits 5]
    ; rs1 : 'a [@bits 5]
    ; rs2 : 'a [@bits 5]
    ; rs1_val : 'a [@bits 32]
    ; rs2_val : 'a [@bits 32]
    }
  [@@deriving hardcaml]
end

module Executed = struct
  type 'a t =
    { rd : 'a [@bits 5]
    ; load : 'a
    ; store : 'a
    ; funct3 : 'a [@bits 3]
    ; result : 'a [@bits 32] (* The ALU result, link address or memory address. *)
    ; store_data : 'a [@bits 32]
    }
  [@@deriving hardcaml]
end

module Written = struct
  type 'a t =
    { rd : 'a [@bits 5]
    ; result : 'a [@bits 32]
    }
  [@@deriving hardcaml]
end

(* Pipeline registers, named for the stage they feed, each with a valid bit. *)
module Id = With_valid.Wrap.Make (Fetched)
module Ex = With_valid.Wrap.Make (Decoded)
module Mem = With_valid.Wrap.Make (Executed)
module Wb = With_valid.Wrap.Make (Written)
(* END-CORE *)

let create (i : _ I.t) : _ O.t =
  (* BEGIN-CORE *)
  let spec = Reg_spec.create ~clock:i.clk () in
  let spec_clear = Reg_spec.create ~clock:i.clk ~clear:i.reset () in
  (* A pipeline register: only the valid bit is reset (a bubble's payload is don't-care). *)
  let pipe (type v) (reg_value : ?enable:t -> Reg_spec.t -> v -> v) (x : (t, v) With_valid.t2) =
    { With_valid.valid = reg spec_clear x.valid; value = reg_value spec x.value }
  in
  (* Register outputs are read before their inputs are computed, so they're wires, assigned at the end. *)
  let pc = wire 32 in
  let id = Id.Of_signal.wires () in
  let ex = Ex.Of_signal.wires () in
  let mem = Mem.Of_signal.wires () in
  let wb = Wb.Of_signal.wires () in
  let wb_writes = wb.valid &: (wb.value.rd <>:. 0) in
  (* ID *)
  let instr = id.value.instr in
  let kind = Kind.map Kind.opcodes ~f:(fun opcode -> instr.:[6, 0] ==:. opcode) in
  let reg_if cond (hi, lo) = mux2 cond instr.:[hi, lo] (zero 5) in
  let rd =
    reg_if (kind.op |: kind.op_imm |: kind.load |: kind.jal |: kind.jalr |: kind.lui |: kind.auipc) (11, 7)
  in
  let rs1 =
    reg_if (kind.op |: kind.op_imm |: kind.load |: kind.store |: kind.branch |: kind.jalr) (19, 15)
  in
  let rs2 = reg_if (kind.op |: kind.store |: kind.branch) (24, 20) in
  let funct3 = instr.:[14, 12] in
  let imm =
    let sext x = sresize x 32 in
    mux2 kind.store (sext (instr.:[31, 25] @: instr.:[11, 7]))
    @@ mux2 kind.branch (sext (instr.:[31, 31] @: instr.:[7, 7] @: instr.:[30, 25] @: instr.:[11, 8] @: gnd))
    @@ mux2 (kind.lui |: kind.auipc) (instr.:[31, 12] @: zero 12)
    @@ mux2 kind.jal (sext (instr.:[31, 31] @: instr.:[19, 12] @: instr.:[20, 20] @: instr.:[30, 21] @: gnd))
    @@ sext instr.:[31, 20]
  in
  (* The register file, read with the raw fields (rs1/rs2 above are for hazards and forwarding). *)
  let raw_rs1, raw_rs2 = instr.:[19, 15], instr.:[24, 20] in
  let regs =
    multiport_memory 32
      ~write_ports:
        [| { write_clock = i.clk
           ; write_address = wb.value.rd
           ; write_enable = wb_writes
           ; write_data = wb.value.result
           }
        |]
      ~read_addresses:[| raw_rs1; raw_rs2 |]
  in
  (* The register file is write-through: ID sees the value WB is writing. *)
  let read r q = mux2 (r ==:. 0) (zero 32) (mux2 (wb_writes &: (wb.value.rd ==: r)) wb.value.result q) in
  let decoded =
    { With_valid.valid = id.valid
    ; value =
        { Decoded.pc = id.value.pc
        ; kind
        ; funct3
        ; alt = instr.:[30, 30] &: (kind.op |: (funct3 ==:. 0b101))
        ; imm
        ; rd
        ; rs1
        ; rs2
        ; rs1_val = read raw_rs1 regs.(0)
        ; rs2_val = read raw_rs2 regs.(1)
        }
    }
  in
  let e = ex.value in
  let stall = id.valid &: ex.valid &: e.kind.load &: (e.rd <>:. 0) &: ((rs1 ==: e.rd) |: (rs2 ==: e.rd)) in
  (* EX: operands from MEM, else WB, else as read in ID. *)
  let forward r v =
    let from valid rd = valid &: (rd ==: r) &: (r <>:. 0) in
    mux2 (from mem.valid mem.value.rd) mem.value.result (mux2 (from wb.valid wb.value.rd) wb.value.result v)
  in
  let a = forward e.rs1 e.rs1_val in
  let b = forward e.rs2 e.rs2_val in
  let op_b = mux2 e.kind.op b e.imm in
  let shift f = log_shift f a op_b.:[4, 0] in
  let alu =
    mux e.funct3
      [ mux2 e.alt (a -: op_b) (a +: op_b)
      ; shift sll
      ; uresize (a <+ op_b) 32
      ; uresize (a <: op_b) 32
      ; a ^: op_b
      ; mux2 e.alt (shift sra) (shift srl)
      ; a |: op_b
      ; a &: op_b
      ]
  in
  let taken = mux e.funct3 [ a ==: b; a <>: b; gnd; gnd; a <+ b; a >=+ b; a <: b; a >=: b ] in
  let redirect = ex.valid &: (e.kind.jal |: e.kind.jalr |: (e.kind.branch &: taken)) in
  let addr = a +: e.imm in
  let pc_imm = e.pc +: e.imm in
  let target = mux2 e.kind.jalr (addr.:[31, 1] @: gnd) pc_imm in
  let result =
    mux2 (e.kind.load |: e.kind.store) addr
    @@ mux2 (e.kind.jal |: e.kind.jalr) (e.pc +:. 4)
    @@ mux2 e.kind.lui e.imm
    @@ mux2 e.kind.auipc pc_imm alu
  in
  (* MEM *)
  let m = mem.value in
  let lane = m.result.:[1, 0] in
  let word = log_shift srl i.dmem_rdata (lane @: zero 3) in
  let load_data =
    mux m.funct3
      [ sresize word.:[7, 0] 32
      ; sresize word.:[15, 0] 32
      ; word
      ; word
      ; uresize word.:[7, 0] 32
      ; uresize word.:[15, 0] 32
      ; word
      ]
  in
  let size = m.funct3.:[1, 0] in
  let wstrb =
    mux size [ binary_to_onehot lane; mux lane.:[1, 1] [ of_int ~width:4 0b0011; of_int ~width:4 0b1100 ]; ones 4 ]
  in
  (* Registers *)
  pc <== reg spec_clear ~enable:~:stall (mux2 redirect target (pc +:. 4));
  (* ID's payload holds on a redirect too. *)
  Id.Of_signal.assign id
    { valid = reg spec_clear ~enable:~:stall ~:redirect
    ; value = Fetched.Of_signal.reg ~enable:~:(stall |: redirect) spec { pc; instr = i.imem_data }
    };
  Ex.Of_signal.assign ex (pipe Decoded.Of_signal.reg { decoded with valid = decoded.valid &: ~:(redirect |: stall) });
  Mem.Of_signal.assign mem
    (pipe Executed.Of_signal.reg
       { valid = ex.valid
       ; value = { rd = e.rd; load = e.kind.load; store = e.kind.store; funct3 = e.funct3; result; store_data = b }
       });
  Wb.Of_signal.assign wb
    (pipe Written.Of_signal.reg { valid = mem.valid; value = { rd = m.rd; result = mux2 m.load load_data m.result } });
  { O.imem_addr = pc
  ; dmem_addr = m.result
  ; dmem_wstrb = mux2 (mem.valid &: m.store) wstrb (zero 4)
  ; dmem_wdata = mux size [ repeat m.store_data.:[7, 0] 4; repeat m.store_data.:[15, 0] 2; m.store_data ]
  }
  (* END-CORE *)
(* END-COMPONENT *)

let () =
  let module Circuit = Circuit.With_interface (I) (O) in
  Rtl.print Verilog (Circuit.create_exn ~name:"riscv_dut" create)

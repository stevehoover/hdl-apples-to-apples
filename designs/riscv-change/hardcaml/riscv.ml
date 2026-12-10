(* The five-stage pipelined RV32I core with Zba and Zbb and data-memory wait states (../SPEC.md) in Hardcaml, for any
   register count. Prints the Verilog of RV32E's. *)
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
    ; dmem_ready : 'a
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

(* Variants of OP and of OP-IMM's shifts (funct3 001 and 101), one-hot, with their funct7s (funct3 then selects the
   operation; base RV32I's funct7 is 0). *)
module Funct7 = struct
  type 'a t =
    { alt : 'a (* sub, sra(i); andn, orn, xnor (and, or, xor with the operand inverted) *)
    ; shadd : 'a (* sh1add, sh2add, sh3add *)
    ; minmax : 'a
    ; zext : 'a (* zext.h *)
    ; rot : 'a (* rol, ror(i); in OP-IMM's funct3 001, clz, ctz, cpop, sext.b, sext.h (rs2 selects) *)
    ; orc : 'a (* orc.b *)
    ; rev8 : 'a
    }
  [@@deriving hardcaml]

  let codes =
    { alt = 0b0100000
    ; shadd = 0b0010000
    ; minmax = 0b0000101
    ; zext = 0b0000100
    ; rot = 0b0110000
    ; orc = 0b0010100
    ; rev8 = 0b0110100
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

(* The core, for a register file of Config.nregs registers (32 for RV32I, 16 for RV32E); register indices are
   $clog2(nregs) bits. *)
module Make (Config : sig
    val nregs : int
  end) =
struct
  let reg_bits = Int.ceil_log2 Config.nregs

  module Decoded = struct
    (* Registers the instruction doesn't read (rs1, rs2) or write (rd) are 0. *)
    type 'a t =
      { pc : 'a [@bits 32]
      ; kind : 'a Kind.t
      ; funct3 : 'a [@bits 3]
      ; funct7 : 'a Funct7.t
      ; imm : 'a [@bits 32]
      ; rd : 'a [@bits reg_bits]
      ; rs1 : 'a [@bits reg_bits]
      ; rs2 : 'a [@bits reg_bits]
      ; rs1_val : 'a [@bits 32]
      ; rs2_val : 'a [@bits 32]
      }
    [@@deriving hardcaml]
  end

  module Executed = struct
    type 'a t =
      { rd : 'a [@bits reg_bits]
      ; load : 'a
      ; store : 'a
      ; funct3 : 'a [@bits 3]
      ; result : 'a [@bits 32] (* The ALU result, link address or memory address. *)
      ; store_data : 'a [@bits 32]
      ; jumps : 'a (* A taken branch, JAL or JALR, redirecting fetch from MEM to target. *)
      ; target : 'a [@bits 32]
      }
    [@@deriving hardcaml]
  end

  module Written = struct
    type 'a t =
      { rd : 'a [@bits reg_bits]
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
    (* Register outputs are read before their inputs are computed, so they're wires, assigned at the end. *)
    let pc = wire 32 in
    let id = Id.Of_signal.wires () in
    let ex = Ex.Of_signal.wires () in
    let mem = Mem.Of_signal.wires () in
    let wb = Wb.Of_signal.wires () in
    (* The whole pipeline holds while a load or store in MEM waits for dmem_ready: every register's enable. *)
    let hold = mem.valid &: (mem.value.load |: mem.value.store) &: ~:(i.dmem_ready) in
    let spec = Reg_spec.create ~clock:i.clk () |> Reg_spec.override ~global_enable:~:hold in
    let spec_clear = Reg_spec.create ~clock:i.clk ~clear:i.reset () |> Reg_spec.override ~global_enable:~:hold in
    (* A pipeline register: only the valid bit is reset (a bubble's payload is don't-care). *)
    let pipe (type v) (reg_value : ?enable:t -> Reg_spec.t -> v -> v) (x : (t, v) With_valid.t2) =
      { With_valid.valid = reg spec_clear x.valid; value = reg_value spec x.value }
    in
    let wb_writes = wb.valid &: (wb.value.rd <>:. 0) in
    (* ID *)
    let instr = id.value.instr in
    let kind = Kind.map Kind.opcodes ~f:(fun opcode -> instr.:[6, 0] ==:. opcode) in
    let field lo = instr.:[lo + reg_bits - 1, lo] in
    let reg_if cond lo = mux2 cond (field lo) (zero reg_bits) in
    let rd =
      reg_if (kind.op |: kind.op_imm |: kind.load |: kind.jal |: kind.jalr |: kind.lui |: kind.auipc) 7
    in
    let rs1 =
      reg_if (kind.op |: kind.op_imm |: kind.load |: kind.store |: kind.branch |: kind.jalr) 15
    in
    let rs2 = reg_if (kind.op |: kind.store |: kind.branch) 20 in
    let funct3 = instr.:[14, 12] in
    let has_funct7 = kind.op |: (kind.op_imm &: (funct3.:[1, 0] ==:. 0b01)) in
    let imm =
      let sext x = sresize x 32 in
      mux2 kind.store (sext (instr.:[31, 25] @: instr.:[11, 7]))
      @@ mux2 kind.branch (sext (instr.:[31, 31] @: instr.:[7, 7] @: instr.:[30, 25] @: instr.:[11, 8] @: gnd))
      @@ mux2 (kind.lui |: kind.auipc) (instr.:[31, 12] @: zero 12)
      @@ mux2 kind.jal (sext (instr.:[31, 31] @: instr.:[19, 12] @: instr.:[20, 20] @: instr.:[30, 21] @: gnd))
      @@ sext instr.:[31, 20]
    in
    (* The register file, read with the raw fields (rs1/rs2 above are for hazards and forwarding). *)
    let raw_rs1, raw_rs2 = field 15, field 20 in
    let regs =
      multiport_memory Config.nregs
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
          ; funct7 = Funct7.map Funct7.codes ~f:(fun code -> has_funct7 &: (instr.:[31, 25] ==:. code))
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
    (* ID waits for any result of the instruction in EX (there's no forwarding from MEM). *)
    let stall = id.valid &: ex.valid &: (e.rd <>:. 0) &: ((rs1 ==: e.rd) |: (rs2 ==: e.rd)) in
    (* EX: operands from WB, else as read in ID. *)
    let forward r v = mux2 (wb_writes &: (wb.value.rd ==: r)) wb.value.result v in
    let a = forward e.rs1 e.rs1_val in
    let b = forward e.rs2 e.rs2_val in
    let op_b = mux2 e.kind.op b e.imm in
    let f7 = e.funct7 in
    let shift f = log_shift f a op_b.:[4, 0] in
    let logic_b = mux2 f7.alt ~:op_b op_b in
    let sh_add n = sll a n +: op_b in
    let count f = uresize (f a) 32 in
    (* clz, ctz, cpop, sext.b, sext.h, by rs2 (the immediate's low bits). *)
    let unary =
      mux2 e.imm.:[2, 2]
        (mux2 e.imm.:[0, 0] (sresize a.:[15, 0] 32) (sresize a.:[7, 0] 32))
        (mux e.imm.:[1, 0] [ count leading_zeros; count trailing_zeros; count popcount ])
    in
    let bytes = split_msb ~part_width:8 a in
    let alu =
      mux e.funct3
        [ mux2 f7.alt (a -: op_b) (a +: op_b)
        ; mux2 (f7.rot &: e.kind.op) (shift rotl) @@ mux2 f7.rot unary @@ shift sll
        ; mux2 f7.shadd (sh_add 1) (uresize (a <+ op_b) 32)
        ; uresize (a <: op_b) 32
        ; mux2 f7.minmax (mux2 (a <+ op_b) a op_b)
          @@ mux2 f7.shadd (sh_add 2)
          @@ mux2 f7.zext (uresize a.:[15, 0] 32)
          @@ (a ^: logic_b)
        ; mux2 f7.minmax (mux2 (a <: op_b) a op_b)
          @@ mux2 f7.rot (shift rotr)
          @@ mux2 f7.orc (concat_msb (List.map bytes ~f:(fun byte -> repeat (byte <>:. 0) 8)))
          @@ mux2 f7.rev8 (concat_lsb bytes)
          @@ mux2 f7.alt (shift sra) (shift srl)
        ; mux2 f7.minmax (mux2 (a <+ op_b) op_b a) @@ mux2 f7.shadd (sh_add 3) (a |: logic_b)
        ; mux2 f7.minmax (mux2 (a <: op_b) op_b a) (a &: logic_b)
        ]
    in
    let taken = mux e.funct3 [ a ==: b; a <>: b; gnd; gnd; a <+ b; a >=+ b; a <: b; a >=: b ] in
    let jumps = e.kind.jal |: e.kind.jalr |: (e.kind.branch &: taken) in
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
    let redirect = mem.valid &: m.jumps in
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
    (* Registers. A redirect squashes IF, ID and EX, overriding a stall; ID's payload holds on either. *)
    pc <== reg spec_clear ~enable:(redirect |: ~:stall) (mux2 redirect m.target (pc +:. 4));
    Id.Of_signal.assign id
      { valid = reg spec_clear ~enable:(redirect |: ~:stall) ~:redirect
      ; value = Fetched.Of_signal.reg ~enable:~:(stall |: redirect) spec { pc; instr = i.imem_data }
      };
    Ex.Of_signal.assign ex (pipe Decoded.Of_signal.reg { decoded with valid = decoded.valid &: ~:(redirect |: stall) });
    Mem.Of_signal.assign mem
      (pipe Executed.Of_signal.reg
         { valid = ex.valid &: ~:redirect
         ; value =
             { rd = e.rd
             ; load = e.kind.load
             ; store = e.kind.store
             ; funct3 = e.funct3
             ; result
             ; store_data = b
             ; jumps
             ; target
             }
         });
    Wb.Of_signal.assign wb
      (pipe Written.Of_signal.reg { valid = mem.valid; value = { rd = m.rd; result = mux2 m.load load_data m.result } });
    { O.imem_addr = pc
    ; dmem_addr = m.result
    ; dmem_wstrb = mux2 (mem.valid &: m.store) wstrb (zero 4)
    ; dmem_wdata = mux size [ repeat m.store_data.:[7, 0] 4; repeat m.store_data.:[15, 0] 2; m.store_data ]
    }
    (* END-CORE *)
end
(* END-COMPONENT *)

let () =
  let module Rv32e = Make (struct
      let nregs = 16
    end)
  in
  let module Circuit = Circuit.With_interface (I) (O) in
  Rtl.print Verilog (Circuit.create_exn ~name:"riscv_dut" Rv32e.create)

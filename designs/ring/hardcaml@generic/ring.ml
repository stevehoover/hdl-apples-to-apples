(* The ring (../SPEC.md) in Hardcaml, generic in its payload (the @generic variant), instantiated with the spec's
   payload in the testbench's module, whose Verilog it prints. *)
(* BEGIN-COMPONENT *)
open! Core
open Hardcaml
open Signal

(* An [n]-stop ring carrying payloads of any interface (record of signals) [Payload]. *)
module Make (Config : sig val n : int end) (Payload : Interface.S) = struct
  let n = Config.n

  (* BEGIN-CORE *)
  module Packet = struct
    type 'a t = { dest : 'a [@bits Int.ceil_log2 n]; data : 'a Payload.t } [@@deriving hardcaml]
  end
  (* END-CORE *)

  module I = struct
    type 'a t =
      { clock : 'a
      ; clear : 'a
      ; in_valid : 'a array [@length n]
      ; in_pkt : 'a Packet.t array [@length n] [@rtlprefix "in_"]
      }
    [@@deriving hardcaml]
  end

  module O = struct
    type 'a t =
      { in_ready : 'a array [@length n]
      ; out_valid : 'a array [@length n]
      ; out_data : 'a Payload.t array [@length n] [@rtlprefix "out_"]
      }
    [@@deriving hardcaml]
  end

  let create (i : _ I.t) : _ O.t =
    (* BEGIN-CORE *)
    let spec = Reg_spec.create ~clock:i.clock () in
    let spec_clear = Reg_spec.create ~clock:i.clock ~clear:i.clear () in  (* Only valid bits are cleared. *)
    (* The ring registers written by each stop, for the next (wires, to close the loop). *)
    let ring_valid = Array.init n ~f:(fun _ -> wire 1) in
    let ring_pkt = Array.init n ~f:(fun _ -> Packet.Of_signal.wires ()) in
    let stop s =
      let u = (s + n - 1) % n in
      let up = ring_valid.(u) in
      let pkt = Packet.Of_signal.mux2 up ring_pkt.(u) i.in_pkt.(s) in
      let valid = up |: i.in_valid.(s) in
      let exit = valid &: (pkt.dest ==:. s) in
      ring_valid.(s) <== reg spec_clear (valid &: ~:exit);
      Packet.Of_signal.assign ring_pkt.(s) (Packet.Of_signal.reg spec pkt);
      ~:up, exit, pkt.data
    in
    let stops = Array.init n ~f:stop in
    (* END-CORE *)
    { O.in_ready = Array.map stops ~f:(fun (r, _, _) -> r)
    ; out_valid = Array.map stops ~f:(fun (_, v, _) -> v)
    ; out_data = Array.map stops ~f:(fun (_, _, d) -> d)
    }
end
(* END-COMPONENT *)

(* The spec's 16-bit payload. *)
module Data = struct
  type 'a t = { data : 'a [@bits 16] } [@@deriving hardcaml]
end

module Ring = Make (struct let n = 4 end) (Data)

(* The testbench's module: flat ports, stop i's in the ith field. *)
module Dut_i = struct
  type 'a t =
    { clk : 'a
    ; reset : 'a
    ; in_valid : 'a [@bits 4]
    ; in_dest : 'a [@bits 8]
    ; in_data : 'a [@bits 64]
    }
  [@@deriving hardcaml]
end

module Dut_o = struct
  type 'a t =
    { in_ready : 'a [@bits 4]
    ; out_valid : 'a [@bits 4]
    ; out_data : 'a [@bits 64]
    }
  [@@deriving hardcaml]
end

let dut (i : _ Dut_i.t) : _ Dut_o.t =
  let split width x = Array.of_list (split_lsb ~part_width:width x) in
  let o =
    Ring.create
      { Ring.I.clock = i.clk
      ; clear = i.reset
      ; in_valid = split 1 i.in_valid
      ; in_pkt =
          Array.map2_exn (split 2 i.in_dest) (split 16 i.in_data) ~f:(fun dest data ->
            { Ring.Packet.dest; data = { Data.data } })
      }
  in
  let flat a = concat_lsb (Array.to_list a) in
  { Dut_o.in_ready = flat o.in_ready
  ; out_valid = flat o.out_valid
  ; out_data = flat (Array.map o.out_data ~f:(fun p -> p.Data.data))
  }

let () =
  let module Circuit = Circuit.With_interface (Dut_i) (Dut_o) in
  Rtl.print Verilog (Circuit.create_exn ~name:"ring_dut" dut)

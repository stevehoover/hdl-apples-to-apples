(* core_jpeg's two 1-D IDCTs (../SPEC.md) in Hardcaml: one functor, [Make], applied to each module's [Config] (an
   OCaml module: the usual way to parameterize a Hardcaml design whose interface depends on a parameter). The input
   width sizes the interface's data fields; the output shift and the output index's transposition (a function on the
   running count: [Fn.id] for x, a rotation swapping the halves for y) are elaboration-time values the OCaml code
   uses while building the circuit. Each application is elaborated into its own flat module, named by
   [Circuit.create_exn ~name]; the interfaces' fields, with the suffixes their derivers add, are the ports. Prints
   both modules' Verilog. *)
(* BEGIN-COMPONENT *)
open! Core
open Hardcaml
open Signal

module type Config = sig
  val input_width : int
  val out_shift : int
  val out_index : Signal.t -> Signal.t
end

module Make (Config : Config) = struct
  module I = struct
    type 'a t =
      { clk : 'a
      ; rst : 'a
      ; img_start : 'a
      ; img_end : 'a
      ; inport_valid : 'a
      ; inport_data0 : 'a [@bits Config.input_width]
      ; inport_data1 : 'a [@bits Config.input_width]
      ; inport_data2 : 'a [@bits Config.input_width]
      ; inport_data3 : 'a [@bits Config.input_width]
      ; inport_idx : 'a [@bits 3]
      }
    [@@deriving hardcaml ~rtlsuffix:"_i"]
  end

  module O = struct
    type 'a t =
      { outport_valid : 'a
      ; outport_data : 'a [@bits 32]
      ; outport_idx : 'a [@bits 6]
      }
    [@@deriving hardcaml ~rtlsuffix:"_o"]
  end

  let create (i : _ I.t) : _ O.t =
    (* BEGIN-CORE *)
    let open Always in
    let spec = Reg_spec.create ~clock:i.clk () in (* For the datapath, not reset. *)
    let spec_clear = Reg_spec.create ~clock:i.clk ~clear:i.rst () in
    let reg32 () = Variable.reg spec ~width:32 in
    let cosine k = (* cos(k pi/16) x 4096 *)
      of_int ~width:32 (Float.iround_nearest_exn (4096. *. Float.cos (Float.of_int k *. Float.pi /. 16.)))
    in
    (* The even part's sum or difference (i0) and the five multipliers' operands (a value and a cosine), as the
       input index selects; the products, two cycles later. *)
    let ext x = sresize x 32 in
    let a, b, c, d = ext i.inport_data0, ext i.inport_data1, ext i.inport_data2, ext i.inport_data3 in
    let i0 = reg32 () in
    let operands = Array.init 5 ~f:(fun _ -> reg32 (), reg32 ()) in
    let load m x k = [ fst operands.(m) <-- x; snd operands.(m) <-- cosine k ] in
    let m = Array.map operands ~f:(fun (x, cos) -> pipeline spec ~n:2 (sel_bottom (x.value *+ cos.value) 32)) in
    let idx2 = pipeline spec ~n:3 i.inport_idx in
    let idx3 = reg spec idx2 in
    let valid3 = pipeline spec_clear ~n:4 i.inport_valid in
    (* The butterflies, on the products of the input index three cycles earlier. *)
    let t0, t1, t2, t3, t4, t5, t6 = reg32 (), reg32 (), reg32 (), reg32 (), reg32 (), reg32 (), reg32 () in
    let t7, s5, s6, s7, t65, t56 = reg32 (), reg32 (), reg32 (), reg32 (), reg32 (), reg32 () in
    let by_sqrt2 x = (* x * 181 / 256, rounding towards 0 *)
      let p = sel_bottom (x *+ of_int ~width:32 181) 32 in
      sra (p +: mux2 (msb p) (of_int ~width:32 255) (zero 32)) 8
    in
    (* The row's eight results, sums and differences of the butterflies' outputs (result 7 held until the previous
       row's has been sent), sent one per cycle. *)
    let results = Array.init 8 ~f:(fun _ -> reg32 ()) in
    let r7 = reg32 () in
    let xs, ys = [ t0; t1; t2; t3 ], [ t7; s6; s5; t4 ] in
    let sum f = List.map2_exn xs ys ~f:(fun x y -> sra (f x.value y.value) Config.out_shift) in
    let row = Array.of_list (sum ( +: ) @ List.rev (sum ( -: ))) in
    let update ks = List.map ks ~f:(fun k -> results.(k) <-- row.(k)) in
    let pending = Variable.reg spec_clear ~width:7 in
    let ptr = Variable.reg spec_clear ~width:6 in
    let sent = msb pending.value in
    let cases l = List.map l ~f:(fun (k, s) -> of_int ~width:3 k, s) in
    compile
      [ switch i.inport_idx
          (cases
             ([ 0, (i0 <-- a +: c) :: load 0 b 2 @ load 1 d 6
              ; 1, load 0 a 1 @ load 1 d 7 @ load 2 c 5 @ load 3 b 3 @ load 4 i0.value 4
              ; 2, [ i0 <-- a -: c ]
              ; 5, load 0 b 6 @ load 1 d 2 @ load 4 i0.value 4
              ]
              @ List.map [ 3; 4 ] ~f:(fun k -> k, load 0 a 7 @ load 1 d 1 @ load 2 c 3 @ load 3 b 5)))
      ; switch idx2
          (cases
             [ 0, [ t3 <-- m.(0) +: m.(1) ] (* s3 *)
             ; 1, [ s7 <-- m.(0) +: m.(1); s6 <-- m.(2) +: m.(3); t0 <-- m.(4) ] (* s0 *)
             ; 2, [ t0 <-- t0.value +: t3.value; t3 <-- t0.value -: t3.value; t7 <-- s6.value +: s7.value ]
             ; 3, [ t4 <-- m.(0) -: m.(1) +: (m.(2) -: m.(3)) ]
             ; 4, [ t0 <-- m.(0) -: m.(1); s5 <-- m.(2) -: m.(3) ] (* s4 *)
             ; ( 5
               , [ t3 <-- m.(0) -: m.(1) (* s2 *)
                 ; t4 <-- m.(4) (* s1 *)
                 ; t5 <-- t0.value -: s5.value
                 ; t6 <-- s7.value -: s6.value
                 ] )
             ; ( 6
               , [ t1 <-- t4.value +: t3.value
                 ; t2 <-- t4.value -: t3.value
                 ; t65 <-- t6.value -: t5.value
                 ; t56 <-- t5.value +: t6.value
                 ] )
             ; 7, [ s5 <-- by_sqrt2 t65.value; s6 <-- by_sqrt2 t56.value ]
             ])
      ; when_ valid3
          [ switch idx3
              (cases
                 [ 3, (r7 <-- row.(7)) :: update [ 0; 3; 4 ]
                 ; 6, [ results.(7) <-- r7.value ]
                 ; 7, update [ 1; 2; 5; 6 ]
                 ])
          ]
      ; if_ i.img_start
          [ pending <--. 0; ptr <--. 0 ]
          [ pending <-- lsbs pending.value @: valid3; when_ sent [ ptr <-- ptr.value +:. 1 ] ]
      ];
    { O.outport_valid = sent
    ; outport_data = mux (sel_bottom ptr.value 3) (Array.to_list (Array.map results ~f:(fun r -> r.value)))
    ; outport_idx = Config.out_index ptr.value
    }
  (* END-CORE *)
end
(* END-COMPONENT *)

module X = Make (struct
  let input_width = 16
  let out_shift = 11
  let out_index = Fn.id
end)

module Y = Make (struct
  let input_width = 32
  let out_shift = 15
  let out_index p = rotl p 3
end)

let () =
  let module X_circuit = Circuit.With_interface (X.I) (X.O) in
  let module Y_circuit = Circuit.With_interface (Y.I) (Y.O) in
  Rtl.print Verilog (X_circuit.create_exn ~name:"jpeg_idct_x" X.create);
  Rtl.print Verilog (Y_circuit.create_exn ~name:"jpeg_idct_y" Y.create)

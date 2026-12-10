(* core_jpeg's jpeg_dqt: the quantization tables (DQT segments' bodies, written into a 4 x 64-byte RAM) and a
   two-stage pipeline that dequantizes each coefficient (times its table's entry, read from the RAM in the first
   stage) and moves it from zig-zag order to its row-major position in the block. *)
(* BEGIN-COMPONENT *)
open! Core
open Hardcaml
open Signal

(* BEGIN-CORE *)
(* Zig-zag order (T.81 Figure 5): the k-th coefficient's row-major position is the k-th. The scan runs along the
   anti-diagonals (row + column = d), down-left on odd ones and up-right on even ones. *)
let zigzag =
  List.concat_map (List.range 0 15) ~f:(fun d ->
    List.filter_map (List.range 0 8) ~f:(fun i ->
      Option.some_if (d - i >= 0 && d - i < 8) (if d % 2 = 1 then (i * 8) + d - i else ((d - i) * 8) + i)))
  |> List.map ~f:(of_int ~width:6)

(* BEGIN-STITCH *)
(* [coeffs]: in zig-zag order. [accept]: the IDCT can take a block. The tables come from [img.dqt_cfg]: DQT
   segments' bodies (per table, its number then 64 entries). Returns whether a block may start (the IDCT can take it
   and no block end is in flight) and the dequantized coefficients, in row-major order. *)
let create ~clock ~rst ~(img : _ Jpeg_input.O.t) ~(coeffs : Jpeg_mcu_proc.coeffs) ~accept =
  (* END-STITCH *)
  let open Always in
  let spec = Reg_spec.create ~clock () in
  let spec_rst = Reg_spec.create ~clock ~clear:rst () in
  (* The tables: a segment's bytes are numbered from its first table's number (FF), as the original does, so that a
     second table in the same segment overwrites the first's. *)
  let cfg = img.dqt_cfg in
  let cfg_idx = Variable.reg (Reg_spec.override spec_rst ~clear_to:(ones 8)) ~width:8 in
  let cfg_table = Variable.reg spec ~width:2 in
  let number = cfg_idx.value ==:. 0xff in
  compile
    [ when_ cfg.valid
        [ cfg_idx <-- mux2 cfg.last (ones 8) (cfg_idx.value +:. 1); when_ number [ cfg_table <-- cfg.data.:[1, 0] ] ]
    ];
  (* Stage 1: the coefficient, and its table's entry (by its block's kind: Y, Cb or Cr; end-of-image blocks use table
     0) read from the RAM. Stage 2: the dequantized coefficient at its position. *)
  let kind = (Jpeg_output.Block_id.Of_signal.unpack coeffs.id).kind in
  let table = mux kind [ img.img_dqt_table_y; img.img_dqt_table_cb; img.img_dqt_table_cr; zero 2 ] in
  let entry =
    ram_rbw 256
      ~write_port:
        { write_clock = clock; write_address = cfg_table.value @: cfg_idx.value.:[5, 0]
        ; write_enable = cfg.valid &: ~:number; write_data = cfg.data }
      ~read_port:{ read_clock = clock; read_address = table @: coeffs.idx; read_enable = coeffs.valid }
  in
  let stage1 = reg spec ~enable:coeffs.valid in
  let valid1 = reg spec_rst (coeffs.valid &: ~:(img.img_start)) in
  let stage2 = reg spec ~enable:valid1 in
  let eob1 = reg spec_rst coeffs.eob in
  let eob2 = reg spec_rst eob1 in
  ( accept &: ~:eob1 &: ~:eob2
  , { Jpeg_mcu_proc.valid = reg spec_rst (valid1 &: ~:(img.img_start))
    ; data = stage2 (stage1 coeffs.data *: entry).:[15, 0]
    ; idx = stage2 (mux (stage1 coeffs.idx) zigzag)
    ; id = stage2 (stage1 coeffs.id)
    ; eob = eob2
    } )
(* END-CORE *)
(* END-COMPONENT *)

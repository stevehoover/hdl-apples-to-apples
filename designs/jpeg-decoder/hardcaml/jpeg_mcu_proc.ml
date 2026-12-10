(* core_jpeg's jpeg_mcu_proc and jpeg_mcu_id: Huffman decoding of the scan, block by block, from the bit buffer. A
   block starts when the dequantizer has space for it; then for each code: fetch (the bit buffer's next 32 bits), look
   the code up in its table (Jpeg_dht, a cycle), and output its coefficient, popping the code and the coefficient's
   bits. The first code is the DC difference from the component's previous DC; the rest are AC coefficients after runs
   of zeros, to the end of the block. [block_ids] gives each block's id; after the image's last block, end-of-image
   blocks follow. *)
(* BEGIN-COMPONENT *)
open! Core
open Hardcaml
open Signal

(* BEGIN-CORE *)
let monochrome, ycbcr444, ycbcr420 = Jpeg_input.(monochrome, ycbcr444, ycbcr420)
let kind_y, kind_cb, kind_cr, kind_eoi = Jpeg_output.(kind_y, kind_cb, kind_cr, kind_eoi)

(* The kind (Y, Cb, Cr) and position of each block, in the scan's order of blocks within MCUs (monochrome: Y; 4:4:4:
   Y Cb Cr; 4:2:0: four Y blocks, a 2x2 square, then Cb and Cr), and the end of the image: the block after the last
   row's last MCU, for which it reports an end-of-image block. Returns the block's id and the end of the image. *)
(* BEGIN-STITCH *)
let block_ids ~clock ~clear ~(img : _ Jpeg_input.O.t) ~start ~ended =
  (* END-STITCH *)
  let open Always in
  let reg width = Variable.reg (Reg_spec.create ~clock ~clear ()) ~width in
  let mode m = img.img_mode ==:. m in
  (* The block's kind, and in 4:2:0 its index in the MCU (0-3: Y, 4: Cb, 5: Cr). *)
  let kind = reg 2 in
  let mcu_idx = reg 3 in
  let is k = kind.value ==:. k in
  (* The block's position. Monochrome and 4:4:4 step a block at a time (at the end of an MCU's last block); 4:2:0
     places each Y block in its MCU's 2x2 square as it starts, from y_count (the Y blocks started in the MCU row,
     four per MCU) and mcu_row (the MCU row's top block row). The image ends at the end of the last block row (in
     4:2:0, as the last MCU's Cr block starts). *)
  let block_x, block_y, y_count, mcu_row = reg 16, reg 16, reg 16, reg 16 in
  let end_of_image = reg 1 in
  let blocks_x = srl (img.img_width +:. 7) 3 in (* Blocks across. *)
  let next_x = block_x.value +:. 1 in
  let y_next = y_count.value +:. 1 in
  let row_end = next_x ==: blocks_x in
  let mcu_row_end = y_next ==: sll blocks_x 1 in
  let start_420 = start &: mode ycbcr420 in
  compile
    [ if_ (start &: end_of_image.value) [ kind <--. kind_eoi; mcu_idx <--. 0 ]
      @@ elif (mode monochrome) [ kind <--. kind_y ]
      @@ elif (mode ycbcr444 &: ended) [ kind <-- mux2 (is kind_cr) (of_int ~width:2 kind_y) (kind.value +:. 1) ]
      @@ [ when_ (mode ycbcr420 &: ended)
             [ mcu_idx <-- mux2 (mcu_idx.value ==:. 5) (zero 3) (mcu_idx.value +:. 1)
             ; kind
               <-- mux mcu_idx.value
                     (List.map ~f:(of_int ~width:2) [ kind_y; kind_y; kind_y; kind_cb; kind_cr; kind_y ])
             ]
         ]
    ; if_ (ended &: (mode monochrome |: (mode ycbcr444 &: is kind_cr)))
        [ block_x <-- mux2 row_end (zero 16) next_x
        ; when_ row_end [ block_y <-- block_y.value +:. 1 ]
        ; when_ (img.img_end &: row_end) [ end_of_image <--. 1 ]
        ]
      @@ elif (start_420 &: is kind_y)
           [ block_x <-- uresize (drop_bottom y_count.value 2 @: mcu_idx.value.:(0)) 16
           ; block_y <-- mcu_row.value +: uresize mcu_idx.value.:(1) 16
           ; when_ (mcu_idx.value <:. 4)
               [ y_count <-- mux2 mcu_row_end (zero 16) y_next
               ; when_ mcu_row_end [ mcu_row <-- mcu_row.value +:. 2 ]
               ]
           ]
      @@ [ when_ (start_420 &: is kind_cr &: img.img_end &: row_end) [ end_of_image <--. 1 ] ]
    ];
  { Jpeg_output.Block_id.x = block_x.value; y = block_y.value.:[13, 0]; kind = kind.value }, end_of_image.value

module State = struct
  type t =
    | Idle
    | Fetch
    | Lookup
    | Output
    | End_block
    | End_image
  [@@deriving sexp_of, compare, enumerate]
end

(* BEGIN-STITCH *)
(* A coefficient stream: a coefficient (valid) at its position in its block (here in zig-zag order), the block's id
   (Jpeg_output.Block_id, packed), and the block's end (with or without a coefficient). *)
type coeffs =
  { valid : Signal.t
  ; data : Signal.t
  ; idx : Signal.t
  ; id : Signal.t
  ; eob : Signal.t
  }

(* [space]: a block may start. Returns the bits to pop and the coefficients. *)
let create ~clock ~rst ~(img : _ Jpeg_input.O.t) ~(bits : Jpeg_bitbuffer.t) ~space =
  (* END-STITCH *)
  let open Always in
  let spec = Reg_spec.create ~clock () in
  let spec_rst = Reg_spec.create ~clock ~clear:rst () in
  let flush = rst |: img.img_start in
  let spec_flush = Reg_spec.create ~clock ~clear:flush () in
  let sm = State_machine.create (module State) spec_flush in
  let first = Variable.reg (Reg_spec.override spec_rst ~clear_to:vdd) ~width:1 in (* The next code is the DC's. *)
  let coeff_idx = Variable.reg spec_flush ~width:7 in (* 64 at the block's end. *)
  (* BEGIN-STITCH *)
  let start = wire 1 in
  let id, end_of_image = block_ids ~clock ~clear:flush ~img ~start ~ended:(sm.is End_block) in
  (* END-STITCH *)
  start <== (sm.is Idle &: space &: (end_of_image |: bits.valid));
  (* The lookup: the code's length and symbol (run of zeros [7:4], coefficient size in bits [3:0]), and the 16 bits
     after the code. *)
  (* BEGIN-STITCH *)
  let lookup_valid, lookup_width, lookup_value =
    Jpeg_dht.create ~clock ~rst ~req:(sm.is Fetch &: bits.valid) ~table:((id.kind <>:. kind_y) @: ~:(first.value))
      ~input:bits.bits.:[31, 16]
  in
  (* END-STITCH *)
  let width = Variable.reg spec ~width:5 in
  let symbol = Variable.reg spec ~width:8 in
  let rest = Variable.reg spec ~width:16 in
  let size = symbol.value.:[3, 0] in
  (* The coefficient: its size's bits, sign-extended as T.81 F.2.2.1's EXTEND does (a leading 0 is negative); a DC
     coefficient's added to its component's previous DC (reset at each image's start). *)
  let extend v n = mux2 (n <>:. 0 &: ~:(mux (n -:. 1) (bits_lsb v))) (v -: binary_to_onehot n +:. 1) v in
  let coeff = Variable.reg spec ~width:16 in
  let dc = Variable.reg spec ~width:16 in
  let dc_pred = List.init 3 ~f:(fun _ -> Variable.reg spec ~width:16) in
  let dc_idx = coeff_idx.value ==:. 0 in
  let value =
    extend (log_shift srl rest.value (of_int ~width:5 16 -: uresize size 5)) size
    +: mux2 dc_idx (mux id.kind (List.map dc_pred ~f:(fun p -> p.value))) (zero 16)
  in
  (* The sequence: a block's codes, or after the image's last block, end-of-image blocks (until the image ends). The
     coefficient index steps per code after the DC's, plus an AC code's run of zeros (ZRL, F0: 15 and its own step),
     or to 64 at an end of block (EOB, 00). *)
  let push = Variable.reg spec_rst ~width:1 in
  compile
    [ sm.switch
        [ Idle, [ first <--. 1; when_ start [ if_ end_of_image [ sm.set_next End_image ] [ sm.set_next Fetch ] ] ]
        ; ( Fetch
          , [ when_ (bits.valid &: ~:(first.value)) [ coeff_idx <-- coeff_idx.value +:. 1 ]
            ; if_ (coeff_idx.value >=:. 63) [ sm.set_next End_block ] [ when_ bits.valid [ sm.set_next Lookup ] ]
            ] )
        ; ( Lookup
          , [ when_ lookup_valid
                [ width <-- lookup_width
                ; symbol <-- lookup_value
                ; rest <-- (log_shift srl bits.bits (of_int ~width:5 16 -: lookup_width)).:[15, 0]
                ; sm.set_next Output
                ]
            ] )
        ; ( Output
          , [ first <--. 0
            ; coeff <-- value
            ; if_ dc_idx
                [ dc <-- value ]
                [ coeff_idx
                  <-- mux2 (symbol.value ==:. 0) (of_int ~width:7 64)
                        (coeff_idx.value +: uresize symbol.value.:[7, 4] 7)
                ]
            ; sm.set_next Fetch
            ] )
        ; ( End_block
          , [ coeff_idx <--. 0; sm.set_next Idle ]
            @ List.mapi dc_pred ~f:(fun k p -> when_ (id.kind ==:. k) [ p <-- dc.value ]) )
        ; End_image, [ unless img.img_end [ sm.set_next Idle ] ]
        ]
    ; when_ img.img_start (List.map dc_pred ~f:(fun p -> p <--. 0))
    ; push <-- (sm.is Output |: sm.is End_image) (* Output, the cycle after (an EOB code's: not valid). *)
    ];
  ( mux2 (sm.is Output) (uresize width.value 6 +: uresize size 6) (zero 6)
  , { valid = push.value &: (coeff_idx.value <:. 64)
    ; data = coeff.value
    ; idx = coeff_idx.value.:[5, 0]
    ; id = Jpeg_output.Block_id.Of_signal.pack id
    ; eob = sm.is End_block |: (sm.is End_image &: push.value)
    } )
(* END-CORE *)
(* END-COMPONENT *)

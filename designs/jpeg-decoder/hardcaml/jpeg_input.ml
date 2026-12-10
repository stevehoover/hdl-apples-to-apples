(* core_jpeg's jpeg_input (../../jpeg-input/SPEC.md) in Hardcaml: an Always state machine over the input byte stream.
   The interfaces' field names, with the suffixes (and, for the streams, the prefixes) their derivers add, are the
   ports. The jpeg-input design's (../../jpeg-input/hardcaml/), copied as a team reuses its own modules: only the
   code-tier markers differ (its interface is stitching here, as it's a sub-block of jpeg_core: METRICS.md "Code
   tiers"), and the main that printed it is gone. *)
(* BEGIN-COMPONENT *)
open! Core
open Hardcaml
open Signal

(* BEGIN-CORE *)
(* BEGIN-STITCH *)
module I = struct
  type 'a t =
    { clk : 'a
    ; rst : 'a
    ; inport_valid : 'a
    ; inport_data : 'a [@bits 32]
    ; inport_strb : 'a [@bits 4]
    ; inport_last : 'a
    ; dqt_cfg_accept : 'a
    ; dht_cfg_accept : 'a
    ; data_accept : 'a
    }
  [@@deriving hardcaml ~rtlsuffix:"_i"]
end

module Stream = struct
  type 'a t =
    { valid : 'a
    ; data : 'a [@bits 8]
    ; last : 'a
    }
  [@@deriving hardcaml]
end

module O = struct
  type 'a t =
    { inport_accept : 'a
    ; img_start : 'a
    ; img_end : 'a
    ; img_width : 'a [@bits 16]
    ; img_height : 'a [@bits 16]
    ; img_mode : 'a [@bits 2]
    ; img_dqt_table_y : 'a [@bits 2]
    ; img_dqt_table_cb : 'a [@bits 2]
    ; img_dqt_table_cr : 'a [@bits 2]
    ; dqt_cfg : 'a Stream.t
    ; dht_cfg : 'a Stream.t
    ; data : 'a Stream.t
    }
  [@@deriving hardcaml ~rtlsuffix:"_o" ~rtlmangle:true]
end
(* END-STITCH *)

module State = struct
  type t =
    | Idle
    | Active (* Between segments. *)
    | Length_high
    | Length_low
    | Body
    | Entropy (* After SOS's body. *)
  [@@deriving sexp_of, compare, enumerate]
end

(* Segments with a length: tables, the frame header (SOF0), the scan header (SOS), and those skipped. *)
module Segment = struct
  type t =
    | Dqt
    | Dht
    | Sof
    | Sos
    | Skip
  [@@deriving sexp_of, compare, enumerate]
end

(* img_mode_o's values. *)
let monochrome, ycbcr444, ycbcr420, unsupported = 0, 1, 2, 3

(* BEGIN-STITCH *)
let create (i : _ I.t) : _ O.t =
  (* END-STITCH *)
  let open Always in
  let spec = Reg_spec.create ~clock:i.clk ~clear:i.rst () in
  let reg ?(spec = spec) width = Variable.reg spec ~width in
  let sm = State_machine.create (module State) spec in
  let segment = State_machine.create (module Segment) spec in
  let in_body s = sm.is Body &: segment.is s in
  (* The input word's current byte, and the previous one (0 after a word with last). *)
  let lane = reg 2 in
  let prev = reg 8 in
  let strobed = i.inport_data &: concat_lsb (List.map (bits_lsb i.inport_strb) ~f:(fun b -> repeat b 8)) in
  let byte = mux lane.value (split_lsb ~part_width:8 strobed) in
  (* Markers *)
  let marker m = prev.value ==:. 0xff &: (byte ==:. m) in
  let marker_in lo hi = prev.value ==:. 0xff &: (byte >=:. lo) &: (byte <=:. hi) in
  let soi = marker 0xd8 in
  let eoi = marker 0xd9 in
  let pad = marker 0x00 in
  let sof0 = marker 0xc0 in
  let sos = marker 0xda in
  let starts =
    [ Segment.Dqt, marker 0xdb
    ; Dht, marker 0xc4
    ; Sof, sof0
    ; Sos, sos
    ; Skip, marker 0xc2 |: marker 0xdd |: marker 0xfe |: marker_in 0xd0 0xd7 |: marker_in 0xe0 0xef
    ]
  in
  let accept =
    mux2 (in_body Dqt) i.dqt_cfg_accept
      (mux2 (in_body Dht) i.dht_cfg_accept (mux2 (sm.is Entropy) (i.data_accept |: pad) vdd))
  in
  let taken = i.inport_valid &: accept in
  let length = reg 16 in (* In a body: the bytes left. *)
  (* The frame header, captured from SOF0's body by offset. *)
  let offset = reg 6 in
  let height = reg 16 in
  let width = reg 16 in
  let comps = reg 8 in
  let components = List.init 3 ~f:(fun _ -> reg 8, reg 2) in (* Sampling factors, quantization table. *)
  let mode = reg ~spec:(Reg_spec.override spec ~clear_to:(of_int ~width:2 unsupported)) 2 in
  let capture =
    [ 1, height <-- byte @: zero 8
    ; 2, height <-- height.value.:[15, 8] @: byte
    ; 3, width <-- byte @: zero 8
    ; 4, width <-- width.value.:[15, 8] @: byte
    ; 5, comps <-- byte
    ]
    @ List.concat_mapi components ~f:(fun c (factors, table) ->
      [ 7 + (3 * c), factors <-- byte; 8 + (3 * c), table <-- byte.:[1, 0] ])
  in
  let fields = [ height; width; comps ] @ List.concat_map components ~f:(fun (f, t) -> [ f; t ]) in
  let factors_are l =
    reduce ~f:( &: ) (List.map2_exn components l ~f:(fun (factors, _) v -> factors.value ==:. v))
  in
  (* Image start and end *)
  let started = reg 1 in
  let ended = reg ~spec:(Reg_spec.override spec ~clear_to:vdd) 1 in
  let img_end = ended.value |: (i.inport_valid &: eoi) in
  let soi_idle = sm.is Idle &: soi in
  (* Entropy-coded data, sent when the next byte shows it isn't EOI. *)
  let held_valid = reg 1 in
  let held = reg 8 in
  compile
    [ when_ taken
        [ lane <-- mux2 i.inport_last (zero 2) (lane.value +:. 1); prev <-- mux2 i.inport_last (zero 8) byte ]
    ; sm.switch
        [ Idle, [ when_ soi [ sm.set_next Active ] ]
        ; ( Active
          , when_ eoi [ sm.set_next Idle ]
            :: List.map starts ~f:(fun (s, m) -> when_ m [ segment.set_next s; sm.set_next Length_high ]) )
        ; Length_high, [ offset <--. 0; when_ i.inport_valid [ sm.set_next Length_low ] ]
        ; Length_low, [ when_ i.inport_valid [ length <-- uresize byte 16 -:. 2; sm.set_next Body ] ]
        ; ( Body
          , [ when_ (segment.is Sof)
                [ switch offset.value (List.map capture ~f:(fun (n, a) -> of_int ~width:6 n, [ a ])) ]
            ; when_ taken
                [ length <-- length.value -:. 1
                ; offset <-- offset.value +:. 1
                ; when_ (length.value <=:. 1)
                    [ if_ (segment.is Sos) [ sm.set_next Entropy ] [ sm.set_next Active ]
                    ; when_ (segment.is Sof &: ~:(i.inport_last))
                        [ when_ (comps.value ==:. 1) [ mode <--. monochrome ]
                        ; when_ (comps.value ==:. 3 &: factors_are [ 0x11; 0x11; 0x11 ]) [ mode <--. ycbcr444 ]
                        ; when_ (comps.value ==:. 3 &: factors_are [ 0x22; 0x11; 0x11 ]) [ mode <--. ycbcr420 ]
                        ]
                    ]
                ]
            ] )
        ; Entropy, [ when_ eoi [ sm.set_next Idle ] ]
        ]
    ; when_ (taken &: i.inport_last) [ sm.set_next Idle ]
    ; when_ sof0 (List.map fields ~f:(fun r -> r <--. 0) @ [ mode <--. unsupported ])
    ; if_ soi_idle [ ended <--. 0 ] [ when_ (i.inport_valid &: eoi) [ ended <--. 1 ] ]
    ; if_ (i.inport_valid &: sos) [ started <--. 0 ] [ when_ soi_idle [ started <--. 1 ] ]
    ; if_ (i.inport_valid &: i.data_accept)
        [ held_valid <-- (sm.is Entropy &: ~:pad &: ~:eoi); held <-- byte ]
        [ unless (sm.is Entropy) [ held_valid <--. 0 ] ]
    ];
  let sending = held_valid.value &: i.inport_valid in
  let table s =
    { Stream.valid = in_body s &: i.inport_valid; data = byte; last = i.inport_last |: (length.value ==:. 1) }
  in
  let table_of c = snd (List.nth_exn components c) in
  { O.inport_accept = (lane.value ==:. 3 |: i.inport_last) &: accept
  ; img_start = started.value
  ; img_end
  ; img_width = width.value
  ; img_height = height.value
  ; img_mode = mode.value
  ; img_dqt_table_y = (table_of 0).value
  ; img_dqt_table_cb = (table_of 1).value
  ; img_dqt_table_cr = (table_of 2).value
  ; dqt_cfg = table Dqt
  ; dht_cfg = table Dht
  ; data = { valid = sending &: ~:eoi; data = held.value; last = sending &: eoi }
  }
  (* END-CORE *)
(* END-COMPONENT *)

(* core_jpeg's jpeg_dht in the host's configuration (SUPPORT_WRITABLE_DHT = 0): the four standard Huffman tables of
   ITU T.81 Annex K, generated at elaboration from the standard's own definitions ([table]), and a lookup registered
   for a cycle. (DHT segments are accepted and ignored, as in the original: jpeg_core accepts them itself.) *)
(* BEGIN-COMPONENT *)
open! Core
open Hardcaml
open Signal

(* BEGIN-CORE *)
(* A Huffman table (T.81 Annex C) from BITS, the number of codes of each length 1-16, and HUFFVAL, the symbols in
   code order, the first listed first (hex). In the AC tables, the symbols of the 16-bit codes are left out: they're
   every other run/size symbol (a run of zeros, s / 16, and a coefficient's size 1-10), in increasing order. The
   symbols take consecutive codes of each length in turn, and each length's first code is the previous length's next
   one, doubled. Returns the codes' (length, code, symbol)s. *)
let table bits huffval =
  let listed =
    List.init (String.length huffval / 2) ~f:(fun k -> Int.of_string ("0x" ^ String.sub huffval ~pos:(2 * k) ~len:2))
  in
  let others =
    List.filter (List.range 0 256) ~f:(fun s -> s % 16 >= 1 && s % 16 <= 10 && not (List.mem listed s ~equal:Int.equal))
  in
  let symbols = List.to_array (listed @ others) in
  List.folding_mapi bits ~init:0 ~f:(fun i code n -> (code + n) * 2, List.init n ~f:(fun j -> i + 1, code + j))
  |> List.concat
  |> List.mapi ~f:(fun k (len, code) -> len, code, symbols.(k))

(* T.81 K.3-K.6: luminance DC and AC, chrominance DC and AC. *)
let tables =
  let dc = "000102030405060708090A0B" in
  List.map ~f:(fun (bits, huffval) -> table bits huffval)
    [ [ 0; 1; 5; 1; 1; 1; 1; 1; 1; 0; 0; 0; 0; 0; 0; 0 ], dc
    ; ( [ 0; 2; 1; 3; 3; 2; 4; 3; 5; 5; 4; 4; 0; 0; 1; 125 ]
      , "01020300041105122131410613516107227114328191A1082342B1C11552D1F02433627282" )
    ; [ 0; 3; 1; 1; 1; 1; 1; 1; 1; 1; 1; 0; 0; 0; 0; 0 ], dc
    ; ( [ 0; 2; 1; 2; 4; 4; 3; 4; 7; 5; 4; 4; 0; 1; 2; 119 ]
      , "000102031104052131061241510761711322328108144291A1B1C109233352F0156272D10A162434E125F1" )
    ]

(* A lookup of the next 16 bits [input] in table [table] (by number, as above), registered when [req]: valid a cycle
   later, the matching code's length (0 if none matches) and its symbol. Each table compares its codes with the input
   (they're prefix-free, so at most one matches). *)
(* BEGIN-STITCH *)
let create ~clock ~rst ~req ~table ~input =
  (* END-STITCH *)
  let lookup codes =
    List.map codes ~f:(fun (len, code, symbol) ->
      mux2 (input.:[15, 16 - len] ==:. code) (of_int ~width:13 ((len lsl 8) lor symbol)) (zero 13))
    |> reduce ~f:( |: )
  in
  let result = reg (Reg_spec.create ~clock ()) ~enable:req (mux table (List.map tables ~f:lookup)) in
  reg (Reg_spec.create ~clock ~clear:rst ()) req, result.:[12, 8], result.:[7, 0]
(* END-CORE *)
(* END-COMPONENT *)

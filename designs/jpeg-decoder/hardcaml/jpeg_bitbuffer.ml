(* core_jpeg's jpeg_bitbuffer: the scan's bytes into an eight-byte circular buffer, and its next 32 bits out, from any
   bit position: the decoder consumes a Huffman code and its coefficient's bits (up to 31) at once. Output is valid
   with at least 32 bits buffered, or any after the scan's end. (The original's unused ports are left out.) *)
(* BEGIN-COMPONENT *)
open! Core
open Hardcaml
open Signal

(* BEGIN-CORE *)
(* BEGIN-STITCH *)
type t =
  { accept : Signal.t (* A scan byte is taken. *)
  ; valid : Signal.t
  ; bits : Signal.t (* The next 32 bits, the first in bit 31. *)
  }

(* [clear]: reset or an image start, which empties the buffer. [pop]: bits consumed (when valid). *)
let create ~clock ~clear ~(scan : _ Jpeg_input.Stream.t) ~pop =
  (* END-STITCH *)
  let open Always in
  let spec = Reg_spec.create ~clock ~clear () in
  let wr_ptr = Variable.reg spec ~width:6 in (* In bits: byte [5:3], bit [2:0]. *)
  let rd_ptr = Variable.reg spec ~width:6 in
  let count = Variable.reg spec ~width:7 in (* Bits buffered. *)
  let drain = Variable.reg spec ~width:1 in (* The scan has ended. *)
  let accept = count.value <=:. 56 in
  let valid = count.value >=:. 32 |: (drain.value &: (count.value <>:. 0)) in
  let push = scan.valid &: accept in
  let popped = valid &: (pop <>:. 0) in
  compile
    [ when_ push [ wr_ptr <-- wr_ptr.value +:. 8 ]
    ; when_ popped [ rd_ptr <-- rd_ptr.value +: pop ]
    ; when_ (push |: popped)
        [ count <-- count.value +: mux2 push (of_int ~width:7 8) (zero 7) -: mux2 popped (uresize pop 7) (zero 7) ]
    ; when_ scan.last [ drain <--. 1 ]
    ];
  (* The five bytes from the read pointer's, shifted to its bit. *)
  let byte = rd_ptr.value.:[5, 3] in
  let window =
    multiport_memory 8
      ~write_ports:
        [| { write_clock = clock; write_address = wr_ptr.value.:[5, 3]; write_enable = push &: ~:clear
           ; write_data = scan.data } |]
      ~read_addresses:(Array.init 5 ~f:(fun k -> byte +:. k))
  in
  { accept; valid; bits = (log_shift sll (concat_msb (Array.to_list window)) rd_ptr.value.:[2, 0]).:[39, 8] }
(* END-CORE *)
(* END-COMPONENT *)

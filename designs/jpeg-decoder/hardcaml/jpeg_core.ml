(* core_jpeg's jpeg_core (../SPEC.md) in Hardcaml: the whole baseline JPEG decoder, JPEG file bytes in and RGB pixels
   with their coordinates out, as a pipeline of stages, each an OCaml function (or a reused design's [create], called
   with its interface's record) that builds its logic where it's called:

     Jpeg_input      markers and segments: DQT bodies to Jpeg_dqt, the frame header's fields to the stages, scan
                     bytes
     Jpeg_bitbuffer  the scan's next 32 bits, from any bit position
     Jpeg_mcu_proc   Huffman decoding of each block's coefficients (with Jpeg_dht, the standard tables generated
                     from T.81 Annex K, and block_ids, each block's kind and position)
     Jpeg_dqt        dequantization, and zig-zag order to row-major
     Jpeg_idct2d     the 2-D IDCT (block buffers and Idct_1d, for rows and for columns)
     Jpeg_output     YCbCr to RGB (4:2:0 chroma upsampled) and the pixel output

   Flow control: the bit buffer holds back scan bytes when full; a block's decoding starts only when the IDCT can take
   it; the output stage holds back IDCT blocks when its buffers are full. Each handshake's backward signal is a
   [wire], assigned once its stage exists. The new stages take the parser's outputs ([img]: the image's start, end
   and header fields, and the DQT segments) as one record. Reused as a team reuses its own modules, with only
   code-tier markers changed and their mains dropped: Jpeg_input (jpeg-input), Jpeg_idct2d and Idct_1d (jpeg-idct2d,
   jpeg-idct) and Jpeg_output (jpeg-output). Throughout, reset (and an image start) clears only control state, and
   the RAMs are synchronous-read with the original's timing. The original's writable Huffman tables
   (SUPPORT_WRITABLE_DHT) aren't implemented: the host uses the standard ones, and DHT segments are accepted and
   ignored, as there. [create] only connects the stages: its core is stitching. Prints the Verilog: one flat
   module. *)
(* BEGIN-COMPONENT *)
open! Core
open Hardcaml
open Signal

module I = struct
  type 'a t =
    { clk : 'a
    ; rst : 'a
    ; inport_valid : 'a (* JPEG file bytes, four per word (AXI-Stream). *)
    ; inport_data : 'a [@bits 32]
    ; inport_strb : 'a [@bits 4]
    ; inport_last : 'a
    ; outport_accept : 'a
    }
  [@@deriving hardcaml ~rtlsuffix:"_i"]
end

module O = Jpeg_output.O (* Its ports, inport_accept being the decoder's. *)

let create ({ clk; rst; inport_valid; inport_data; inport_strb; inport_last; outport_accept } : _ I.t) : _ O.t =
  (* BEGIN-CORE *)
  (* BEGIN-STITCH *)
  let scan_accept, pop, space, idct_accept, output_accept = wire 1, wire 6, wire 1, wire 1, wire 1 in
  let ({ img_start; img_end; img_width; img_height; img_mode; _ } as img : _ Jpeg_input.O.t) =
    Jpeg_input.create
      { clk; rst; inport_valid; inport_data; inport_strb; inport_last; dqt_cfg_accept = vdd; dht_cfg_accept = vdd
      ; data_accept = scan_accept }
  in
  let bits = Jpeg_bitbuffer.create ~clock:clk ~clear:(rst |: img_start) ~scan:img.data ~pop in
  scan_accept <== bits.accept;
  let bits_pop, coeffs = Jpeg_mcu_proc.create ~clock:clk ~rst ~img ~bits ~space in
  pop <== bits_pop;
  let blk_space, dq = Jpeg_dqt.create ~clock:clk ~rst ~img ~coeffs ~accept:idct_accept in
  space <== blk_space;
  let idct =
    Jpeg_idct2d.create
      { clk; rst; img_start; img_end; inport_valid = dq.valid; inport_data = dq.data; inport_idx = dq.idx
      ; inport_eob = dq.eob; inport_id = dq.id; outport_accept = output_accept }
  in
  idct_accept <== idct.inport_accept;
  let out =
    Jpeg_output.create
      { clk; rst; img_start; img_end; img_width; img_height; img_mode; inport_valid = idct.outport_valid
      ; inport_data = idct.outport_data; inport_idx = idct.outport_idx; inport_id = idct.outport_id; outport_accept }
  in
  output_accept <== out.inport_accept;
  { out with inport_accept = img.inport_accept }
  (* END-STITCH *)
  (* END-CORE *)
(* END-COMPONENT *)

let () =
  let module Circuit = Circuit.With_interface (I) (O) in
  Rtl.print Verilog (Circuit.create_exn ~name:"jpeg_core" create)

(* core_jpeg's jpeg_output (../../jpeg-output/SPEC.md) in Hardcaml: the decoder's output stage. The 2-D IDCT's
   samples (each block's 64 in column order, with the block's id: its kind and position) are written by position
   into three block buffers, Y, Cb and Cr ([block_buffer]: a RAM, a level count and a one-sample output stage), and
   each Y block's id into a FIFO ([fifo]). Once a block is buffered in all three (4:2:0: a whole MCU), its pixels are
   read out one per cycle in raster order (in 4:2:0, each chroma sample for a 2x2 of pixels), converted to RGB and
   registered as the output, with their coordinates from the id. The sub-blocks are OCaml functions that build their
   logic where they're called, parameterized by elaboration-time values and returning their outputs; their calls and
   [block_buffer]'s header are the stitching ([fifo], header included, is library code). Behavior is the original's,
   quirks included (noted "Original:"); reset clears only control state. The jpeg-output design's
   (../../jpeg-output/hardcaml/), copied as a team reuses its own modules: only the code-tier markers differ (its
   interface and its outputs' wiring are stitching here, as it's a sub-block of jpeg_core: METRICS.md "Code tiers"),
   and the main that printed it is gone. *)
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
    ; img_start : 'a
    ; img_end : 'a
    ; img_width : 'a [@bits 16]
    ; img_height : 'a [@bits 16]
    ; img_mode : 'a [@bits 2]
    ; inport_valid : 'a
    ; inport_data : 'a [@bits 32]
    ; inport_idx : 'a [@bits 6]
    ; inport_id : 'a [@bits 32]
    ; outport_accept : 'a
    }
  [@@deriving hardcaml ~rtlsuffix:"_i"]
end

module O = struct
  type 'a t =
    { inport_accept : 'a
    ; outport_valid : 'a
    ; outport_width : 'a [@bits 16]
    ; outport_height : 'a [@bits 16]
    ; outport_pixel_x : 'a [@bits 16]
    ; outport_pixel_y : 'a [@bits 16]
    ; outport_pixel_r : 'a [@bits 8]
    ; outport_pixel_g : 'a [@bits 8]
    ; outport_pixel_b : 'a [@bits 8]
    ; idle : 'a
    }
  [@@deriving hardcaml ~rtlsuffix:"_o"]
end
(* END-STITCH *)

(* A block buffer: a RAM of [blocks] 64-sample blocks, each sample written at its position in the block that the
   write count has reached, and read out in order (raster order; for 4:2:0 chroma, an MCU's pixels in turn) through
   an output stage: the RAM's registered read and a skid register, which keeps a sample offered but not taken.
   Returns the next sample (or, if there's none, the RAM's last read) and the level: samples written and not yet
   popped (4:2:0 chroma: pixels, four per sample). *)
(* BEGIN-STITCH *)
let block_buffer ~blocks ~chroma ~clock ~rst ~flush ~upsample ~push ~push_idx ~push_data ~pop =
  (* END-STITCH *)
  let open Always in
  let spec = Reg_spec.create ~clock () in
  let spec_rst = Reg_spec.create ~clock ~clear:rst () in
  let spec_flush = Reg_spec.create ~clock ~clear:(rst |: flush) () in
  let aw = Int.ceil_log2 (blocks * 64) in
  let wr_ptr = Variable.reg spec_flush ~width:aw in
  let rd_ptr = Variable.reg spec_flush ~width:aw in
  let rd_valid = Variable.reg spec_flush ~width:1 in
  let skid = Variable.reg spec_flush ~width:1 in
  let skid_data = Variable.reg spec ~width:32 in
  let valid = rd_valid.value |: skid.value in
  let taken = pop &: valid in
  (* The level: 32 bits, as the original's, since after an image's last pixel a 4:2:0 chroma level grows
     unbounded. *)
  let level = Variable.reg spec_flush ~width:32 in
  let added = mux2 push (mux2 upsample (of_int ~width:32 4) (of_int ~width:32 1)) (zero 32) in
  (* A read is taken (the address advances) when there's a sample to read and the output stage is free or being
     popped. (Original: a chroma buffer reads while its level counts more than one sample, including the one in its
     output stage; the Y buffer while its write count is ahead of its reads.) *)
  let read_ok = if chroma then level.value >:. 1 else wr_ptr.value <>: rd_ptr.value in
  let advance = read_ok &: (~:valid |: pop) in
  (* 4:2:0 chroma: pixel p of an MCU (in Y block p.:[7, 6], row p.:[5, 3], column p.:[2, 0]) reads row
     p.:(7) @: p.:[5, 4] and column p.:(6) @: p.:[2, 1] of the chroma block in slot [mcu], which advances every 256
     pixels. [up_addr] holds the next read's position. (Original: a flush doesn't clear it, so an image's first read
     can use the last's.) *)
  let chroma_pos p = concat_msb [ p.:(7); p.:[5, 4]; p.:(6); p.:[2, 1] ] in
  let pix = Variable.reg spec_flush ~width:8 in
  let mcu = Variable.reg spec_flush ~width:(aw - 6) in
  let up_addr = Variable.reg spec_rst ~width:6 in
  (* The RAM: written whenever a sample comes (a flush doesn't stop it), and read every cycle, registered.
     (Original: the read isn't held, and a pop with no sample shows it.) *)
  let rd_data =
    ram_rbw (blocks * 64)
      ~write_port:
        { write_clock = clock
        ; write_address = wr_ptr.value.:[aw - 1, 6] @: push_idx
        ; write_enable = push
        ; write_data = push_data
        }
      ~read_port:
        { read_clock = clock
        ; read_address = mux2 upsample (mcu.value @: up_addr.value) rd_ptr.value
        ; read_enable = vdd
        }
  in
  (* The output stage: the sample read (if a read was taken), or the skid register's, which takes a read sample that
     isn't popped and holds it until it is. *)
  compile
    [ when_ (push |: taken) [ level <-- level.value +: added -: uresize taken 32 ]
    ; when_ push [ wr_ptr <-- wr_ptr.value +:. 1 ]
    ; when_ advance
        [ rd_ptr <-- rd_ptr.value +:. 1
        ; pix <-- pix.value +:. 1
        ; when_ (pix.value ==:. 255) [ mcu <-- mcu.value +:. 1 ]
        ; up_addr <-- chroma_pos (pix.value +:. 1)
        ]
    ; rd_valid <-- advance
    ; skid <-- (valid &: ~:pop)
    ; when_ (rd_valid.value &: ~:(skid.value) &: ~:pop) [ skid_data <-- rd_data ]
    ];
  mux2 skid.value skid_data.value rd_data, level.value

(* A FIFO of [depth] values (pushes when full are dropped), flushed by [clear]; returns whether it's not empty and
   its head (readable even when it's empty). (Not Hardcaml's [Fifo]: its head is a register that a clear zeroes, so
   it can't show an emptied FIFO's stale entry.) *)
(* BEGIN-LIBRARY *)
let fifo ~depth ~clock ~clear ~push ~data ~pop =
  let open Always in
  let spec = Reg_spec.create ~clock ~clear () in
  let wr_ptr = Variable.reg spec ~width:(Int.ceil_log2 depth) in
  let rd_ptr = Variable.reg spec ~width:(Int.ceil_log2 depth) in
  let count = Variable.reg spec ~width:(Int.ceil_log2 depth + 1) in
  let valid = count.value <>:. 0 in
  let push = push &: (count.value <>:. depth) in
  let pop = pop &: valid in
  compile
    [ when_ push [ wr_ptr <-- wr_ptr.value +:. 1 ]
    ; when_ pop [ rd_ptr <-- rd_ptr.value +:. 1 ]
    ; when_ (push ^: pop) [ count <-- mux2 push (count.value +:. 1) (count.value -:. 1) ]
    ];
  let write_port =
    { Write_port.write_clock = clock; write_address = wr_ptr.value; write_enable = push &: ~:clear; write_data = data }
  in
  valid, memory depth ~write_port ~read_address:rd_ptr.value
(* END-LIBRARY *)

(* Two of img_mode_i's values (the others: 4:4:4, 1, and unsupported, 3), and the block kinds (end of image: the
   blocks after an image's last). *)
let monochrome, ycbcr420 = 0, 2
let kind_y, kind_cb, kind_cr, kind_eoi = 0, 1, 2, 3

(* A block's id: its kind and its position, in blocks. *)
module Block_id = struct
  type 'a t =
    { x : 'a [@bits 16]
    ; y : 'a [@bits 14]
    ; kind : 'a [@bits 2]
    }
  [@@deriving hardcaml]
end

(* BEGIN-STITCH *)
let create (i : _ I.t) : _ O.t =
  (* END-STITCH *)
  let open Always in
  let spec = Reg_spec.create ~clock:i.clk () in
  let spec_rst = Reg_spec.create ~clock:i.clk ~clear:i.rst () in
  let flush = i.rst |: i.img_start in
  let spec_flush = Reg_spec.create ~clock:i.clk ~clear:flush () in
  (* Samples go to their kind's buffer, end-of-image blocks' to all three; each Y block's id, with its first sample,
     to the FIFO. *)
  let kind = (Block_id.Of_signal.unpack i.inport_id).kind in
  let push k = i.inport_valid &: (kind ==:. k |: (kind ==:. kind_eoi)) in
  let upsample = i.img_mode ==:. ycbcr420 in
  (* Read-out: a block's 64 pixels (pix), one per cycle that the output register is free, from when it's buffered
     (4:2:0: its whole MCU, for the first of the MCU's four Y blocks, counted by quad). *)
  let active = Variable.reg spec_flush ~width:1 in
  let pix = Variable.reg spec_flush ~width:6 in
  let quad = Variable.reg spec_flush ~width:2 in
  let valid = Variable.reg spec_rst ~width:1 in
  let pop = active.value &: (~:(valid.value) |: i.outport_accept) in
  (* BEGIN-STITCH *)
  let buffer ~blocks ~chroma ~upsample k =
    block_buffer ~blocks ~chroma ~clock:i.clk ~rst:i.rst ~flush:i.img_start ~upsample ~push:(push k)
      ~push_idx:i.inport_idx ~push_data:i.inport_data ~pop
  in
  let y_data, y_level = buffer ~blocks:8 ~chroma:false ~upsample:gnd kind_y in
  let cb_data, cb_level = buffer ~blocks:4 ~chroma:true ~upsample kind_cb in
  let cr_data, cr_level = buffer ~blocks:4 ~chroma:true ~upsample kind_cr in
  let id_valid, id =
    fifo ~depth:8 ~clock:i.clk ~clear:flush ~push:(push kind_y &: (i.inport_idx ==:. 0))
      ~data:i.inport_id ~pop:(pop &: (pix.value ==:. 63))
  in
  (* END-STITCH *)
  let id = Block_id.Of_signal.unpack id in (* The oldest Y block's: the one being output. *)
  let eoi = id.kind ==:. kind_eoi in
  (* Color conversion (JFIF YCbCr to RGB, coefficients in 1/4096ths; samples are centered on 0), saturated. *)
  let scale x c = sra (sel_bottom (x *+ of_int ~width:32 c) 32) 12 in
  let saturate v = mux2 (msb v) (zero 8) (mux2 (v >:. 255) (ones 8) (sel_bottom v 8)) in
  let luma = y_data +:. 128 in
  let mono = i.img_mode ==:. monochrome in
  let r = mux2 mono luma (luma +: scale cr_data 5743) in (* 1.402 Cr *)
  let g = mux2 mono luma (luma -: scale cb_data 1410 -: scale cr_data 2925) in (* 0.34414 Cb, 0.71414 Cr *)
  let b = mux2 mono luma (luma +: scale cb_data 7258) in (* 1.772 Cb *)
  (* The output pixel, registered as it's popped (at its block's position x 8, plus its column and row), valid
     unless it's an end-of-image block's; idle from reset, and from when an end-of-image block is the oldest, until
     the next image. *)
  let out x = reg spec ~enable:pop x in
  let idle = Variable.reg (Reg_spec.override spec_rst ~clear_to:vdd) ~width:1 in
  let buffered n = y_level >=:. n &: (cb_level >=:. n) &: (cr_level >=:. n) in
  compile
    [ (* (Original: an unsupported mode waits as 4:2:0 does.) *)
      if_ ~:(active.value)
        [ active <-- mux i.img_mode [ y_level >=:. 64; buffered 64; quad.value <>:. 0 |: buffered 256 ] ]
        [ when_ pop
            [ pix <-- pix.value +:. 1
            ; when_ (pix.value ==:. 63) [ active <--. 0; when_ upsample [ quad <-- quad.value +:. 1 ] ]
            ]
        ]
    ; when_ (~:(valid.value) |: i.outport_accept) [ valid <-- (active.value &: ~:eoi) ]
    ; if_ i.img_start [ idle <--. 0 ] [ when_ (id_valid &: eoi) [ idle <--. 1 ] ]
    ];
  (* Blocks are taken while there's room for two more Y blocks and a chroma block's worth of 4:2:0 pixels, and always
     once idle. (Original: the Cr level stands for both chroma buffers'.) *)
  { O.inport_accept = (y_level <=:. 384 &: (cr_level <=:. 128)) |: idle.value
  ; outport_valid = valid.value
  ; outport_pixel_x = out (id.x.:[12, 0] @: pix.value.:[2, 0])
  ; outport_pixel_y = out (id.y.:[12, 0] @: pix.value.:[5, 3])
  ; outport_pixel_r = out (saturate r)
  ; outport_pixel_g = out (saturate g)
  ; outport_pixel_b = out (saturate b)
  ; idle = idle.value
  (* BEGIN-STITCH *)
  ; outport_width = i.img_width
  ; outport_height = i.img_height
  (* END-STITCH *)
  }
  (* END-CORE *)
(* END-COMPONENT *)

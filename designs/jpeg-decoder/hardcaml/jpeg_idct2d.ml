(* core_jpeg's 2-D IDCT, jpeg_idct (../../jpeg-idct2d/SPEC.md), in Hardcaml. Dequantized coefficients arrive one at
   a time, by position in their 8x8 block, and each block's 64 results leave in column-major order with the block's
   id:

     coefficients -> block_buffer (4 blocks)  -> Rows (Idct_1d)     -> block_buffer (2 blocks, read by column)
                  -> Cols (Idct_1d)           -> results, with the block's id from a FIFO of eight

   [block_buffer] is an OCaml function that builds a buffer's logic where it's called, parameterized by elaboration-
   time values (block count, read direction, sparseness; its width is its input's), returning its outputs as a
   record. It serves as both the input buffer and the transpose buffer, its four banks [ram_rbw]s (a registered read,
   held while idle). Idct_1d is the jpeg-idct design's functor (idct_1d.ml), applied for rows and for columns, each
   called with its interface's record. The id FIFO is inline: a [memory] and two pointers with a wrap bit. Reset (and
   an image start, for the buffers and the FIFO) clears only control state: valids, pointers, states and the input
   buffer's written-coefficient bits. The jpeg-idct2d design's (../../jpeg-idct2d/hardcaml/), copied as a team reuses
   its own modules: only the code-tier markers differ (its interface is stitching here, as it's a sub-block of
   jpeg_core: METRICS.md "Code tiers"), and the main that printed it is gone. *)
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
    ; img_start : 'a (* Empties the IDCT (held for an image's header). *)
    ; img_end : 'a (* (Unused, as in the original.) *)
    ; inport_valid : 'a (* A coefficient, written only if inport_accept. *)
    ; inport_data : 'a [@bits 16]
    ; inport_idx : 'a [@bits 6] (* Its position in the block, row-major. *)
    ; inport_eob : 'a (* Ends the block (with or without a coefficient), if inport_accept. *)
    ; inport_id : 'a [@bits 32] (* The block's id, taken at its end. *)
    ; outport_accept : 'a (* The consumer has space for a block: checked before each block's read-out. *)
    }
  [@@deriving hardcaml ~rtlsuffix:"_i"]
end

module O = struct
  type 'a t =
    { inport_accept : 'a
    ; outport_valid : 'a
    ; outport_data : 'a [@bits 32]
    ; outport_idx : 'a [@bits 6] (* Of the result, row-major (results leave column by column). *)
    ; outport_id : 'a [@bits 32]
    }
  [@@deriving hardcaml ~rtlsuffix:"_o"]
end
(* END-STITCH *)

(* Blocks of 64 values, written one at a time by row-major position and read four per cycle, a row (or transposed,
   a column) every eight cycles, in the order Idct_1d takes them (idx 0-7): even-numbered values of the row at
   indexes 0, 2, 5 and 7, odd-numbered at 1, 3, 4 and 6. The blocks (a power of 2) are written and read in turn: a
   block is complete at [in_last], and its read-out (two cycles after it's complete and [out_ready], then 64 cycles)
   frees it. If [sparse], values not written since the block was last read out read as 0. *)
module State = struct
  type t =
    | Idle
    | Setup
    | Active
  [@@deriving sexp_of, compare, enumerate]
end

(* BEGIN-STITCH *)
type rows =
  { accept : Signal.t (* The block being written isn't complete. *)
  ; valid : Signal.t
  ; data : Signal.t array (* Four values. *)
  ; idx : Signal.t
  }

let block_buffer ~blocks ~transpose ~sparse ~clock ~clear ~in_valid ~in_data ~in_idx ~in_last ~out_ready =
  (* END-STITCH *)
  let open Always in
  let spec = Reg_spec.create ~clock () in
  let spec_clear = Reg_spec.create ~clock ~clear () in
  (* Bank k holds values 2k and 2k+1 of each row (transposed: of each column), so that a cycle reads one from each.
     A value's address in its bank: its block, then its row (column) and which of the pair it is. *)
  let bank idx = if transpose then idx.:[5, 4] else idx.:[2, 1] in
  let offset idx = if transpose then idx.:[3, 0] else idx.:[5, 3] @: idx.:(0) in
  (* The value bank k outputs at read-out position pos (row or column pos.:[5, 3], index pos.:[2, 0]). *)
  let value pos k =
    let odd = pos.:(0) ^: pos.:(2) in
    let k = of_int ~width:2 k in
    if transpose then concat_msb [ k; odd; pos.:[5, 3] ] else concat_msb [ pos.:[5, 3]; k; odd ]
  in
  (* Blocks complete and not yet read out, and the blocks being written and read. *)
  let sm = State_machine.create (module State) spec_clear in
  let complete = Variable.reg spec_clear ~width:blocks in
  let wr_blk = Variable.reg spec_clear ~width:(Int.ceil_log2 blocks) in
  let rd_blk = Variable.reg spec_clear ~width:(Int.ceil_log2 blocks) in
  let rd_pos = Variable.reg spec_clear ~width:6 in
  let is_complete b = mux b (bits_lsb complete.value) in
  let accept = ~:(is_complete wr_blk.value) in
  let wr = in_valid &: accept in
  let ended = in_last &: accept in
  let rd_done = sm.is Active &: (rd_pos.value ==:. 63) in
  let only cond x = (* x's one-hot decoding, if cond *)
    let onehot = binary_to_onehot x in
    mux2 cond onehot (zero (width onehot))
  in
  compile
    [ when_ (ended |: rd_done)
        [ complete <-- ((complete.value |: only ended wr_blk.value) &: ~:(only rd_done rd_blk.value)) ]
    ; when_ ended [ wr_blk <-- wr_blk.value +:. 1 ]
    ; when_ rd_done [ rd_blk <-- rd_blk.value +:. 1 ]
    ; sm.switch
        [ Idle, [ when_ (is_complete rd_blk.value &: out_ready) [ sm.set_next Setup ] ]
        ; Setup, [ sm.set_next Active ]
        ; Active, [ rd_pos <-- rd_pos.value +:. 1; when_ (rd_pos.value ==:. 63) [ sm.set_next Idle ] ]
        ]
    ];
  (* The banks, read (while reading a block) a cycle ahead: in Setup the first position, then each next one. *)
  let reading = ~:(sm.is Idle) in
  let rd_next = rd_pos.value +: uresize (sm.is Active) 6 in
  let read_address = rd_blk.value @: offset (value rd_next 0) in
  let read_port = { Read_port.read_clock = clock; read_address; read_enable = reading } in
  let data =
    Array.init 4 ~f:(fun k ->
      let write_enable = wr &: (bank in_idx ==:. k) in
      let write_port =
        { Write_port.write_clock = clock
        ; write_address = wr_blk.value @: offset in_idx
        ; write_enable
        ; write_data = in_data
        }
      in
      ram_rbw ~write_port ~read_port (blocks * 16))
  in
  let data =
    if not sparse
    then data
    else (
      (* Which values each block has had written since its last read-out (bit block * 64 + idx), read alongside
         the banks. *)
      let written = Variable.reg spec_clear ~width:(blocks * 64) in
      let block_bits = concat_lsb (List.map (bits_lsb (only rd_done rd_blk.value)) ~f:(fun b -> repeat b 64)) in
      compile
        [ when_ (rd_done |: wr)
            [ written <-- ((written.value |: only wr (wr_blk.value @: in_idx)) &: ~:block_bits) ]
        ];
      Array.mapi data ~f:(fun k d ->
        let ok = reg spec ~enable:reading (mux (rd_blk.value @: value rd_next k) (bits_lsb written.value)) in
        mux2 ok d (zero (width d))))
  in
  { accept; valid = sm.is Active; data; idx = rd_pos.value.:[2, 0] }

(* The 1-D IDCTs. *)
(* BEGIN-STITCH *)
module Rows = Idct_1d.Make (struct
    let input_width = 16
    let out_shift = 11
    let out_index = Fn.id
  end)

module Cols = Idct_1d.Make (struct
    let input_width = 32
    let out_shift = 15
    let out_index p = rotl p 3
  end)

let create (i : _ I.t) : _ O.t =
  (* END-STITCH *)
  let flush = i.rst |: i.img_start in
  (* The pipeline: coefficients to rows to columns. *)
  (* BEGIN-STITCH *)
  let blocks =
    block_buffer ~blocks:4 ~transpose:false ~sparse:true ~clock:i.clk ~clear:flush ~in_valid:i.inport_valid
      ~in_data:i.inport_data ~in_idx:i.inport_idx ~in_last:i.inport_eob ~out_ready:i.outport_accept
  in
  let x =
    Rows.create
      { clk = i.clk; rst = i.rst; img_start = i.img_start; img_end = gnd; inport_valid = blocks.valid
      ; inport_data0 = blocks.data.(0); inport_data1 = blocks.data.(1); inport_data2 = blocks.data.(2)
      ; inport_data3 = blocks.data.(3); inport_idx = blocks.idx }
  in
  let transposed = (* (Never full: it drains as fast as it fills.) *)
    block_buffer ~blocks:2 ~transpose:true ~sparse:false ~clock:i.clk ~clear:flush ~in_valid:x.outport_valid
      ~in_data:x.outport_data ~in_idx:x.outport_idx ~in_last:(x.outport_valid &: (x.outport_idx ==:. 63))
      ~out_ready:vdd
  in
  let y =
    Cols.create
      { clk = i.clk; rst = i.rst; img_start = i.img_start; img_end = gnd; inport_valid = transposed.valid
      ; inport_data0 = transposed.data.(0); inport_data1 = transposed.data.(1); inport_data2 = transposed.data.(2)
      ; inport_data3 = transposed.data.(3); inport_idx = transposed.idx }
  in
  (* END-STITCH *)
  (* Block ids, from each block's end of input to its last result: a FIFO of eight (pointers with a wrap bit). Ends
     of blocks the input buffer doesn't accept are pushed too, as in the original; when it's empty, its output is
     whatever its read pointer addresses. (Not Hardcaml's [Fifo]: its head is a register that a clear zeroes, so it
     can't show an emptied FIFO's stale entry.) *)
  (* BEGIN-LIBRARY *)
  let open Always in
  let spec = Reg_spec.create ~clock:i.clk ~clear:flush () in
  let id_wr = Variable.reg spec ~width:4 in
  let id_rd = Variable.reg spec ~width:4 in
  let full = id_wr.value ==: (id_rd.value ^: of_int ~width:4 8) in
  let empty = id_wr.value ==: id_rd.value in
  let push = i.inport_eob &: ~:full in
  let write_port =
    { Write_port.write_clock = i.clk; write_address = lsbs id_wr.value; write_enable = push &: ~:flush
    ; write_data = i.inport_id }
  in
  let id = memory 8 ~write_port ~read_address:(lsbs id_rd.value) in
  compile
    [ when_ push [ id_wr <-- id_wr.value +:. 1 ]
    ; when_ (y.outport_valid &: (y.outport_idx ==:. 63) &: ~:empty) [ id_rd <-- id_rd.value +:. 1 ]
    ];
  (* END-LIBRARY *)
  { O.inport_accept = blocks.accept
  ; outport_valid = y.outport_valid
  ; outport_data = y.outport_data
  ; outport_idx = y.outport_idx
  ; outport_id = id
  }
  (* END-CORE *)
(* END-COMPONENT *)

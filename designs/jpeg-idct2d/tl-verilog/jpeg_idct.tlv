\m5_TLV_version 1d --clkAlways --fmtFullHdlHier: tl-x.org
\m5
   // core_jpeg's 2-D IDCT, jpeg_idct (../SPEC.md), in TL-Verilog: a macro composing sub-blocks, each in a scope of
   // its own, instantiated in a drop-in module with the original's ports:
   //
   //   coefficients -> /blocks (block_buffer, 4 blocks) -> /rows (jpeg_idct, idct_1d.tlv)
   //                -> /trans (block_buffer, 2 blocks, by column) -> /cols (jpeg_idct) -> results
   //   ends of blocks -> |ids/fifo (fifo.tlv), popped with each block's last result -> the results' id
   //
   // The 1-D IDCT and the FIFO are this repo's jpeg-idct and UART macros, included as libraries. Sub-blocks connect
   // by naming each other's pipesignals in the arguments (aligned to the stage that produces them, >>N). Macro
   // arguments are text, and SandPiper puts a macro's \SV_plus declarations in the module, so instantiating the 1-D
   // IDCT twice in one module needs --fmtFullHdlHier (a generate block per scope, scoping its declarations).
   // (--clkAlways: when-conditions don't gate clocks here.)
   // BEGIN-COMPONENT
   use(m5-1.0)
\SV
   m4_include_lib(['./idct_1d.tlv'])
   m4_include_lib(['./fifo.tlv'])
// BEGIN-CORE
// BEGIN-STITCH
\TLV block_buffer(#_width, #_blk_bits, #_transpose, #_sparse, $_flush, $_valid, $_data, $_idx, $_last, $_ready)
   // END-STITCH
   // |buf@1: blocks of 64 #_width-bit values, written one at a time ($_valid, $_data, at row-major position $_idx,
   // when $accept) and read four per cycle, a row (with #_transpose, a column) every eight cycles, in the order the
   // 1-D IDCT takes them ($out_valid, /bank[3:0]$out_data, index $RdPos[2:0]): even-numbered values at indexes 0,
   // 2, 5 and 7, odd-numbered at 1, 3, 4 and 6. 2^#_blk_bits blocks are written and read in turn: a block
   // is complete at $_last, and its read-out (two cycles after it's complete and $_ready, then 64 cycles) frees it.
   // With #_sparse, values not written since the block was last read out read as 0. $_flush empties it.
   \SV_plus
      typedef enum logic [1:0] {IDLE, SETUP, ACTIVE} state_t;
   |buf
      @1
         // BEGIN-STITCH
         $flush = $_flush;
         $valid = $_valid;
         $data[#_width-1:0] = $_data;
         $idx[5:0] = $_idx;
         $last = $_last;
         $ready = $_ready;
         // END-STITCH
         // Writing: to block $WrBlk, unless it's complete and not yet read out.
         $accept = ! /blk[$WrBlk]$Complete;
         $write = $valid && $accept;
         $end = $last && $accept;
         $WrBlk[#_blk_bits-1:0] <= $flush ? '0 : $end ? $WrBlk + 1 : $WrBlk;
         // Reading: once the next block is complete and $ready, set up (the first read), then 64 positions.
         $State[1:0] <= $flush ? IDLE :
                        $State == IDLE && /blk[$RdBlk]$Complete && $ready ? SETUP :
                        $State == SETUP ? ACTIVE :
                        $done ? IDLE :
                                $State;
         $out_valid = $State == ACTIVE;
         $done = $out_valid && $RdPos == 63;
         $RdPos[5:0] <= $flush ? 6'b0 : $out_valid ? $RdPos + 1 : $RdPos;
         $RdBlk[#_blk_bits-1:0] <= $flush ? '0 : $done ? $RdBlk + 1 : $RdBlk;
         /blk[m5_calc((1 << #_blk_bits) - 1):0]
            $Complete <= |buf$flush ? 1'b0 :
                         |buf$end && |buf$WrBlk == #blk ? 1'b1 :
                         |buf$done && |buf$RdBlk == #blk ? 1'b0 :
                                                          $Complete;

         // Bank k holds values 2k and 2k+1 of each row (column), so that a cycle reads one from each. A value's
         // address in its bank: its block, then its row (column) and which of the pair it is.
         $bank[1:0] = #_transpose ? $idx[5:4] : $idx[2:1];
         $addr[#_blk_bits+3:0] = {$WrBlk, #_transpose ? $idx[3:0] : {$idx[5:3], $idx[0]}};
         // The banks are read (while reading a block) a cycle ahead: in SETUP the first position, then each next
         // one. Bank k gives value 2k (odd: 2k + 1) of row (column) $pos[5:3].
         $reading = $State != IDLE;
         $pos[5:0] = $RdPos + $out_valid;
         $odd = $pos[0] ^ $pos[2];
         $rd_addr[#_blk_bits+3:0] = {$RdBlk, #_transpose ? {$odd, $pos[5:3]} : {$pos[5:3], $odd}};
         // TL-Verilog has no memory primitive, so the banks are built from registers: a replicated scope, each entry
         // decoding its write.
         /bank[3:0]
            // BEGIN-LIBRARY
            /entry[m5_calc((16 << #_blk_bits) - 1):0]
               $write = |buf$write && |buf$bank == #bank && |buf$addr == #entry;
               ?$write
                  $Value[#_width-1:0] <= |buf$data;
               // END-LIBRARY
               // Whether it's been written since its block's last read-out.
               m5_if(#_sparse, ['$Written <= |buf$flush || |buf$done && |buf$RdBlk == #entry / 16 ? 1'b0 : $write ? 1'b1 : $Written;'])
            // BEGIN-LIBRARY
            $RdValue[#_width-1:0] <= |buf$reading ? /entry[|buf$rd_addr]$Value : $RdValue;
            // END-LIBRARY
            m5_if(#_sparse, ['$RdWritten <= |buf$reading ? /entry[|buf$rd_addr]$Written : $RdWritten;'])
            $out_data[#_width-1:0] = m5_if(#_sparse, ['$RdWritten ? $RdValue : 0'], ['$RdValue']);

\TLV jpeg_idct2d($_reset, $_start, $_valid, $_data, $_idx, $_eob, $_id, $_ready)
   // Coefficients ($_valid, $_data at row-major position $_idx, when /blocks|buf$accept) and ends of blocks ($_eob,
   // with the block's $_id) in; each block's 64 results out of /cols|idct@4 ($out_valid, $out_data, row-major
   // $out_idx, column by column), with its id (|ids/fifo$data), once $_ready (the consumer has space for a block).
   // $_start (an image start) empties the buffers and the FIFO.
   // BEGIN-STITCH
   /blocks
      m5+block_buffer(16, 2, 0, 1, $_reset || $_start, $_valid, $_data, $_idx, $_eob, $_ready)
   /rows
      m5+jpeg_idct($_reset, $_start, /top/blocks|buf>>0$out_valid, /top/blocks|buf>>0$RdPos[2:0],
                   /top/blocks|buf/bank[0]>>0$out_data, /top/blocks|buf/bank[1]>>0$out_data,
                   /top/blocks|buf/bank[2]>>0$out_data, /top/blocks|buf/bank[3]>>0$out_data, 11)
   /trans  // (Never full: it drains as fast as it fills.)
      m5+block_buffer(32, 1, 1, 0, $_reset || $_start, /top/rows|idct>>3$out_valid, /top/rows|idct>>3$out_data,
                      /top/rows|idct>>3$Ptr, /top/rows|idct>>3$out_valid && /top/rows|idct>>3$Ptr == 63, 1'b1)
   /cols
      m5+jpeg_idct($_reset, $_start, /top/trans|buf>>0$out_valid, /top/trans|buf>>0$RdPos[2:0],
                   /top/trans|buf/bank[0]>>0$out_data, /top/trans|buf/bank[1]>>0$out_data,
                   /top/trans|buf/bank[2]>>0$out_data, /top/trans|buf/bank[3]>>0$out_data, 15)
   // END-STITCH
   /cols
      |idct
         @4
            $out_idx[5:0] = {$Ptr[2:0], $Ptr[5:3]};  // (The columns' results, indexed row-major.)
   // Block ids, from each block's end to its last result. Ends of blocks the input buffer doesn't accept are pushed
   // too, as in the original; when it's empty, its output is whatever its read pointer addresses.
   |ids
      @4
         // BEGIN-STITCH
         m5+fifo(/fifo, 32, $_eob, /top/cols|idct>>0$out_valid && /top/cols|idct>>0$Ptr == 63, $_id,
                 $_reset || $_start)
         // END-STITCH
// END-CORE
// END-COMPONENT
\SV
   module jpeg_idct (
      input clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
      input [15:0] inport_data_i,
      input [5:0] inport_idx_i,
      input inport_eob_i,
      input [31:0] inport_id_i,
      input outport_accept_i,
      output inport_accept_o, outport_valid_o,
      output [31:0] outport_data_o,
      output [5:0] outport_idx_o,
      output [31:0] outport_id_o);
   wire clk = clk_i;  // (SandPiper's flip-flops use clk.)
\TLV
   m5+jpeg_idct2d(*rst_i, *img_start_i, *inport_valid_i, *inport_data_i, *inport_idx_i, *inport_eob_i,
                  *inport_id_i, *outport_accept_i)
   /blocks
      |buf
         @1
            *inport_accept_o = $accept;
   /cols
      |idct
         @4
            *outport_valid_o = $out_valid;
            *outport_data_o = $out_data;
            *outport_idx_o = $out_idx;
   |ids
      @4
         /fifo
            *outport_id_o = $data;
\SV
   endmodule

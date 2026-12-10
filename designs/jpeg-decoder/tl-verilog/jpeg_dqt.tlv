\m5_TLV_version 1d --clkAlways: tl-x.org
\SV
   // core_jpeg's jpeg_dqt: the quantization tables (DQT segments' bodies, written into a 4 x 64-byte RAM) and a
   // two-stage pipeline that dequantizes each coefficient (times its table's entry, read from the RAM in the first
   // stage) and moves it from zig-zag order to its row-major position in the block. Written as one stage's state,
   // as the reused stages are: its pipeline is the registers the SystemVerilog reference has (an image start drops
   // the coefficients in flight, and the input's flow control looks at both stages).
// BEGIN-COMPONENT
// BEGIN-CORE
// BEGIN-STITCH
\TLV jpeg_dqt($_reset, $_start, $_table_y, $_table_cb, $_table_cr, $_cfg_valid, $_cfg_data, $_cfg_last, $_valid, $_data, $_idx, $_id, $_eob, $_accept)
   // |dqt@1: takes DQT segments' bodies ($_cfg_valid, $_cfg_data, $_cfg_last: per table, its number then 64
   // entries) and coefficients ($_valid, $_data at zig-zag position $_idx, of block $_id, kind in [31:30]; $_eob:
   // the block ends, with or without a coefficient), and outputs them dequantized two cycles later ($OutValid,
   // $OutData at row-major position $OutIdx, of block $OutId; $out_eob), with the image's tables for Y, Cb and Cr
   // ($_table_y, $_table_cb, $_table_cr). $blk_space: a block may start (the IDCT can take it, $_accept, and no block
   // end is in flight). $_start (an image start) drops the coefficients in flight. Its \SV_plus declarations are
   // module-level (it's instantiated at the top), as constant functions can't be declared in a generate block.
   // END-STITCH
   \SV_plus
      // Zig-zag order (T.81 Figure 5): the k-th coefficient's row-major position is ZIGZAG[k]. The scan runs along the
      // anti-diagonals (row + column = d), down-left on odd ones and up-right on even ones.
      function automatic logic [0:63][5:0] zigzag();
         int k = 0;
         for (int d = 0; d < 15; d++)
            for (int i = 0; i < 8; i++)
               if (d - i inside {[0:7]}) zigzag[k++] = d % 2 == 1 ? 6'(i * 8 + d - i) : 6'((d - i) * 8 + i);
      endfunction
      localparam logic [0:63][5:0] ZIGZAG = zigzag();
   |dqt
      @1
         // BEGIN-STITCH
         $reset = $_reset;
         $start = $_start;
         $cfg_valid = $_cfg_valid;
         $cfg_data[7:0] = $_cfg_data;
         $cfg_last = $_cfg_last;
         $valid = $_valid;
         $data[15:0] = $_data;
         $idx[5:0] = $_idx;
         $id[31:0] = $_id;
         $eob = $_eob;
         $accept = $_accept;
         // END-STITCH
         // The tables: a segment's bytes are numbered from its first table's number (FF), as the original does, so
         // that a second table in the same segment overwrites the first's.
         $CfgIdx[7:0] <= $reset ? 8'hFF : $cfg_valid ? ($cfg_last ? 8'hFF : $CfgIdx + 8'd1) : $CfgIdx;
         $CfgTable[1:0] <= $cfg_valid && $CfgIdx == 8'hFF ? $cfg_data[1:0] : $CfgTable;
         $cfg_write = $cfg_valid && $CfgIdx != 8'hFF;
         $wr_addr[7:0] = {$CfgTable, $CfgIdx[5:0]};
         // BEGIN-LIBRARY
         /entry[255:0]
            $write = |dqt$cfg_write && |dqt$wr_addr == #entry;
            ?$write
               $Value[7:0] <= |dqt$cfg_data;
         // END-LIBRARY

         // Stage 1: the coefficient, and its table's entry (by its block's kind: Y, Cb or Cr; end-of-image blocks use
         // table 0) read from the RAM.
         $kind[1:0] = $id[31:30];
         $table[1:0] = $kind == 2'd0 ? $_table_y : $kind == 2'd1 ? $_table_cb : $kind == 2'd2 ? $_table_cr : 2'd0;
         $rd_addr[7:0] = {$table, $idx};
         $Valid1 <= $reset ? 1'b0 : $valid && ! $start;
         ?$valid
            $Data1[15:0] <= $data;
            $Idx1[5:0] <= $idx;
            $Id1[31:0] <= $id;
            // BEGIN-LIBRARY
            $Entry1[7:0] <= /entry[$rd_addr]$Value;
            // END-LIBRARY
         // Stage 2: the dequantized coefficient at its position.
         $OutValid <= $reset ? 1'b0 : $Valid1 && ! $start;
         $OutData[15:0] <= $Valid1 ? $Data1 * $Entry1 : $OutData;
         $OutIdx[5:0] <= $Valid1 ? ZIGZAG[$Idx1] : $OutIdx;
         $OutId[31:0] <= $Valid1 ? $Id1 : $OutId;
         // Ends of blocks, per stage.
         $Eob[1:0] <= $reset ? 2'b0 : {$Eob[0], $eob};
         $out_eob = $Eob[1];
         $blk_space = $accept && $Eob == 2'b0;
// END-CORE
// END-COMPONENT

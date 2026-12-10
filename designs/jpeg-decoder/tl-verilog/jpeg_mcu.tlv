\m5_TLV_version 1d --clkAlways: tl-x.org
\SV
   // core_jpeg's jpeg_mcu_proc and jpeg_mcu_id: Huffman decoding of the scan, block by block, from the bit buffer. A
   // block starts when the dequantizer has space for it; then for each code: fetch (the bit buffer's next 32 bits),
   // look the code up in its table (jpeg_dht, a cycle), and output its coefficient, popping the code and the
   // coefficient's bits. The first code is the DC difference from the component's previous DC; the rest are AC
   // coefficients after runs of zeros, to the end of the block. Each block's id is its kind (Y, Cb, Cr) and position;
   // after the image's last block, end-of-image blocks follow. One stage: the id logic is a part of it, not a block
   // with an interface.
// BEGIN-COMPONENT
// BEGIN-CORE
// BEGIN-STITCH
\TLV jpeg_mcu($_reset, $_start, $_end, $_width, $_mode, $_valid, $_data, $_lookup_valid, $_lookup_width, $_lookup_value, $_space)
   // |mcu@1: takes the bit buffer's next 32 bits ($_valid, $_data), consuming $pop of them, looks codes up
   // ($lookup_req, $lookup_table: {chrominance, AC}, $lookup_input; a cycle later $_lookup_valid, $_lookup_width,
   // $_lookup_value), and outputs coefficients ($out_valid, $Coeff at zig-zag position $out_idx, of block $id;
   // $out_eob: the block ends), a block at a time while $_space. The image's $_width and $_mode, from its start
   // ($_start) to its end ($_end), give the blocks' ids.
   // END-STITCH
   \SV_plus
      typedef enum logic [2:0] {IDLE, FETCH, LOOKUP, OUTPUT, END_BLOCK, END_IMAGE} state_t;
      typedef enum logic [1:0] {MONOCHROME, YCBCR_444, YCBCR_420, UNSUPPORTED} mode_t;
      typedef enum logic [1:0] {Y, CB, CR, EOI} kind_t;
   |mcu
      @1
         // BEGIN-STITCH
         $reset = $_reset;
         $start = $_start;
         $img_end = $_end;
         $width[15:0] = $_width;
         $mode[1:0] = $_mode;
         $valid = $_valid;
         $data[31:0] = $_data;
         $lookup_valid = $_lookup_valid;
         $lookup_width[4:0] = $_lookup_width;
         $lookup_value[7:0] = $_lookup_value;
         $space = $_space;
         // END-STITCH
         // The sequence: a block's codes, or after the image's last block, end-of-image blocks (until the image ends).
         $clear = $reset || $start;
         $begin = $State == IDLE && $space && ($EndOfImage || $valid);  // A block starts.
         $output = $State == OUTPUT;
         $end_block = $State == END_BLOCK;
         $State[2:0] <= $clear ? IDLE :
                        $State == IDLE      ? ($begin ? ($EndOfImage ? END_IMAGE : FETCH) : IDLE) :
                        $State == FETCH     ? ($CoeffIdx >= 63 ? END_BLOCK : $valid ? LOOKUP : FETCH) :
                        $State == LOOKUP    ? ($lookup_valid ? OUTPUT : LOOKUP) :
                        $output             ? FETCH :
                        $end_block          ? IDLE :
                        $State == END_IMAGE ? ($img_end ? END_IMAGE : IDLE) :
                                              $State;
         $First <= $reset || $State == IDLE ? 1'b1 : $output ? 1'b0 : $First;  // The block's first code (its DC's).

         // The lookup: the code's length and symbol (run of zeros [7:4], coefficient size in bits [3:0]), and the 16
         // bits after the code.
         $lookup_req = $State == FETCH && $valid;
         $lookup_table[1:0] = {$Kind != Y, ! $First};
         $lookup_input[15:0] = $data[31:16];
         $take = $State == LOOKUP && $lookup_valid;
         ?$take
            $Width[4:0] <= $lookup_width;
            $Symbol[7:0] <= $lookup_value;
            $Rest[15:0] <= $data >> (16 - $lookup_width);
         $size[3:0] = $Symbol[3:0];
         $pop[5:0] = $output ? $Width + $size : 6'd0;

         // The coefficient: its size's bits, sign-extended as T.81 F.2.2.1's EXTEND does (a leading 0 is negative); a
         // DC coefficient's added to its component's previous DC (/pred, reset at each image's start).
         $raw[15:0] = $Rest >> (16 - $size);
         $extended[15:0] = $size != 0 && ! $raw[$size - 4'd1] ? $raw - (16'd1 << $size) + 16'd1 : $raw;
         $value[15:0] = $extended + ($CoeffIdx == 0 ? /pred[$Kind]$Dc : 16'd0);
         $Coeff[15:0] <= $output ? $value : $Coeff;
         $BlockDc[15:0] <= $output && $CoeffIdx == 0 ? $value : $BlockDc;
         /pred[2:0]
            $Dc[15:0] <= |mcu$start ? 16'd0 : |mcu$end_block && |mcu$Kind == #pred ? |mcu$BlockDc : $Dc;

         // The coefficient index (64 at the block's end; at most 79): a step per code after the DC's, plus an AC
         // code's run of zeros (ZRL, F0: 15 and its own step), or to 64 at an end of block (EOB, 00).
         $CoeffIdx[6:0] <= $clear || $end_block ? 7'd0 :
                           $State == FETCH && ! $First && $valid ? $CoeffIdx + 7'd1 :
                           $output && $CoeffIdx != 0 ? ($Symbol == 8'h00 ? 7'd64 : $CoeffIdx + $Symbol[7:4]) :
                                                       $CoeffIdx;

         // Output, the cycle after OUTPUT (an EOB code's: not valid), or each cycle of an end-of-image block.
         $Push <= $reset ? 1'b0 : $output || $State == END_IMAGE;
         $out_valid = $Push && $CoeffIdx < 64;
         $out_idx[5:0] = $CoeffIdx[5:0];
         $out_eob = $end_block || $State == END_IMAGE && $Push;

         // The block's id: its kind, and in 4:2:0 its index in the MCU (0-3: Y, 4: Cb, 5: Cr), in the scan's order
         // of blocks within MCUs (monochrome: Y; 4:4:4: Y Cb Cr; 4:2:0: four Y blocks, a 2x2 square, then Cb and Cr).
         $Kind[1:0] <= $clear ? Y :
                       $begin && $EndOfImage ? EOI :
                       $mode == MONOCHROME ? Y :
                       $mode == YCBCR_444 && $end_block ? ($Kind == CR ? Y : $Kind + 2'd1) :
                       $mode == YCBCR_420 && $end_block ? ($McuIdx == 3 ? CB : $McuIdx == 4 ? CR : Y) :
                                                          $Kind;
         $McuIdx[2:0] <= $clear || $begin && $EndOfImage ? 3'd0 :
                         $mode == YCBCR_420 && $end_block ? ($McuIdx == 5 ? 3'd0 : $McuIdx + 3'd1) :
                                                            $McuIdx;
         // The block's position. Monochrome and 4:4:4 step a block at a time (at the end of an MCU's last block);
         // 4:2:0 places each Y block in its MCU's 2x2 square as it starts, from $Ycount (the Y blocks started in the
         // MCU row, four per MCU) and $McuRow (the MCU row's top block row). The image ends at the end of the last
         // block row (in 4:2:0, as the last MCU's Cr block starts).
         $blocks_x[15:0] = ($width + 16'd7) >> 3;  // Blocks across.
         $next_x[15:0] = $BlockX + 16'd1;
         $y_next[15:0] = $Ycount + 16'd1;
         $row_end = $next_x == $blocks_x;
         $mcu_row_end = $y_next == 2 * $blocks_x;
         $step = $end_block && ($mode == MONOCHROME || $mode == YCBCR_444 && $Kind == CR);
         $place = $begin && $mode == YCBCR_420 && $Kind == Y;
         $place_y = $place && $McuIdx < 4;
         $BlockX[15:0] <= $clear ? 16'd0 :
                          $step ? ($row_end ? 16'd0 : $next_x) :
                          $place ? {$Ycount[15:2], 1'b0} + $McuIdx[0] :
                                   $BlockX;
         $BlockY[15:0] <= $clear ? 16'd0 :
                          $step && $row_end ? $BlockY + 16'd1 :
                          $place ? $McuRow + $McuIdx[1] :
                                   $BlockY;
         $Ycount[15:0] <= $clear ? 16'd0 : $place_y ? ($mcu_row_end ? 16'd0 : $y_next) : $Ycount;
         $McuRow[15:0] <= $clear ? 16'd0 : $place_y && $mcu_row_end ? $McuRow + 16'd2 : $McuRow;
         $EndOfImage <= $clear ? 1'b0 :
                        ($step || $begin && $mode == YCBCR_420 && $Kind == CR) && $img_end && $row_end ? 1'b1 :
                                                                                                $EndOfImage;
         $id[31:0] = {$Kind, $BlockY[13:0], $BlockX};
// END-CORE
// END-COMPONENT

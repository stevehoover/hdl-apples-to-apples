\m5_TLV_version 1d --clkAlways: tl-x.org
\SV
   // core_jpeg's jpeg_input (../SPEC.md) in TL-Verilog: a macro, one |parse stage, instantiated in a drop-in module
   // with the original's ports. A byte of the input word per cycle feeds a marker/segment parser, header-field
   // state, and the three output streams.
// BEGIN-COMPONENT
\TLV jpeg_input($_reset, $_valid, $_word, $_strb, $_last, $_dqt_accept, $_dht_accept, $_data_accept)
   // |parse@1: takes AXI-Stream words ($_valid, $_word, $_strb, $_last; $word_accept), and outputs the image's
   // $Start, $img_end, $Width, $Height, $Mode and /comp[2:0]$Table, and the bytes ($byte, or $Data for entropy-coded
   // data) of the DQT, DHT and entropy-coded streams ($dqt_valid, $dht_valid, $data_valid; $seg_last, $data_last;
   // accepted when $_dqt_accept, $_dht_accept, $_data_accept).
   \SV_plus
      // BEGIN-CORE
      // What the parser is in: before an image, between segments, a segment's header and body, or entropy-coded data.
      typedef enum logic [2:0] {IDLE, ACTIVE, ECS, SKIP, DQT, DHT, SOF, SOS} kind_t;
      typedef enum logic [1:0] {MONOCHROME, YCBCR_444, YCBCR_420, UNSUPPORTED} mode_t;
      // END-CORE
   |parse
      @1
         $reset = $_reset;
         $valid = $_valid;
         $word[31:0] = $_word;
         $strb[3:0] = $_strb;
         $last = $_last;
         // BEGIN-CORE
         // The current byte of the input word. A word is accepted with its last byte (or its first, if last).
         $byte[7:0] = $strb[$ByteIdx] ? $word[$ByteIdx * 8 +: 8] : 8'b0;
         $take = $valid && $accept;
         $flush = $reset || $take && $last;
         $ByteIdx[1:0] <= $flush ? 2'd0 : $take ? $ByteIdx + 2'd1 : $ByteIdx;
         $word_accept = ($ByteIdx == 2'd3 || $last) && $accept;

         // Markers: FF, then a code.
         $Prev[7:0] <= $flush ? 8'd0 : $take ? $byte : $Prev;
         $marker = $valid && $Prev == 8'hFF;
         $soi = $marker && $byte == 8'hD8;
         $eoi = $marker && $byte == 8'hD9;
         $sos = $marker && $byte == 8'hDA;
         $sof0 = $marker && $byte == 8'hC0;
         $stuffed = $marker && $byte == 8'h00;
         // Between segments, where a marker leads (skipping SOF2, DRI, RSTn, APPn and COM).
         $marked[2:0] = $eoi ? IDLE : $sos ? SOS : $sof0 ? SOF :
                        ! $marker ? ACTIVE :
                        $byte == 8'hDB ? DQT :
                        $byte == 8'hC4 ? DHT :
                        $byte == 8'hC2 || $byte == 8'hDD || $byte[7:3] == 5'b11010 || $byte[7:4] == 4'hE ||
                           $byte == 8'hFE ? SKIP :
                                            ACTIVE;

         // A segment has two length bytes ($Hdr counts them down), then a body of $Len bytes.
         // (Only the length's low byte counts, as in the original.)
         $body = $Hdr == 2'd0;
         $payload = $body && $Kind >= SKIP && $take;  // A segment body's byte (the kinds from SKIP are segments).
         $seg_end = $payload && $Len <= 16'd1;
         $Kind[2:0] <= $flush ? IDLE :
                       $Kind == IDLE   ? ($soi ? ACTIVE : IDLE) :
                       $Kind == ACTIVE ? $marked :
                       $Kind == ECS    ? ($eoi ? IDLE : ECS) :
                       $seg_end        ? ($Kind == SOS ? ECS : ACTIVE) :
                                         $Kind;
         $Hdr[1:0] <= $Kind == ACTIVE ? 2'd2 : $valid && ! $body ? $Hdr - 2'd1 : $Hdr;
         $Len[15:0] <= $Hdr == 2'd1 && $valid ? {8'd0, $byte} - 16'd2 :
                       $payload ? $Len - 16'd1 :
                                  $Len;
         $seg_last = $last || $Len == 16'd1;

         // Output streams. The input waits for the stream its byte goes to.
         $dqt = $body && $Kind == DQT;
         $dht = $body && $Kind == DHT;
         $ecs = $Kind == ECS;
         $accept = $dqt ? $_dqt_accept :
                   $dht ? $_dht_accept :
                   $ecs ? $_data_accept || $stuffed :
                          1'b1;
         $dqt_valid = $valid && $dqt;
         $dht_valid = $valid && $dht;
         // Entropy-coded data goes out a byte behind, so that EOI marks its last byte, without the 00 stuffed after
         // each FF.
         $shift = $valid && $_data_accept;
         $Pending <= $reset ? 1'b0 :
                     $shift ? $ecs && ! $stuffed && ! $eoi :
                     ! $ecs ? 1'b0 :
                              $Pending;
         ?$shift
            $Data[7:0] <= $byte;
         $data_valid = $Pending && $valid && ! $eoi;
         $data_last = $Pending && $eoi;

         // The frame header (SOF0): fields at byte $Idx of its body (written while not valid too, as in the
         // original), cleared by any SOF0 marker.
         $sof = $body && $Kind == SOF;
         $Idx[5:0] <= ! $body ? 6'd0 : $sof && $take ? $Idx + 6'd1 : $Idx;
         $clear = $reset || $sof0;
         $field = $clear || $sof;
         ?$field
            $Height[15:0] <= $clear ? 16'd0 :
                             $Idx == 6'd1 ? {$byte, 8'd0} :
                             $Idx == 6'd2 ? {$Height[15:8], $byte} :
                                            $Height;
            $Width[15:0] <= $clear ? 16'd0 :
                            $Idx == 6'd3 ? {$byte, 8'd0} :
                            $Idx == 6'd4 ? {$Width[15:8], $byte} :
                                           $Width;
            $Comps[7:0] <= $clear ? 8'd0 : $Idx == 6'd5 ? $byte : $Comps;
            /comp[2:0]  // Y, Cb, Cr: sampling factors (horizontal, vertical) and quantization table.
               $Factors[7:0] <= |parse$clear ? 8'd0 : |parse$Idx == 7 + 3 * #comp ? |parse$byte : $Factors;
               $Table[1:0] <= |parse$clear ? 2'd0 : |parse$Idx == 8 + 3 * #comp ? |parse$byte[1:0] : $Table;
         $chroma_full = /comp[1]$Factors == 8'h11 && /comp[2]$Factors == 8'h11;
         $mode[1:0] = $Comps == 8'd1 ? MONOCHROME :
                      $Comps != 8'd3 || ! $chroma_full ? UNSUPPORTED :
                      /comp[0]$Factors == 8'h11 ? YCBCR_444 :
                      /comp[0]$Factors == 8'h22 ? YCBCR_420 :
                                                  UNSUPPORTED;
         $Mode[1:0] <= $clear ? UNSUPPORTED : $Kind == SOF && $seg_end && ! $last ? $mode : $Mode;

         // Image start (SOI to SOS) and end (from EOI to the next SOI).
         $new_image = $Kind == IDLE && $soi;
         $Start <= $reset ? 1'b0 : $new_image ? 1'b1 : $sos ? 1'b0 : $Start;
         $img_end = $Done || $eoi;
         $Done <= $reset ? 1'b1 : $new_image ? 1'b0 : $eoi ? 1'b1 : $Done;
         // END-CORE
// END-COMPONENT
\SV
   module jpeg_input (
      input clk_i, rst_i, inport_valid_i,
      input [31:0] inport_data_i,
      input [3:0] inport_strb_i,
      input inport_last_i, dqt_cfg_accept_i, dht_cfg_accept_i, data_accept_i,
      output inport_accept_o, img_start_o, img_end_o,
      output [15:0] img_width_o, img_height_o,
      output [1:0] img_mode_o, img_dqt_table_y_o, img_dqt_table_cb_o, img_dqt_table_cr_o,
      output dqt_cfg_valid_o,
      output [7:0] dqt_cfg_data_o,
      output dqt_cfg_last_o, dht_cfg_valid_o,
      output [7:0] dht_cfg_data_o,
      output dht_cfg_last_o, data_valid_o,
      output [7:0] data_data_o,
      output data_last_o);
   wire clk = clk_i;  // (SandPiper's flip-flops use clk.)
\TLV
   m5+jpeg_input(*rst_i, *inport_valid_i, *inport_data_i, *inport_strb_i, *inport_last_i, *dqt_cfg_accept_i,
                 *dht_cfg_accept_i, *data_accept_i)
   |parse
      @1
         *inport_accept_o = $word_accept;
         *img_start_o = $Start;
         *img_end_o = $img_end;
         *img_width_o = $Width;
         *img_height_o = $Height;
         *img_mode_o = $Mode;
         *img_dqt_table_y_o = /comp[0]$Table;
         *img_dqt_table_cb_o = /comp[1]$Table;
         *img_dqt_table_cr_o = /comp[2]$Table;
         *dqt_cfg_valid_o = $dqt_valid;
         *dqt_cfg_data_o = $byte;
         *dqt_cfg_last_o = $seg_last;
         *dht_cfg_valid_o = $dht_valid;
         *dht_cfg_data_o = $byte;
         *dht_cfg_last_o = $seg_last;
         *data_valid_o = $data_valid;
         *data_data_o = $Data;
         *data_last_o = $data_last;
\SV
   endmodule

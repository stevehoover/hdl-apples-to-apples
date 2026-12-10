\m5_TLV_version 1d --clkAlways: tl-x.org
\SV
   // core_jpeg's jpeg_bitbuffer: the scan's bytes into an eight-byte circular buffer, and its next 32 bits out, from
   // any bit position: the decoder consumes a Huffman code and its coefficient's bits (up to 31) at once.
// BEGIN-COMPONENT
// BEGIN-CORE
// BEGIN-STITCH
\TLV jpeg_bitbuffer($_reset, $_start, $_valid, $_data, $_last, $_pop)
   // |bits@1: takes the scan's bytes ($_valid, $_data, while $accept; $_last: the scan has ended, with no byte) and
   // offers its next 32 bits ($out_valid, $out, the first in bit 31), of which the consumer takes $_pop. Output is
   // valid with at least 32 bits buffered, or any after the scan's end. $_start (an image start) empties it.
   |bits
      @1
         $reset = $_reset;
         $start = $_start;
         $valid = $_valid;
         $data[7:0] = $_data;
         $last = $_last;
         $pop_bits[5:0] = $_pop;
         // END-STITCH
         // Pointers in bits (byte [5:3], bit [2:0]), and the bits buffered.
         $clear = $reset || $start;
         $accept = $Count <= 56;
         $out_valid = $Count >= 32 || $Drain && $Count != 0;
         $push = $valid && $accept;
         $pop = $out_valid && $pop_bits != 0;
         $WrPtr[5:0] <= $clear ? 6'd0 : $push ? $WrPtr + 6'd8 : $WrPtr;
         $RdPtr[5:0] <= $clear ? 6'd0 : $pop ? $RdPtr + $pop_bits : $RdPtr;
         $Count[6:0] <= $clear ? 7'd0 : $push || $pop ? $Count + ($push ? 7'd8 : 7'd0) - ($pop ? $pop_bits : 6'd0) :
                                                       $Count;
         $Drain <= $clear ? 1'b0 : $last ? 1'b1 : $Drain;  // The scan has ended.
         // BEGIN-LIBRARY
         /entry[7:0]
            $write = |bits$push && ! |bits$clear && |bits$WrPtr[5:3] == #entry;
            ?$write
               $Value[7:0] <= |bits$data;
         // END-LIBRARY
         // The five bytes from the read pointer's, shifted to its bit.
         $rd[2:0] = $RdPtr[5:3];
         $window[39:0] = {/entry[$rd]$Value, /entry[$rd + 3'd1]$Value, /entry[$rd + 3'd2]$Value,
                          /entry[$rd + 3'd3]$Value, /entry[$rd + 3'd4]$Value} << $RdPtr[2:0];
         $out[31:0] = $window[39:8];
// END-CORE
// END-COMPONENT

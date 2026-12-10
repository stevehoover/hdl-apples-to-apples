\m5_TLV_version 1d: tl-x.org
\SV
   // The jpeg-output design's FIFO (../../jpeg-output/tl-verilog/fifo.tlv), copied as a team reuses its own
   // components: the output stage's block-id FIFO (jpeg_output.tlv). An eight-entry FIFO that counts its entries, as
   // the SystemVerilog reference's output FIFO does, where the 2-D IDCT's (fifo.tlv) gives its pointers a wrap bit.
   // Renamed from fifo, which that one is called too. It's library code, interface included (METRICS.md "Code
   // tiers").
// BEGIN-COMPONENT
// BEGIN-CORE
// BEGIN-LIBRARY
\TLV output_fifo(/_fifo, #_width, $_push, $_pop, $_in, $_reset)
   // An 8-entry FIFO of #_width-bit $data. (The flow library's FIFOs bypass when empty and accept when full if
   // popping, so they don't fit the spec.)
   /_fifo
      $ready = $Count != 8;
      $valid = $Count != 0;
      $push = $_push && $ready;
      $pop = $_pop && $valid;
      $Wr[2:0] <= $_reset ? 3'd0 : $push ? $Wr + 1 : $Wr;
      $Rd[2:0] <= $_reset ? 3'd0 : $pop ? $Rd + 1 : $Rd;
      $Count[3:0] <= $_reset ? 4'd0 : $Count + $push - $pop;
      /entry[7:0]
         $write = /_fifo$push && /_fifo$Wr == #entry;
         ?$write
            $Data[#_width-1:0] <= $_in;
      $data[#_width-1:0] = /entry[$Rd]$Data;
// END-LIBRARY
// END-CORE
// END-COMPONENT

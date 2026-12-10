\m5_TLV_version 1d: tl-x.org
\SV
   // An eight-entry FIFO: the UART design's TL-Verilog macro (../../uart/tl-verilog/uart.tlv), copied as a team
   // reuses its own components; here the 2-D IDCT's block-id FIFO (jpeg_idct.tlv). Only the code-tier markers differ:
   // here it's library code, interface included (METRICS.md "Code tiers").
// BEGIN-COMPONENT
// BEGIN-CORE
// BEGIN-LIBRARY
\TLV fifo(/_fifo, #_width, $_push, $_pop, $_in, $_reset)
   // An 8-entry FIFO of #_width-bit $data. (The flow library's FIFOs bypass when empty and accept when full if
   // popping, so they don't fit the spec.) Write and read pointers have a wrap bit, to tell full from empty.
   /_fifo
      $ready = $Wr != {! $Rd[3], $Rd[2:0]};
      $valid = $Wr != $Rd;
      $push = $_push && $ready;
      $pop = $_pop && $valid;
      $Wr[3:0] <= $_reset ? 4'd0 : $push ? $Wr + 1 : $Wr;
      $Rd[3:0] <= $_reset ? 4'd0 : $pop ? $Rd + 1 : $Rd;
      /entry[7:0]
         $write = /_fifo$push && /_fifo$Wr[2:0] == #entry;
         ?$write
            $Data[#_width-1:0] <= $_in;
      $data[#_width-1:0] = /entry[$Rd[2:0]]$Data;
// END-LIBRARY
// END-CORE
// END-COMPONENT

\m5_TLV_version 1d: tl-x.org
\SV
   // An eight-entry FIFO: the UART design's TL-Verilog macro (../../uart/tl-verilog/uart.tlv), copied as a team
   // reuses its own components; here the output stage's block-id FIFO (jpeg_output.tlv). It differs in counting its
   // entries, as the SystemVerilog reference's FIFO does, rather than giving its pointers a wrap bit. It's library
   // code, interface included (METRICS.md "Code tiers").
// BEGIN-COMPONENT
// BEGIN-CORE
// BEGIN-LIBRARY
\TLV fifo(/_fifo, #_width, $_push, $_pop, $_in, $_reset)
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

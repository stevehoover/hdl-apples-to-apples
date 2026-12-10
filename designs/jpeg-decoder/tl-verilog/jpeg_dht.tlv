\m5_TLV_version 1d --clkAlways: tl-x.org
\SV
   // core_jpeg's jpeg_dht in the host's configuration (SUPPORT_WRITABLE_DHT = 0): the four standard Huffman tables of
   // ITU T.81 Annex K, generated at elaboration from the standard's own definitions, and a lookup registered for a
   // cycle. (DHT segments are accepted and ignored: jpeg_core accepts them itself.) TL-Verilog's elaboration-time
   // computation is SystemVerilog's (constant functions in \SV_plus), so the tables are built as the SystemVerilog
   // reference builds them; a replicated scope looks a code up in each.
// BEGIN-COMPONENT
// BEGIN-CORE
// BEGIN-STITCH
\TLV jpeg_dht($_reset, $_req, $_table, $_input)
   // |dht@1: looks up the next 16 bits of the scan ($_input) in table $_table (luminance DC, luminance AC,
   // chrominance DC, chrominance AC) when $_req, giving a cycle later $Valid, $Width (the matching code's length, 0
   // if none matches) and $Value (its symbol). Its \SV_plus declarations are module-level (it's instantiated at the
   // top), as constant functions can't be declared in a generate block (a scope).
   // END-STITCH
   \SV_plus
      // The tables (T.81 K.3-K.6): BITS, the number of codes of each length 1-16, and HUFFVAL, the symbols in code
      // order, the first listed first. In the AC tables, the symbols of the 16-bit codes are left out: they're every
      // other run/size symbol, in increasing order (build).
      localparam int Y_DC_BITS [1:16] = '{0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0};
      localparam Y_DC_HUFFVAL = 96'h00_01_02_03_04_05_06_07_08_09_0A_0B;
      localparam int Y_AC_BITS [1:16] = '{0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125};
      localparam Y_AC_HUFFVAL = {128'h01_02_03_00_04_11_05_12_21_31_41_06_13_51_61_07,
                                 128'h22_71_14_32_81_91_A1_08_23_42_B1_C1_15_52_D1_F0, 40'h24_33_62_72_82};
      localparam int C_DC_BITS [1:16] = '{0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0};
      localparam C_DC_HUFFVAL = 96'h00_01_02_03_04_05_06_07_08_09_0A_0B;
      localparam int C_AC_BITS [1:16] = '{0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119};
      localparam C_AC_HUFFVAL = {128'h00_01_02_03_11_04_05_21_31_06_12_41_51_07_61_71,
                                 128'h13_22_32_81_08_14_42_91_A1_B1_C1_09_23_33_52_F0,
                                 88'h15_62_72_D1_0A_16_24_34_E1_25_F1};

      // A table's codes (T.81 Annex C), in code order: the symbols, in HUFFVAL's order (its `listed`, then every
      // other run/size symbol), take consecutive codes of each length in turn, and each length's first code is the
      // previous length's next one, doubled. (Width 0: no code.)
      typedef struct packed {
         logic [4:0]  width;
         logic [15:0] code;
         logic [7:0]  symbol;
      } entry_t;
      function automatic entry_t [0:255] build(int bits [1:16], logic [2047:0] huffval, int listed);
         logic [255:0] is_listed = '0;
         logic [15:0] code = 0;
         int k, n = 0;
         build = '0;
         foreach (bits[len]) n += bits[len];
         for (k = 0; k < listed; k++) begin
            build[k].symbol = huffval[8 * (listed - 1 - k) +: 8];
            is_listed[build[k].symbol] = 1;
         end
         for (int s = 0; k < n; s++)  // Run/size symbols: a run of zeros (s[7:4]) and a coefficient's size 1-10.
            if (s % 16 inside {[1:10]} && !is_listed[s]) build[k++].symbol = 8'(s);
         k = 0;
         for (int len = 1; len <= 16; len++, code <<= 1)
            for (int j = 0; j < bits[len]; j++, code++, k++) begin
               build[k].width = 5'(len);
               build[k].code = code;
            end
      endfunction
      localparam entry_t [0:3][0:255] TABLES = {build(Y_DC_BITS, Y_DC_HUFFVAL, \$bits(Y_DC_HUFFVAL) / 8),
                                                build(Y_AC_BITS, Y_AC_HUFFVAL, \$bits(Y_AC_HUFFVAL) / 8),
                                                build(C_DC_BITS, C_DC_HUFFVAL, \$bits(C_DC_HUFFVAL) / 8),
                                                build(C_AC_BITS, C_AC_HUFFVAL, \$bits(C_AC_HUFFVAL) / 8)};
      // A lookup compares the next 16 bits with every code of table t (they're prefix-free, so at most one matches),
      // giving its length and symbol, or 0.
      function automatic logic [12:0] lookup(int t, logic [15:0] bits);
         lookup = '0;
         for (int i = 0; i < 256; i++)
            if (TABLES[t][i].width != 0 && bits >> (16 - TABLES[t][i].width) == TABLES[t][i].code)
               lookup = {TABLES[t][i].width, TABLES[t][i].symbol};
      endfunction
   |dht
      @1
         // BEGIN-STITCH
         $reset = $_reset;
         $req = $_req;
         $table[1:0] = $_table;
         $input[15:0] = $_input;
         // END-STITCH
         /huff[3:0]
            $found[12:0] = lookup(#huff, |dht$input);
         $Valid <= $reset ? 1'b0 : $req;
         ?$req
            $Width[4:0] <= /huff[$table]$found[12:8];
            $Value[7:0] <= /huff[$table]$found[7:0];
// END-CORE
// END-COMPONENT

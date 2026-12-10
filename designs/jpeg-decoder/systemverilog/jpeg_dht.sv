// core_jpeg's jpeg_dht in the host's configuration (SUPPORT_WRITABLE_DHT = 0): the four standard Huffman tables of
// ITU T.81 Annex K, generated at elaboration from the standard's own definitions (jpeg_dht_table), and a lookup
// registered for a cycle. (The original's DHT configuration port only accepts and ignores DHT segments here, so it's
// left out: jpeg_core accepts them itself.)

// BEGIN-COMPONENT
// BEGIN-CORE
// BEGIN-STITCH
module jpeg_dht (
   input  logic        clk_i, rst_i,
   input  logic        lookup_req_i,
   input  logic [1:0]  lookup_table_i,  // Luminance DC, luminance AC, chrominance DC, chrominance AC.
   input  logic [15:0] lookup_input_i,  // The next 16 bits of the scan.
   output logic        lookup_valid_o,  // The request's result, a cycle later:
   output logic [4:0]  lookup_width_o,  // the matching code's length (0 if none matches),
   output logic [7:0]  lookup_value_o   // and its symbol.
);
   // END-STITCH
   // The tables (T.81 K.3-K.6): BITS, the number of codes of each length 1-16, and HUFFVAL, the symbols in code
   // order, the first listed first. In the AC tables, the symbols of the 16-bit codes are left out: they're every
   // other run/size symbol, in increasing order (jpeg_dht_table).
   localparam int Y_DC_BITS [1:16] = '{0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0};
   localparam Y_DC_HUFFVAL = 96'h00_01_02_03_04_05_06_07_08_09_0A_0B;
   localparam int Y_AC_BITS [1:16] = '{0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125};
   localparam Y_AC_HUFFVAL = {128'h01_02_03_00_04_11_05_12_21_31_41_06_13_51_61_07,
                              128'h22_71_14_32_81_91_A1_08_23_42_B1_C1_15_52_D1_F0, 40'h24_33_62_72_82};
   localparam int C_DC_BITS [1:16] = '{0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0};
   localparam C_DC_HUFFVAL = 96'h00_01_02_03_04_05_06_07_08_09_0A_0B;
   localparam int C_AC_BITS [1:16] = '{0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119};
   localparam C_AC_HUFFVAL = {128'h00_01_02_03_11_04_05_21_31_06_12_41_51_07_61_71,
                              128'h13_22_32_81_08_14_42_91_A1_B1_C1_09_23_33_52_F0, 88'h15_62_72_D1_0A_16_24_34_E1_25_F1};

   // BEGIN-STITCH
   logic [4:0] width [4];
   logic [7:0] value [4];
   jpeg_dht_table #(.BITS(Y_DC_BITS), .HUFFVAL(Y_DC_HUFFVAL)) u_y_dc (
      .code_i(lookup_input_i), .width_o(width[0]), .symbol_o(value[0]));
   jpeg_dht_table #(.BITS(Y_AC_BITS), .HUFFVAL(Y_AC_HUFFVAL)) u_y_ac (
      .code_i(lookup_input_i), .width_o(width[1]), .symbol_o(value[1]));
   jpeg_dht_table #(.BITS(C_DC_BITS), .HUFFVAL(C_DC_HUFFVAL)) u_c_dc (
      .code_i(lookup_input_i), .width_o(width[2]), .symbol_o(value[2]));
   jpeg_dht_table #(.BITS(C_AC_BITS), .HUFFVAL(C_AC_HUFFVAL)) u_c_ac (
      .code_i(lookup_input_i), .width_o(width[3]), .symbol_o(value[3]));
   // END-STITCH

   always_ff @(posedge clk_i) begin
      lookup_valid_o <= rst_i ? 1'b0 : lookup_req_i;
      if (lookup_req_i) begin
         lookup_width_o <= width[lookup_table_i];
         lookup_value_o <= value[lookup_table_i];
      end
   end
   // END-CORE
endmodule

// A Huffman table (T.81 Annex C), its codes built at elaboration: the symbols, in HUFFVAL's order, take consecutive
// codes of each length in turn, and each length's first code is the previous length's next one, doubled. A lookup
// compares the next 16 bits with every code (they're prefix-free, so at most one matches).
// BEGIN-CORE
// BEGIN-STITCH
module jpeg_dht_table #(
   parameter int BITS [1:16] = '{default: 0},
   parameter HUFFVAL = 8'h00  // The symbols listed (its width gives their number), then every other run/size symbol.
) (
   input  logic [15:0] code_i,
   output logic [4:0]  width_o,
   output logic [7:0]  symbol_o
);
   // END-STITCH
   function automatic int count();
      int n = 0;
      foreach (BITS[len]) n += BITS[len];
      return n;
   endfunction
   localparam int N = count(), LISTED = $bits(HUFFVAL) / 8;

   typedef struct packed {
      logic [4:0]  width;
      logic [15:0] code;
      logic [7:0]  symbol;
   } entry_t;
   function automatic entry_t [N-1:0] build();
      logic [255:0] listed = '0;
      logic [15:0] code = 0;
      int k = 0;
      for (k = 0; k < LISTED; k++) begin
         build[k].symbol = HUFFVAL[8 * (LISTED - 1 - k) +: 8];
         listed[build[k].symbol] = 1;
      end
      for (int s = 0; k < N; s++)  // Run/size symbols: a run of zeros (s[7:4]) and a coefficient's size 1-10.
         if (s % 16 inside {[1:10]} && !listed[s]) build[k++].symbol = 8'(s);
      k = 0;
      for (int len = 1; len <= 16; len++, code <<= 1)
         for (int j = 0; j < BITS[len]; j++, code++, k++) begin
            build[k].width = 5'(len);
            build[k].code = code;
         end
   endfunction
   localparam entry_t [N-1:0] TABLE = build();

   always_comb begin
      {width_o, symbol_o} = '0;
      foreach (TABLE[i])
         if (code_i >> (16 - TABLE[i].width) == TABLE[i].code)
            {width_o, symbol_o} = {TABLE[i].width, TABLE[i].symbol};
   end
   // END-CORE
endmodule
// END-COMPONENT

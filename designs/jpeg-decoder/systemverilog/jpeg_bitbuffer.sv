// core_jpeg's jpeg_bitbuffer: the scan's bytes into an eight-byte circular buffer, and its next 32 bits out, from
// any bit position: the decoder consumes a Huffman code and its coefficient's bits (up to 31) at once. Output is
// valid with at least 32 bits buffered, or any after the scan's end. (The original's unused ports are left out.)

// BEGIN-COMPONENT
// BEGIN-CORE
// BEGIN-STITCH
module jpeg_bitbuffer (
   input  logic        clk_i, rst_i,
   input  logic        img_start_i,     // Empties the buffer.
   input  logic        inport_valid_i,
   input  logic [7:0]  inport_data_i,
   input  logic        inport_last_i,   // The scan has ended (with no byte).
   input  logic [5:0]  outport_pop_i,   // Bits consumed (when valid).
   output logic        inport_accept_o,
   output logic        outport_valid_o,
   output logic [31:0] outport_data_o   // The next 32 bits, the first in bit 31.
);
   // END-STITCH
   logic [7:0] ram [8];
   logic [5:0] wr_ptr, rd_ptr;  // In bits: byte [5:3], bit [2:0].
   logic [6:0] count;           // Bits buffered.
   logic       drain;           // The scan has ended.

   wire push = inport_valid_i && inport_accept_o;
   wire pop = outport_valid_o && outport_pop_i != 0;
   assign inport_accept_o = count <= 56;
   assign outport_valid_o = count >= 32 || drain && count != 0;

   always_ff @(posedge clk_i)
      if (rst_i || img_start_i) begin
         wr_ptr <= 0;
         rd_ptr <= 0;
         count <= 0;
         drain <= 0;
      end else begin
         if (push) begin
            ram[wr_ptr[5:3]] <= inport_data_i;
            wr_ptr <= wr_ptr + 8;
         end
         if (pop) rd_ptr <= rd_ptr + outport_pop_i;
         if (push || pop) count <= count + (push ? 7'd8 : 7'd0) - (pop ? 7'(outport_pop_i) : 7'd0);
         if (inport_last_i) drain <= 1;
      end

   // The five bytes from the read pointer's, shifted to its bit.
   logic [0:4][7:0] window;
   always_comb foreach (window[k]) window[k] = ram[3'(rd_ptr[5:3] + k)];
   wire [39:0] aligned = window << rd_ptr[2:0];
   assign outport_data_o = aligned[39:8];
   // END-CORE
endmodule
// END-COMPONENT

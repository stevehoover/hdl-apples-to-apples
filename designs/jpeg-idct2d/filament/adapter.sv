// Filament adds clock and reset ports named clk and reset (fixed names) to every component, so this wrapper gives the
// Filament top (JpegIdct2d) core_jpeg's names for them. It also connects the image start and end of block to the
// ports that type them at the later stages they reach (jpeg_idct2d.fil's header says why); the other ports match by
// name.
module jpeg_idct (
   input         clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
   input  [15:0] inport_data_i,
   input  [5:0]  inport_idx_i,
   input         inport_eob_i,
   input  [31:0] inport_id_i,
   input         outport_accept_i,
   output        inport_accept_o, outport_valid_o,
   output [31:0] outport_data_o,
   output [5:0]  outport_idx_o,
   output [31:0] outport_id_o
);
   JpegIdct2d filament (.clk(clk_i), .reset(rst_i), .img_start_rows(img_start_i), .img_start_cols(img_start_i),
                        .inport_eob_ids(inport_eob_i), .*);
endmodule

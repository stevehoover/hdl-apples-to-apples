// core_jpeg's 1-D IDCTs, jpeg_idct_x (rows) and jpeg_idct_y (columns) (../SPEC.md), in SystemVerilog: one
// parameterized module, idct_1d, and two thin wrappers that give it the host's names and ports. The differences are
// value parameters, the language's ordinary means of specializing a module: INPUT_WIDTH (the inputs' width, which
// the port's signed type sign-extends to 32 bits), OUT_SHIFT (the results' arithmetic right shift) and TRANSPOSE (the
// output index column-major, an elaboration-time select). A type parameter could carry the input type instead; a
// width is the more usual idiom, and the original's own parameter names now do what they say. Reset clears
// only the sequencing (valids, read-out): the datapath registers only ever hold the row in flight.

// BEGIN-COMPONENT
module idct_1d #(parameter int INPUT_WIDTH = 16, parameter int OUT_SHIFT = 11, parameter bit TRANSPOSE = 0) (
   input  logic clk_i, rst_i,
   input  logic img_start_i,               // Restarts the output index.
   input  logic inport_valid_i,
   input  logic signed [INPUT_WIDTH-1:0] inport_data_i [4],
   input  logic [2:0] inport_idx_i,        // Of the row's eight input cycles.
   output logic outport_valid_o,
   output logic [31:0] outport_data_o,
   output logic [5:0] outport_idx_o
);
   // BEGIN-CORE
   typedef logic signed [31:0] word_t;
   localparam word_t C1 = 4017, C2 = 3784, C3 = 3406, C4 = 2896, C5 = 2276, C6 = 1567, C7 = 799;  // cos(k pi/16) 4096

   // Stage 0: the five multipliers' operands, selected by the input index (i0: inputs 0 and 4's sum, then difference).
   word_t x [4], i0, a [5], b [5];
   always_comb foreach (x[k]) x[k] = inport_data_i[k];  // (Sign-extended.)
   always_ff @(posedge clk_i)
      case (inport_idx_i)
         0: begin i0 <= x[0] + x[2]; a[0:1] <= '{x[1], x[3]}; b[0:1] <= '{C2, C6}; end
         1: begin a <= '{x[0], x[3], x[2], x[1], i0}; b <= '{C1, C7, C5, C3, C4}; end
         2: i0 <= x[0] - x[2];
         3, 4: begin a[0:3] <= '{x[0], x[3], x[2], x[1]}; b[0:3] <= '{C7, C1, C3, C5}; end
         5: begin a[0:1] <= '{x[1], x[3]}; b[0:1] <= '{C6, C2}; a[4] <= i0; b[4] <= C4; end
         default: ;
      endcase

   // Stages 1 and 2: the products, registered twice.
   word_t mul_q [5], mul [5];
   always_ff @(posedge clk_i) begin
      foreach (mul_q[k]) mul_q[k] <= a[k] * b[k];
      mul <= mul_q;
   end

   // Each input cycle's valid and index, along stages 0-3.
   logic [3:0] stg_valid;
   logic [3:0][2:0] stg_idx;
   always_ff @(posedge clk_i) begin
      stg_valid <= rst_i ? 0 : {stg_valid[2:0], inport_valid_i};
      stg_idx <= {stg_idx[2:0], inport_idx_i};
   end

   // Stage 3: the butterflies, sequenced by stage 2's index (registers reused: t0 holds s0, then t0, then s4; t3 holds
   // s3, t3, then s2; t4 holds s1 last; s5 and s6 end scaled by 1/sqrt(2) as 181/256).
   word_t s5, s6, s7, t0, t1, t2, t3, t4, t5, t6, t7, t6_5, t5_6;
   always_ff @(posedge clk_i)
      case (stg_idx[2])
         0: t3 <= mul[0] + mul[1];
         1: begin s7 <= mul[0] + mul[1]; s6 <= mul[2] + mul[3]; t0 <= mul[4]; end
         2: begin t0 <= t0 + t3; t3 <= t0 - t3; t7 <= s6 + s7; end
         3: t4 <= mul[0] - mul[1] + mul[2] - mul[3];
         4: begin t0 <= mul[0] - mul[1]; s5 <= mul[2] - mul[3]; end
         5: begin t3 <= mul[0] - mul[1]; t4 <= mul[4]; t5 <= t0 - s5; t6 <= s7 - s6; end
         6: begin t1 <= t4 + t3; t2 <= t4 - t3; t6_5 <= t6 - t5; t5_6 <= t5 + t6; end
         7: begin s5 <= t6_5 * 181 / 256; s6 <= t5_6 * 181 / 256; end
      endcase

   // Stage 4: the results, by stage 3's index (result 7 held in res7 until the previous row's has been read).
   word_t res [8], res7;
   always_ff @(posedge clk_i)
      if (stg_valid[3])
         case (stg_idx[3])
            3: begin
               res[0] <= (t0 + t7) >>> OUT_SHIFT;
               res7 <= (t0 - t7) >>> OUT_SHIFT;
               res[3] <= (t3 + t4) >>> OUT_SHIFT;
               res[4] <= (t3 - t4) >>> OUT_SHIFT;
            end
            6: res[7] <= res7;
            7: begin
               res[1] <= (t1 + s6) >>> OUT_SHIFT;
               res[6] <= (t1 - s6) >>> OUT_SHIFT;
               res[2] <= (t2 + s5) >>> OUT_SHIFT;
               res[5] <= (t2 - s5) >>> OUT_SHIFT;
            end
            default: ;
         endcase

   // Read-out: eight results per row, seven cycles after its stage 3, in order; the index runs on across rows.
   logic [6:0] out_valid;
   logic [5:0] ptr;
   always_ff @(posedge clk_i)
      if (rst_i || img_start_i) begin
         out_valid <= 0;
         ptr <= 0;
      end else begin
         out_valid <= {out_valid[5:0], stg_valid[3]};
         ptr <= ptr + outport_valid_o;
      end
   assign outport_valid_o = out_valid[6];
   assign outport_data_o = res[ptr[2:0]];
   assign outport_idx_o = TRANSPOSE ? {ptr[2:0], ptr[5:3]} : ptr;
   // END-CORE
endmodule
// END-COMPONENT

// The host's two modules.
module jpeg_idct_x (
   input  logic clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
   input  logic [15:0] inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i,
   input  logic [2:0] inport_idx_i,
   output logic outport_valid_o,
   output logic [31:0] outport_data_o,
   output logic [5:0] outport_idx_o
);
   idct_1d #(.INPUT_WIDTH(16), .OUT_SHIFT(11), .TRANSPOSE(0)) u_idct (
      .inport_data_i('{inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i}), .*);
endmodule

module jpeg_idct_y (
   input  logic clk_i, rst_i, img_start_i, img_end_i, inport_valid_i,
   input  logic [31:0] inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i,
   input  logic [2:0] inport_idx_i,
   output logic outport_valid_o,
   output logic [31:0] outport_data_o,
   output logic [5:0] outport_idx_o
);
   idct_1d #(.INPUT_WIDTH(32), .OUT_SHIFT(15), .TRANSPOSE(1)) u_idct (
      .inport_data_i('{inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i}), .*);
endmodule

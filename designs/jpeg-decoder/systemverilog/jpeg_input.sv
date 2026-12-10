// core_jpeg's jpeg_input (../../jpeg-input/SPEC.md) in SystemVerilog: a byte stream from the input words, a
// marker/segment state machine (the segment kind held apart from the parse phase), the frame header's fields, and the
// scan data delayed a byte so that EOI's FF is dropped. The jpeg-input design's (../../jpeg-input/systemverilog/),
// copied as a team reuses its own modules: only the code-tier markers differ, as it's a sub-block of jpeg_core here
// (its interface and its outputs' wiring are stitching: METRICS.md "Code tiers").

// BEGIN-COMPONENT
// BEGIN-CORE
// BEGIN-STITCH
module jpeg_input (
   input  logic        clk_i, rst_i,
   input  logic        inport_valid_i,
   input  logic [31:0] inport_data_i,
   input  logic [3:0]  inport_strb_i,
   input  logic        inport_last_i,
   input  logic        dqt_cfg_accept_i, dht_cfg_accept_i, data_accept_i,
   output logic        inport_accept_o,
   output logic        img_start_o, img_end_o,
   output logic [15:0] img_width_o, img_height_o,
   output logic [1:0]  img_mode_o, img_dqt_table_y_o, img_dqt_table_cb_o, img_dqt_table_cr_o,
   output logic        dqt_cfg_valid_o,
   output logic [7:0]  dqt_cfg_data_o,
   output logic        dqt_cfg_last_o,
   output logic        dht_cfg_valid_o,
   output logic [7:0]  dht_cfg_data_o,
   output logic        dht_cfg_last_o,
   output logic        data_valid_o,
   output logic [7:0]  data_data_o,
   output logic        data_last_o
);
   // END-STITCH
   localparam logic [7:0] SOF0 = 8'hC0, SOF2 = 8'hC2, DHT = 8'hC4, SOI = 8'hD8, EOI = 8'hD9, SOS = 8'hDA,
                          DQT = 8'hDB, DRI = 8'hDD, COM = 8'hFE;
   typedef enum logic [2:0] {IDLE, ACTIVE, LEN_HI, LEN_LO, PAYLOAD, SCAN} state_t;  // SCAN: entropy-coded data.
   typedef enum logic [2:0] {SEG_SKIP, SEG_DQT, SEG_DHT, SEG_SOS, SEG_SOF} segment_t;
   typedef enum logic [1:0] {MONOCHROME, YCBCR_444, YCBCR_420, UNSUPPORTED} mode_t;

   state_t     state;
   segment_t   seg;
   logic [1:0] byte_idx;  // Of the current byte in the input word.
   logic [7:0] cur, prev; // The current byte, and the last byte taken (0 after a word with last).
   logic [15:0] len;      // Segment body bytes left.
   logic [5:0] field;     // Segment body byte index (wrapping).
   logic       accept, take;

   // The current byte (0 when not valid); markers: FF then a code (00 is a stuffed byte).
   assign cur = inport_strb_i[byte_idx] ? inport_data_i[byte_idx * 8 +: 8] : '0;
   wire marker = prev == 8'hFF;
   wire soi = marker && cur == SOI, eoi = marker && cur == EOI, stuffed = marker && cur == 8'h00;

   always_comb
      unique case (state)
         PAYLOAD:    accept = seg == SEG_DQT ? dqt_cfg_accept_i : seg == SEG_DHT ? dht_cfg_accept_i : 1'b1;
         SCAN:    accept = data_accept_i || stuffed;
         default: accept = 1;
      endcase
   assign take = inport_valid_i && accept;
   assign inport_accept_o = accept && (byte_idx == 3 || inport_last_i);  // A word goes with its last byte.

   always_ff @(posedge clk_i) begin
      if (rst_i) begin
         state <= IDLE;
         byte_idx <= 0;
         prev <= 0;
      end else begin
         if (take) begin
            byte_idx <= inport_last_i ? 2'd0 : byte_idx + 1;
            prev <= inport_last_i ? 8'h00 : cur;
         end
         unique case (state)
            IDLE: if (soi) state <= ACTIVE;
            ACTIVE:
               if (eoi) state <= IDLE;
               else if (marker && cur inside {DQT, DHT, SOS, SOF0, SOF2, DRI, COM, [8'hD0:8'hD7], [8'hE0:8'hEF]}) begin
                  state <= LEN_HI;  // A segment (SOF2, DRI, COM, RSTn and APPn are skipped).
                  seg <= cur == DQT ? SEG_DQT : cur == DHT ? SEG_DHT : cur == SOS ? SEG_SOS :
                         cur == SOF0 ? SEG_SOF : SEG_SKIP;
               end
            LEN_HI: if (take) state <= LEN_LO;
            LEN_LO: if (take) begin  // (Like the original, the length's high byte is ignored.)
               state <= PAYLOAD;
               len <= 16'(cur) - 2;
               field <= 0;
            end
            PAYLOAD: if (take) begin
               len <= len - 1;
               field <= field + 1;
               if (len <= 1) state <= seg == SEG_SOS ? SCAN : ACTIVE;
            end
            SCAN: if (eoi) state <= IDLE;
            default: ;
         endcase
         if (take && inport_last_i) state <= IDLE;
      end
   end

   // DQT and DHT segment bodies.
   assign dqt_cfg_valid_o = inport_valid_i && state == PAYLOAD && seg == SEG_DQT;
   assign dht_cfg_valid_o = inport_valid_i && state == PAYLOAD && seg == SEG_DHT;
   wire seg_last = inport_last_i || len == 1;

   // The frame header (SOF0): fields at fixed offsets; each component's sampling factors and table.
   wire sof = state == PAYLOAD && seg == SEG_SOF;
   logic [7:0] components, y_factors, cb_factors, cr_factors;
   always_ff @(posedge clk_i)
      if (rst_i || marker && cur == SOF0) begin
         {img_height_o, img_width_o, components, y_factors, cb_factors, cr_factors} <= '0;
         {img_dqt_table_y_o, img_dqt_table_cb_o, img_dqt_table_cr_o} <= '0;
         img_mode_o <= UNSUPPORTED;
      end else if (sof) begin
         case (field)
            1:  img_height_o <= {cur, 8'h00};
            2:  img_height_o[7:0] <= cur;
            3:  img_width_o <= {cur, 8'h00};
            4:  img_width_o[7:0] <= cur;
            5:  components <= cur;
            7:  y_factors <= cur;
            8:  img_dqt_table_y_o <= cur[1:0];
            10: cb_factors <= cur;
            11: img_dqt_table_cb_o <= cur[1:0];
            13: cr_factors <= cur;
            14: img_dqt_table_cr_o <= cur[1:0];
            default: ;
         endcase
         if (take && len <= 1 && !inport_last_i)
            img_mode_o <= components == 1 ? MONOCHROME :
                          components != 3 ? UNSUPPORTED :
                          {y_factors, cb_factors, cr_factors} == 24'h11_11_11 ? YCBCR_444 :
                          {y_factors, cb_factors, cr_factors} == 24'h22_11_11 ? YCBCR_420 : UNSUPPORTED;
      end

   // Image start (SOI until SOS) and end (from EOI until the next SOI).
   logic ended;
   always_ff @(posedge clk_i)
      if (rst_i) begin
         img_start_o <= 0;
         ended <= 1;
      end else if (state == IDLE && soi) begin
         img_start_o <= 1;
         ended <= 0;
      end else begin
         if (marker && cur == SOS) img_start_o <= 0;
         if (eoi) ended <= 1;
      end
   assign img_end_o = ended || eoi;

   // Scan data, a byte behind the input, without stuffed bytes or EOI's FF.
   logic held;
   always_ff @(posedge clk_i) begin
      if (rst_i) held <= 0;
      else if (inport_valid_i && data_accept_i) held <= state == SCAN && !stuffed && !eoi;
      else if (state != SCAN) held <= 0;
      if (inport_valid_i && data_accept_i) data_data_o <= cur;
   end
   assign data_valid_o = held && inport_valid_i && !eoi;
   assign data_last_o = held && eoi;
   // BEGIN-STITCH
   assign dqt_cfg_data_o = cur, dht_cfg_data_o = cur;
   assign dqt_cfg_last_o = seg_last, dht_cfg_last_o = seg_last;
   // END-STITCH
   // END-CORE
endmodule
// END-COMPONENT

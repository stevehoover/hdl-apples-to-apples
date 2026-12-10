-- core_jpeg's jpeg_core (../SPEC.md) in VHDL-2008: the whole baseline JPEG decoder, JPEG file bytes in and RGB pixels
-- with their coordinates out, as a pipeline of the original's modules:
--
--   jpeg_input      markers and segments: DQT bodies to jpeg_dqt, the frame header's fields to the stages, scan bytes
--   jpeg_bitbuffer  the scan's next 32 bits, from any bit position
--   jpeg_mcu_proc   Huffman decoding of each block's coefficients (with jpeg_dht, the standard tables built from T.81
--                   Annex K at elaboration, and jpeg_mcu_id, each block's kind and position)
--   jpeg_dqt        dequantization, and zig-zag order to row-major
--   jpeg_idct       the 2-D IDCT (block buffers and idct_1d, for rows and for columns)
--   jpeg_output     YCbCr to RGB (4:2:0 chroma upsampled) and the pixel output
--
-- Flow control: the bit buffer holds back scan bytes when full; a block's decoding starts only when the IDCT can take
-- it; the output stage holds back IDCT blocks when its buffers are full. Reused as a team reuses its own entities,
-- with only code-tier markers changed (each file's header says): jpeg_input (jpeg-input), jpeg_idct and idct_1d
-- (jpeg-idct2d, jpeg-idct) and jpeg_output (jpeg-output); their std_logic_vector ports set the types where the new
-- stages meet them (unsigned between the new ones). The entropy decoding is new. Throughout, reset (and an image
-- start) clears only control state, and the RAMs are synchronous-read arrays with the original's timing. The
-- original's writable Huffman tables (SUPPORT_WRITABLE_DHT) aren't implemented: the host uses the standard ones, and
-- DHT segments are accepted and ignored, as there. jpeg_core only connects the stages: its core is stitching.

-- BEGIN-COMPONENT
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity jpeg_core is
  port (
    clk_i, rst_i     : in  std_logic;
    inport_valid_i   : in  std_logic;  -- JPEG file bytes, four per word (AXI-Stream).
    inport_data_i    : in  std_logic_vector(31 downto 0);
    inport_strb_i    : in  std_logic_vector(3 downto 0);
    inport_last_i    : in  std_logic;
    outport_accept_i : in  std_logic;
    inport_accept_o  : out std_logic;
    outport_valid_o  : out std_logic;  -- A pixel.
    outport_width_o, outport_height_o, outport_pixel_x_o, outport_pixel_y_o : out std_logic_vector(15 downto 0);
    outport_pixel_r_o, outport_pixel_g_o, outport_pixel_b_o : out std_logic_vector(7 downto 0);
    idle_o           : out std_logic);
end entity;

architecture rtl of jpeg_core is
  -- BEGIN-CORE
  -- BEGIN-STITCH
  signal img_start, img_end                               : std_logic;
  signal img_width, img_height                            : std_logic_vector(15 downto 0);
  signal img_mode, dqt_table_y, dqt_table_cb, dqt_table_cr : std_logic_vector(1 downto 0);
  signal dqt_cfg_valid, dqt_cfg_last                      : std_logic;
  signal scan_valid, scan_accept, scan_last               : std_logic;
  signal dqt_cfg_data, scan_data                          : std_logic_vector(7 downto 0);
  signal bits_valid                                       : std_logic;
  signal bits                                             : unsigned(31 downto 0);
  signal bits_pop                                         : unsigned(5 downto 0);
  signal lookup_req, lookup_valid                         : std_logic;
  signal lookup_table                                     : unsigned(1 downto 0);
  signal lookup_input                                     : unsigned(15 downto 0);
  signal lookup_width                                     : unsigned(4 downto 0);
  signal lookup_value                                     : unsigned(7 downto 0);
  signal coeff_valid, coeff_eob, blk_space                : std_logic;
  signal coeff_data                                       : unsigned(15 downto 0);
  signal coeff_idx                                        : unsigned(5 downto 0);
  signal coeff_id                                         : std_logic_vector(31 downto 0);
  signal dq_valid, dq_eob, idct_accept                    : std_logic;
  signal dq_data                                          : std_logic_vector(15 downto 0);
  signal dq_idx                                           : std_logic_vector(5 downto 0);
  signal dq_id, sample_data, sample_id                    : std_logic_vector(31 downto 0);
  signal sample_valid, output_accept                      : std_logic;
  signal sample_idx                                       : std_logic_vector(5 downto 0);
begin
  u_input : entity work.jpeg_input
    port map (clk_i, rst_i, inport_valid_i, inport_data_i, inport_strb_i, inport_last_i, dqt_cfg_accept_i => '1',
              dht_cfg_accept_i => '1', data_accept_i => scan_accept, inport_accept_o => inport_accept_o,
              img_start_o => img_start, img_end_o => img_end, img_width_o => img_width, img_height_o => img_height,
              img_mode_o => img_mode, img_dqt_table_y_o => dqt_table_y, img_dqt_table_cb_o => dqt_table_cb,
              img_dqt_table_cr_o => dqt_table_cr, dqt_cfg_valid_o => dqt_cfg_valid, dqt_cfg_data_o => dqt_cfg_data,
              dqt_cfg_last_o => dqt_cfg_last, dht_cfg_valid_o => open, dht_cfg_data_o => open,
              dht_cfg_last_o => open, data_valid_o => scan_valid, data_data_o => scan_data,
              data_last_o => scan_last);

  u_bitbuffer : entity work.jpeg_bitbuffer
    port map (clk_i, rst_i, img_start_i => img_start, inport_valid_i => scan_valid, inport_data_i => scan_data,
              inport_last_i => scan_last, outport_pop_i => bits_pop, inport_accept_o => scan_accept,
              outport_valid_o => bits_valid, outport_data_o => bits);

  u_dht : entity work.jpeg_dht
    port map (clk_i, rst_i, lookup_req_i => lookup_req, lookup_table_i => lookup_table,
              lookup_input_i => lookup_input, lookup_valid_o => lookup_valid, lookup_width_o => lookup_width,
              lookup_value_o => lookup_value);

  u_mcu_proc : entity work.jpeg_mcu_proc
    port map (clk_i, rst_i, img_start_i => img_start, img_end_i => img_end, img_width_i => img_width,
              img_mode_i => img_mode, inport_valid_i => bits_valid, inport_data_i => bits,
              lookup_valid_i => lookup_valid, lookup_width_i => lookup_width, lookup_value_i => lookup_value,
              outport_blk_space_i => blk_space, inport_pop_o => bits_pop, lookup_req_o => lookup_req,
              lookup_table_o => lookup_table, lookup_input_o => lookup_input, outport_valid_o => coeff_valid,
              outport_data_o => coeff_data, outport_idx_o => coeff_idx, outport_id_o => coeff_id,
              outport_eob_o => coeff_eob);

  u_dqt : entity work.jpeg_dqt
    port map (clk_i, rst_i, img_start_i => img_start, img_dqt_table_y_i => dqt_table_y,
              img_dqt_table_cb_i => dqt_table_cb, img_dqt_table_cr_i => dqt_table_cr, cfg_valid_i => dqt_cfg_valid,
              cfg_data_i => dqt_cfg_data, cfg_last_i => dqt_cfg_last, inport_valid_i => coeff_valid,
              inport_data_i => coeff_data, inport_idx_i => coeff_idx, inport_id_i => coeff_id,
              inport_eob_i => coeff_eob, outport_accept_i => idct_accept, inport_blk_space_o => blk_space,
              outport_valid_o => dq_valid, outport_data_o => dq_data, outport_idx_o => dq_idx, outport_id_o => dq_id,
              outport_eob_o => dq_eob);

  u_idct : entity work.jpeg_idct
    port map (clk_i, rst_i, img_start_i => img_start, img_end_i => img_end, inport_valid_i => dq_valid,
              inport_data_i => dq_data, inport_idx_i => dq_idx, inport_eob_i => dq_eob, inport_id_i => dq_id,
              outport_accept_i => output_accept, inport_accept_o => idct_accept, outport_valid_o => sample_valid,
              outport_data_o => sample_data, outport_idx_o => sample_idx, outport_id_o => sample_id);

  u_output : entity work.jpeg_output
    port map (clk_i, rst_i, img_start_i => img_start, img_end_i => img_end, img_width_i => img_width,
              img_height_i => img_height, img_mode_i => img_mode, inport_valid_i => sample_valid,
              inport_data_i => sample_data, inport_idx_i => sample_idx, inport_id_i => sample_id,
              outport_accept_i => outport_accept_i, inport_accept_o => output_accept,
              outport_valid_o => outport_valid_o, outport_width_o => outport_width_o,
              outport_height_o => outport_height_o, outport_pixel_x_o => outport_pixel_x_o,
              outport_pixel_y_o => outport_pixel_y_o, outport_pixel_r_o => outport_pixel_r_o,
              outport_pixel_g_o => outport_pixel_g_o, outport_pixel_b_o => outport_pixel_b_o, idle_o => idle_o);
  -- END-STITCH
  -- END-CORE
end architecture;
-- END-COMPONENT

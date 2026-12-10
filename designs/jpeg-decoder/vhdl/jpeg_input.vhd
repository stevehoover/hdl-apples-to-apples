-- core_jpeg's jpeg_input (../../jpeg-input/SPEC.md) in VHDL-2008: a byte stream from the input words, a
-- marker/segment state machine (the segment kind held apart from the parse phase), the frame header's fields, and
-- the scan data delayed a byte so that EOI's FF is dropped. The jpeg-input design's (../../jpeg-input/vhdl/), copied
-- as a team reuses its own modules: only the code-tier markers differ, as it's a sub-block of jpeg_core here (its
-- entity and its outputs' wiring are stitching: METRICS.md "Code tiers").
-- BEGIN-COMPONENT
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- BEGIN-CORE
-- BEGIN-STITCH
entity jpeg_input is
  port (
    clk_i, rst_i                                      : in  std_logic;
    inport_valid_i                                    : in  std_logic;
    inport_data_i                                     : in  std_logic_vector(31 downto 0);
    inport_strb_i                                     : in  std_logic_vector(3 downto 0);
    inport_last_i                                     : in  std_logic;
    dqt_cfg_accept_i, dht_cfg_accept_i, data_accept_i : in  std_logic;
    inport_accept_o                                   : out std_logic;
    img_start_o, img_end_o                            : out std_logic;
    img_width_o, img_height_o                         : out std_logic_vector(15 downto 0);
    img_mode_o                                        : out std_logic_vector(1 downto 0);
    img_dqt_table_y_o, img_dqt_table_cb_o             : out std_logic_vector(1 downto 0);
    img_dqt_table_cr_o                                : out std_logic_vector(1 downto 0);
    dqt_cfg_valid_o                                   : out std_logic;
    dqt_cfg_data_o                                    : out std_logic_vector(7 downto 0);
    dqt_cfg_last_o                                    : out std_logic;
    dht_cfg_valid_o                                   : out std_logic;
    dht_cfg_data_o                                    : out std_logic_vector(7 downto 0);
    dht_cfg_last_o                                    : out std_logic;
    data_valid_o                                      : out std_logic;
    data_data_o                                       : out std_logic_vector(7 downto 0);
    data_last_o                                       : out std_logic);
end entity;

architecture rtl of jpeg_input is
  -- END-STITCH
  constant SOF0 : natural := 16#C0#;
  constant DHT  : natural := 16#C4#;
  constant SOI  : natural := 16#D8#;
  constant EOI  : natural := 16#D9#;
  constant SOS  : natural := 16#DA#;
  constant DQT  : natural := 16#DB#;

  constant MONOCHROME  : std_logic_vector(1 downto 0) := "00";
  constant YCBCR_444   : std_logic_vector(1 downto 0) := "01";
  constant YCBCR_420   : std_logic_vector(1 downto 0) := "10";
  constant UNSUPPORTED : std_logic_vector(1 downto 0) := "11";

  type state_t is (IDLE, ACTIVE, LEN_HI, LEN_LO, PAYLOAD, SCAN);  -- SCAN: entropy-coded data.
  type segment_t is (NO_SEGMENT, SKIPPED, QUANT_TABLES, HUFFMAN_TABLES, SCAN_HEADER, FRAME);
  type factors_t is array (0 to 2) of unsigned(7 downto 0);  -- Y, Cb and Cr sampling factors.

  -- The segment a marker code starts (SOF2, DRI, COM, RSTn and APPn are skipped).
  function segment_of(code : unsigned) return segment_t is
  begin
    case to_integer(code) is
      when DQT => return QUANT_TABLES;
      when DHT => return HUFFMAN_TABLES;
      when SOS => return SCAN_HEADER;
      when SOF0 => return FRAME;
      when 16#C2# | 16#DD# | 16#FE# | 16#D0# to 16#D7# | 16#E0# to 16#EF# => return SKIPPED;
      when others => return NO_SEGMENT;
    end case;
  end function;

  signal state                       : state_t;
  signal seg                         : segment_t;
  signal byte_idx                    : natural range 0 to 3;  -- Of the current byte in the input word.
  signal cur, prev                   : unsigned(7 downto 0);  -- The current byte; the last byte taken.
  signal len                         : unsigned(15 downto 0);  -- Segment body bytes left.
  signal field                       : unsigned(5 downto 0);  -- Segment body byte index (wrapping).
  signal accept, take, seg_last      : std_logic;
  signal marker, at_soi, at_eoi      : boolean;
  signal stuffed, sof, ended, held   : boolean;
  signal components                  : unsigned(7 downto 0);
  signal factors                     : factors_t;
begin
  -- The current byte (0 when not valid); markers: FF then a code (00 is a stuffed byte).
  cur     <= unsigned(inport_data_i(8 * byte_idx + 7 downto 8 * byte_idx)) when inport_strb_i(byte_idx) else x"00";
  marker  <= prev = 16#FF#;
  at_soi  <= marker and cur = SOI;
  at_eoi  <= marker and cur = EOI;
  stuffed <= marker and cur = 0;

  accept <= dqt_cfg_accept_i when state = PAYLOAD and seg = QUANT_TABLES else
            dht_cfg_accept_i when state = PAYLOAD and seg = HUFFMAN_TABLES else
            data_accept_i when state = SCAN and not stuffed else
            '1';
  take            <= inport_valid_i and accept;
  inport_accept_o <= accept when byte_idx = 3 or inport_last_i = '1' else '0';  -- A word goes with its last byte.

  stream : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i then
        state    <= IDLE;
        byte_idx <= 0;
        prev     <= x"00";
      else
        if take then
          byte_idx <= 0 when inport_last_i else (byte_idx + 1) mod 4;
          prev     <= x"00" when inport_last_i else cur;
        end if;
        case state is
          when IDLE =>
            if at_soi then
              state <= ACTIVE;
            end if;
          when ACTIVE =>
            if at_eoi then
              state <= IDLE;
            elsif marker and segment_of(cur) /= NO_SEGMENT then
              state <= LEN_HI;
              seg   <= segment_of(cur);
            end if;
          when LEN_HI =>
            if take then
              state <= LEN_LO;
            end if;
          when LEN_LO =>  -- (Like the original, the length's high byte is ignored.)
            if take then
              state <= PAYLOAD;
              len   <= resize(cur, 16) - 2;
              field <= (others => '0');
            end if;
          when PAYLOAD =>
            if take then
              len   <= len - 1;
              field <= field + 1;
              if len <= 1 then
                state <= SCAN when seg = SCAN_HEADER else ACTIVE;
              end if;
            end if;
          when SCAN =>
            if at_eoi then
              state <= IDLE;
            end if;
        end case;
        if take and inport_last_i then
          state <= IDLE;
        end if;
      end if;
    end if;
  end process;

  -- DQT and DHT segment bodies.
  dqt_cfg_valid_o <= inport_valid_i when state = PAYLOAD and seg = QUANT_TABLES else '0';
  dht_cfg_valid_o <= inport_valid_i when state = PAYLOAD and seg = HUFFMAN_TABLES else '0';
  seg_last        <= '1' when inport_last_i = '1' or len = 1 else '0';

  -- The frame header (SOF0): fields at fixed offsets; each component's sampling factors and table.
  sof <= state = PAYLOAD and seg = FRAME;
  header : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i = '1' or (marker and cur = SOF0) then
        img_height_o       <= (others => '0');
        img_width_o        <= (others => '0');
        components         <= (others => '0');
        factors            <= (others => (others => '0'));
        img_dqt_table_y_o  <= "00";
        img_dqt_table_cb_o <= "00";
        img_dqt_table_cr_o <= "00";
        img_mode_o         <= UNSUPPORTED;
      elsif sof then
        case to_integer(field) is
          when 1      => img_height_o <= std_logic_vector(cur) & x"00";
          when 2      => img_height_o(7 downto 0) <= std_logic_vector(cur);
          when 3      => img_width_o <= std_logic_vector(cur) & x"00";
          when 4      => img_width_o(7 downto 0) <= std_logic_vector(cur);
          when 5      => components <= cur;
          when 7      => factors(0) <= cur;
          when 8      => img_dqt_table_y_o <= std_logic_vector(cur(1 downto 0));
          when 10     => factors(1) <= cur;
          when 11     => img_dqt_table_cb_o <= std_logic_vector(cur(1 downto 0));
          when 13     => factors(2) <= cur;
          when 14     => img_dqt_table_cr_o <= std_logic_vector(cur(1 downto 0));
          when others => null;
        end case;
        if take = '1' and len <= 1 and inport_last_i = '0' then
          if components = 1 then
            img_mode_o <= MONOCHROME;
          elsif components = 3 and factors = (x"11", x"11", x"11") then
            img_mode_o <= YCBCR_444;
          elsif components = 3 and factors = (x"22", x"11", x"11") then
            img_mode_o <= YCBCR_420;
          else
            img_mode_o <= UNSUPPORTED;
          end if;
        end if;
      end if;
    end if;
  end process;

  -- Image start (SOI until SOS) and end (from EOI until the next SOI).
  image : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i then
        img_start_o <= '0';
        ended       <= true;
      elsif state = IDLE and at_soi then
        img_start_o <= '1';
        ended       <= false;
      else
        if marker and cur = SOS then
          img_start_o <= '0';
        end if;
        if at_eoi then
          ended <= true;
        end if;
      end if;
    end if;
  end process;
  img_end_o <= '1' when ended or at_eoi else '0';

  -- Scan data, a byte behind the input, without stuffed bytes or EOI's FF.
  scan_data : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i then
        held <= false;
      elsif inport_valid_i and data_accept_i then
        held <= state = SCAN and not stuffed and not at_eoi;
      elsif state /= SCAN then
        held <= false;
      end if;
      if inport_valid_i and data_accept_i then
        data_data_o <= std_logic_vector(cur);
      end if;
    end if;
  end process;
  data_valid_o <= inport_valid_i when held and not at_eoi else '0';
  data_last_o  <= '1' when held and at_eoi else '0';
  -- BEGIN-STITCH
  dqt_cfg_data_o <= std_logic_vector(cur);
  dht_cfg_data_o <= std_logic_vector(cur);
  dqt_cfg_last_o <= seg_last;
  dht_cfg_last_o <= seg_last;
  -- END-STITCH
  -- END-CORE
end architecture;
-- END-COMPONENT

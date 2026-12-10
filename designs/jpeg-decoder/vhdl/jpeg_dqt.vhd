-- core_jpeg's jpeg_dqt in VHDL-2008: the quantization tables (DQT segments' bodies, written into a 4 x 64-byte RAM)
-- and a two-stage pipeline that dequantizes each coefficient (times its table's entry, read from the RAM in the first
-- stage) and moves it from zig-zag order to its row-major position in the block.

-- BEGIN-COMPONENT
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- BEGIN-CORE
-- BEGIN-STITCH
entity jpeg_dqt is
  port (
    clk_i, rst_i       : in  std_logic;
    img_start_i        : in  std_logic;  -- Drops the coefficients in flight.
    img_dqt_table_y_i  : in  std_logic_vector(1 downto 0);  -- Each component's table.
    img_dqt_table_cb_i : in  std_logic_vector(1 downto 0);
    img_dqt_table_cr_i : in  std_logic_vector(1 downto 0);
    cfg_valid_i        : in  std_logic;  -- A DQT segment's body: per table, its number then 64 entries.
    cfg_data_i         : in  std_logic_vector(7 downto 0);
    cfg_last_i         : in  std_logic;
    inport_valid_i     : in  std_logic;  -- A coefficient.
    inport_data_i      : in  unsigned(15 downto 0);
    inport_idx_i       : in  unsigned(5 downto 0);  -- Its position in zig-zag order.
    inport_id_i        : in  std_logic_vector(31 downto 0);  -- Its block's id (kind in (31 downto 30)).
    inport_eob_i       : in  std_logic;  -- The block ends (with or without a coefficient).
    outport_accept_i   : in  std_logic;  -- The IDCT can take a block.
    inport_blk_space_o : out std_logic;  -- A block may start: the IDCT can take it and no block end is in flight.
    outport_valid_o    : out std_logic;
    outport_data_o     : out std_logic_vector(15 downto 0);
    outport_idx_o      : out std_logic_vector(5 downto 0);  -- Row-major.
    outport_id_o       : out std_logic_vector(31 downto 0);
    outport_eob_o      : out std_logic);
end entity;

architecture rtl of jpeg_dqt is
  -- END-STITCH
  type positions_t is array (0 to 63) of natural range 0 to 63;
  type dqt_t is array (0 to 255) of unsigned(7 downto 0);

  -- Zig-zag order (T.81 Figure 5): the k-th coefficient's row-major position is ZIGZAG(k). The scan runs along the
  -- anti-diagonals (row + column = d), down-left on odd ones and up-right on even ones.
  function zigzag return positions_t is
    variable z : positions_t;
    variable k : natural := 0;
  begin
    for d in 0 to 14 loop
      for i in 0 to 7 loop
        if d - i >= 0 and d - i <= 7 then
          z(k) := i * 8 + d - i when d mod 2 = 1 else (d - i) * 8 + i;
          k := k + 1;
        end if;
      end loop;
    end loop;
    return z;
  end function;
  constant ZIGZAG_POS : positions_t := zigzag;

  -- The tables: a segment's bytes are numbered from its first table's number (FF), as the original does, so that a
  -- second table in the same segment overwrites the first's.
  signal dqt       : dqt_t;
  signal cfg_idx   : unsigned(7 downto 0);
  signal cfg_table : unsigned(1 downto 0);
  signal cfg_write : std_logic;

  signal table_sel : std_logic_vector(1 downto 0);
  signal valid1    : std_logic;
  signal data1     : unsigned(15 downto 0);
  signal idx1      : unsigned(5 downto 0);
  signal id1       : std_logic_vector(31 downto 0);
  signal entry1    : unsigned(7 downto 0);
  signal eob       : std_logic_vector(1 downto 0);  -- Per stage.
begin
  cfg_write <= cfg_valid_i and (cfg_idx ?/= 16#FF#);
  tables : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i then
        cfg_idx <= x"FF";
      elsif cfg_valid_i then
        cfg_idx <= x"FF" when cfg_last_i else cfg_idx + 1;
      end if;
      if cfg_valid_i = '1' and cfg_idx = 16#FF# then
        cfg_table <= unsigned(cfg_data_i(1 downto 0));
      end if;
      if cfg_write then
        dqt(to_integer(cfg_table & cfg_idx(5 downto 0))) <= unsigned(cfg_data_i);
      end if;
    end if;
  end process;

  -- Stage 1: the coefficient, and its table's entry (by its block's kind: Y, Cb or Cr; end-of-image blocks use table
  -- 0) read from the RAM. Stage 2: the dequantized coefficient at its position.
  with inport_id_i(31 downto 30) select table_sel <=
    img_dqt_table_y_i when "00",
    img_dqt_table_cb_i when "01",
    img_dqt_table_cr_i when "10",
    "00" when others;
  pipeline : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i then
        valid1 <= '0';
        outport_valid_o <= '0';
        eob <= "00";
      else
        valid1 <= inport_valid_i and not img_start_i;
        outport_valid_o <= valid1 and not img_start_i;
        eob <= eob(0) & inport_eob_i;
      end if;
      if inport_valid_i then
        data1 <= inport_data_i;
        idx1 <= inport_idx_i;
        id1 <= inport_id_i;
        entry1 <= dqt(to_integer(unsigned(table_sel) & inport_idx_i));
      end if;
      if valid1 then
        outport_data_o <= std_logic_vector(resize(data1 * entry1, 16));
        outport_idx_o <= std_logic_vector(to_unsigned(ZIGZAG_POS(to_integer(idx1)), 6));
        outport_id_o <= id1;
      end if;
    end if;
  end process;
  outport_eob_o <= eob(1);
  inport_blk_space_o <= outport_accept_i and (eob ?= "00");
  -- END-CORE
end architecture;
-- END-COMPONENT

-- core_jpeg's jpeg_dht in the host's configuration (SUPPORT_WRITABLE_DHT = 0), in VHDL-2008: the four standard
-- Huffman tables of ITU T.81 Annex K, built at elaboration from the standard's own definitions by a function (build),
-- and a lookup registered for a cycle. (The original's DHT configuration port only accepts and ignores DHT segments
-- here, so it's left out: jpeg_core accepts them itself.)

-- BEGIN-COMPONENT
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- BEGIN-CORE
-- BEGIN-STITCH
entity jpeg_dht is
  port (
    clk_i, rst_i   : in  std_logic;
    lookup_req_i   : in  std_logic;
    lookup_table_i : in  unsigned(1 downto 0);  -- Luminance DC, luminance AC, chrominance DC, chrominance AC.
    lookup_input_i : in  unsigned(15 downto 0);  -- The next 16 bits of the scan.
    lookup_valid_o : out std_logic;  -- The request's result, a cycle later:
    lookup_width_o : out unsigned(4 downto 0);  -- the matching code's length (0 if none matches),
    lookup_value_o : out unsigned(7 downto 0));  -- and its symbol.
end entity;

architecture rtl of jpeg_dht is
  -- END-STITCH
  type counts_t is array (1 to 16) of natural;  -- BITS: the number of codes of each length.
  type entry_t is record
    width  : natural range 0 to 16;
    code   : unsigned(15 downto 0);
    symbol : unsigned(7 downto 0);
  end record;
  type table_t is array (natural range <>) of entry_t;

  function count(bits : counts_t) return natural is
    variable n : natural := 0;
  begin
    for len in bits'range loop
      n := n + bits(len);
    end loop;
    return n;
  end function;

  -- A Huffman table (T.81 Annex C) from BITS and HUFFVAL, the symbols in code order, the first listed first; in the
  -- AC tables, the symbols of the 16-bit codes are left out of HUFFVAL: they're every other run/size symbol (a run of
  -- zeros, s(7 downto 4), and a coefficient's size 1-10), in increasing order. The symbols take consecutive codes of
  -- each length in turn, and each length's first code is the previous length's next one, doubled.
  function build(bits : counts_t; huffval : std_logic_vector) return table_t is
    alias listed : std_logic_vector(0 to huffval'length - 1) is huffval;
    variable t     : table_t(0 to count(bits) - 1);
    variable taken : std_logic_vector(0 to 255) := (others => '0');
    variable code  : unsigned(15 downto 0) := (others => '0');
    variable k     : natural := 0;
  begin
    for i in 0 to listed'length / 8 - 1 loop
      t(i).symbol := unsigned(listed(8 * i to 8 * i + 7));
      taken(to_integer(t(i).symbol)) := '1';
    end loop;
    k := listed'length / 8;
    for s in taken'range loop
      if k < t'length and s mod 16 >= 1 and s mod 16 <= 10 and taken(s) = '0' then
        t(k).symbol := to_unsigned(s, 8);
        k := k + 1;
      end if;
    end loop;
    k := 0;
    for len in bits'range loop
      for j in 1 to bits(len) loop
        t(k).width := len;
        t(k).code := code;
        code := code + 1;
        k := k + 1;
      end loop;
      code := shift_left(code, 1);
    end loop;
    return t;
  end function;

  -- The tables (T.81 K.3-K.6).
  constant Y_DC : table_t := build((0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0),
    x"00_01_02_03_04_05_06_07_08_09_0A_0B");
  constant Y_AC : table_t := build((0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125),
    x"01_02_03_00_04_11_05_12_21_31_41_06_13_51_61_07_22_71_14_32_81_91_A1_08_23_42_B1_C1_15_52_D1_F0_24_33_62_72_82");
  constant C_DC : table_t := build((0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0),
    x"00_01_02_03_04_05_06_07_08_09_0A_0B");
  constant C_AC : table_t := build((0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119),
    x"00_01_02_03_11_04_05_21_31_06_12_41_51_07_61_71_13_22_32_81_08_14_42_91_A1_B1_C1_09_23_33_52_F0_15_62_72_D1_0A" &
    x"16_24_34_E1_25_F1");

  -- A lookup compares the next 16 bits with every code (they're prefix-free, so at most one matches).
  function lookup(t : table_t; bits : unsigned(15 downto 0)) return entry_t is
    variable match : entry_t := (0, (others => '0'), (others => '0'));
  begin
    for i in t'range loop
      if shift_right(bits, 16 - t(i).width) = t(i).code then
        match := t(i);
      end if;
    end loop;
    return match;
  end function;

  signal match : entry_t;
begin
  with to_integer(lookup_table_i) select match <=
    lookup(Y_DC, lookup_input_i) when 0,
    lookup(Y_AC, lookup_input_i) when 1,
    lookup(C_DC, lookup_input_i) when 2,
    lookup(C_AC, lookup_input_i) when others;

  process (clk_i) begin
    if rising_edge(clk_i) then
      lookup_valid_o <= '0' when rst_i else lookup_req_i;
      if lookup_req_i then
        lookup_width_o <= to_unsigned(match.width, 5);
        lookup_value_o <= match.symbol;
      end if;
    end if;
  end process;
  -- END-CORE
end architecture;
-- END-COMPONENT

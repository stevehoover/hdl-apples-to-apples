-- core_jpeg's 1-D IDCTs, jpeg_idct_x (rows) and jpeg_idct_y (columns) (../SPEC.md), in VHDL-2008: one entity,
-- idct_1d, specialized by generics, VHDL's means of parameterizing an entity: INPUT_WIDTH (the inputs' width,
-- resized to 32 bits; the port's element subtype follows it, through a VHDL-2008 array of unconstrained signed),
-- OUT_SHIFT (the results' arithmetic right shift) and TRANSPOSE (the output index column-major, a boolean the
-- elaboration folds). Two thin wrapper entities give it the host's names and ports, generic and port maps converting
-- the types. GHDL synthesizes each specialization as its own module (idct_1d_<arch>_<generics>). Reset clears only
-- the sequencing (valids, read-out): the datapath registers only ever hold the row in flight.

-- BEGIN-COMPONENT
library ieee;
use ieee.numeric_std.all;

package idct_types is
  type signed_array is array (natural range <>) of signed;
end package;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.idct_types.all;

entity idct_1d is
  generic (INPUT_WIDTH : positive := 16; OUT_SHIFT : natural := 11; TRANSPOSE : boolean := false);
  port (
    clk_i, rst_i    : in  std_logic;
    img_start_i     : in  std_logic;  -- Restarts the output index.
    inport_valid_i  : in  std_logic;
    inport_data_i   : in  signed_array(0 to 3)(INPUT_WIDTH - 1 downto 0);
    inport_idx_i    : in  unsigned(2 downto 0);  -- Of the row's eight input cycles.
    outport_valid_o : out std_logic;
    outport_data_o  : out signed(31 downto 0);
    outport_idx_o   : out unsigned(5 downto 0));
end entity;

architecture rtl of idct_1d is
  -- BEGIN-CORE
  subtype word_t is signed(31 downto 0);
  type words_t is array (natural range <>) of word_t;
  subtype coef_t is natural range 0 to 4095;
  type coefs_t is array (natural range <>) of coef_t;
  type idxs_t is array (0 to 3) of natural range 0 to 7;
  constant C1 : coef_t := 4017;  -- cos(k pi/16) 4096
  constant C2 : coef_t := 3784;
  constant C3 : coef_t := 3406;
  constant C4 : coef_t := 2896;
  constant C5 : coef_t := 2276;
  constant C6 : coef_t := 1567;
  constant C7 : coef_t := 799;

  -- A product, wrapped to 32 bits as the original's.
  function mul(a : word_t; b : integer) return word_t is
    constant p : signed(63 downto 0) := a * b;
  begin
    return p(31 downto 0);
  end function;

  signal x : words_t(0 to 3);
  signal i0 : word_t;
  signal a, prod_q, prod : words_t(0 to 4);
  signal b : coefs_t(0 to 4);
  signal stg_valid : std_logic_vector(0 to 3);
  signal stg_idx : idxs_t;
  signal s5, s6, s7, t0, t1, t2, t3, t4, t5, t6, t7, t6_5, t5_6 : word_t;
  signal res : words_t(0 to 7);
  signal res7 : word_t;
  signal out_valid : std_logic_vector(0 to 6);
  signal ptr : unsigned(5 downto 0);
begin
  sext : for k in x'range generate
    x(k) <= resize(inport_data_i(k), 32);
  end generate;

  -- Stage 0: the five multipliers' operands, selected by the input index (i0: inputs 0 and 4's sum, then difference).
  operands : process (clk_i) begin
    if rising_edge(clk_i) then
      case to_integer(inport_idx_i) is
        when 0 => i0 <= x(0) + x(2); a(0 to 1) <= (x(1), x(3)); b(0 to 1) <= (C2, C6);
        when 1 => a <= (x(0), x(3), x(2), x(1), i0); b <= (C1, C7, C5, C3, C4);
        when 2 => i0 <= x(0) - x(2);
        when 3 | 4 => a(0 to 3) <= (x(0), x(3), x(2), x(1)); b(0 to 3) <= (C7, C1, C3, C5);
        when 5 => a(0 to 1) <= (x(1), x(3)); b(0 to 1) <= (C6, C2); a(4) <= i0; b(4) <= C4;
        when others => null;
      end case;
    end if;
  end process;

  -- Stages 1 and 2: the products, registered twice.
  products : process (clk_i) begin
    if rising_edge(clk_i) then
      for k in a'range loop
        prod_q(k) <= mul(a(k), b(k));
      end loop;
      prod <= prod_q;
    end if;
  end process;

  -- Each input cycle's valid and index, along stages 0-3.
  stages : process (clk_i) begin
    if rising_edge(clk_i) then
      stg_valid <= (others => '0') when rst_i else inport_valid_i & stg_valid(0 to 2);
      stg_idx <= to_integer(inport_idx_i) & stg_idx(0 to 2);
    end if;
  end process;

  -- Stage 3: the butterflies, sequenced by stage 2's index (registers reused: t0 holds s0, then t0, then s4; t3 holds
  -- s3, t3, then s2; t4 holds s1 last; s5 and s6 end scaled by 1/sqrt(2) as 181/256).
  butterflies : process (clk_i) begin
    if rising_edge(clk_i) then
      case stg_idx(2) is
        when 0 => t3 <= prod(0) + prod(1);
        when 1 => s7 <= prod(0) + prod(1); s6 <= prod(2) + prod(3); t0 <= prod(4);
        when 2 => t0 <= t0 + t3; t3 <= t0 - t3; t7 <= s6 + s7;
        when 3 => t4 <= prod(0) - prod(1) + prod(2) - prod(3);
        when 4 => t0 <= prod(0) - prod(1); s5 <= prod(2) - prod(3);
        when 5 => t3 <= prod(0) - prod(1); t4 <= prod(4); t5 <= t0 - s5; t6 <= s7 - s6;
        when 6 => t1 <= t4 + t3; t2 <= t4 - t3; t6_5 <= t6 - t5; t5_6 <= t5 + t6;
        when 7 => s5 <= mul(t6_5, 181) / 256; s6 <= mul(t5_6, 181) / 256;
      end case;
    end if;
  end process;

  -- Stage 4: the results, by stage 3's index (result 7 held in res7 until the previous row's has been read).
  results : process (clk_i) begin
    if rising_edge(clk_i) then
      if stg_valid(3) then
        case stg_idx(3) is
          when 3 =>
            res(0) <= shift_right(t0 + t7, OUT_SHIFT);
            res7 <= shift_right(t0 - t7, OUT_SHIFT);
            res(3) <= shift_right(t3 + t4, OUT_SHIFT);
            res(4) <= shift_right(t3 - t4, OUT_SHIFT);
          when 6 =>
            res(7) <= res7;
          when 7 =>
            res(1) <= shift_right(t1 + s6, OUT_SHIFT);
            res(6) <= shift_right(t1 - s6, OUT_SHIFT);
            res(2) <= shift_right(t2 + s5, OUT_SHIFT);
            res(5) <= shift_right(t2 - s5, OUT_SHIFT);
          when others => null;
        end case;
      end if;
    end if;
  end process;

  -- Read-out: eight results per row, seven cycles after its stage 3, in order; the index runs on across rows.
  readout : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i or img_start_i then
        out_valid <= (others => '0');
        ptr <= (others => '0');
      else
        out_valid <= stg_valid(3) & out_valid(0 to 5);
        if out_valid(6) then
          ptr <= ptr + 1;
        end if;
      end if;
    end if;
  end process;
  outport_valid_o <= out_valid(6);
  outport_data_o <= res(to_integer(ptr(2 downto 0)));
  outport_idx_o <= ptr(2 downto 0) & ptr(5 downto 3) when TRANSPOSE else ptr;
  -- END-CORE
end architecture;
-- END-COMPONENT

-- The host's two modules.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity jpeg_idct_x is
  port (
    clk_i, rst_i, img_start_i, img_end_i, inport_valid_i           : in  std_logic;
    inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i : in  std_logic_vector(15 downto 0);
    inport_idx_i                                                   : in  std_logic_vector(2 downto 0);
    outport_valid_o                                                : out std_logic;
    outport_data_o                                                 : out std_logic_vector(31 downto 0);
    outport_idx_o                                                  : out std_logic_vector(5 downto 0));
end entity;

architecture rtl of jpeg_idct_x is
begin
  u_idct : entity work.idct_1d
    generic map (INPUT_WIDTH => 16, OUT_SHIFT => 11, TRANSPOSE => false)
    port map (clk_i, rst_i, img_start_i, inport_valid_i,
              (signed(inport_data0_i), signed(inport_data1_i), signed(inport_data2_i), signed(inport_data3_i)),
              unsigned(inport_idx_i), outport_valid_o, std_logic_vector(outport_data_o) => outport_data_o,
              std_logic_vector(outport_idx_o) => outport_idx_o);
end architecture;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity jpeg_idct_y is
  port (
    clk_i, rst_i, img_start_i, img_end_i, inport_valid_i           : in  std_logic;
    inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i : in  std_logic_vector(31 downto 0);
    inport_idx_i                                                   : in  std_logic_vector(2 downto 0);
    outport_valid_o                                                : out std_logic;
    outport_data_o                                                 : out std_logic_vector(31 downto 0);
    outport_idx_o                                                  : out std_logic_vector(5 downto 0));
end entity;

architecture rtl of jpeg_idct_y is
begin
  u_idct : entity work.idct_1d
    generic map (INPUT_WIDTH => 32, OUT_SHIFT => 15, TRANSPOSE => true)
    port map (clk_i, rst_i, img_start_i, inport_valid_i,
              (signed(inport_data0_i), signed(inport_data1_i), signed(inport_data2_i), signed(inport_data3_i)),
              unsigned(inport_idx_i), outport_valid_o, std_logic_vector(outport_data_o) => outport_data_o,
              std_logic_vector(outport_idx_o) => outport_idx_o);
end architecture;

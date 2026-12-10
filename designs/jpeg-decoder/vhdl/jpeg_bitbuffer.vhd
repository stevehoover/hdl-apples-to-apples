-- core_jpeg's jpeg_bitbuffer in VHDL-2008: the scan's bytes into an eight-byte circular buffer, and its next 32 bits
-- out, from any bit position: the decoder consumes a Huffman code and its coefficient's bits (up to 31) at once.
-- Output is valid with at least 32 bits buffered, or any after the scan's end. (The original's unused ports are left
-- out.)

-- BEGIN-COMPONENT
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- BEGIN-CORE
-- BEGIN-STITCH
entity jpeg_bitbuffer is
  port (
    clk_i, rst_i    : in  std_logic;
    img_start_i     : in  std_logic;  -- Empties the buffer.
    inport_valid_i  : in  std_logic;
    inport_data_i   : in  std_logic_vector(7 downto 0);
    inport_last_i   : in  std_logic;  -- The scan has ended (with no byte).
    outport_pop_i   : in  unsigned(5 downto 0);  -- Bits consumed (when valid).
    inport_accept_o : out std_logic;
    outport_valid_o : out std_logic;
    outport_data_o  : out unsigned(31 downto 0));  -- The next 32 bits, the first in bit 31.
end entity;

architecture rtl of jpeg_bitbuffer is
  -- END-STITCH
  type ram_t is array (0 to 7) of std_logic_vector(7 downto 0);
  signal ram            : ram_t;
  signal wr_ptr, rd_ptr : unsigned(5 downto 0);  -- In bits: byte (5 downto 3), bit (2 downto 0).
  signal count          : unsigned(6 downto 0);  -- Bits buffered.
  signal drain          : std_logic;  -- The scan has ended.
  signal push, pop      : std_logic;
  signal window         : std_logic_vector(39 downto 0);
begin
  push <= inport_valid_i and inport_accept_o;
  pop <= outport_valid_o and (outport_pop_i ?/= 0);
  inport_accept_o <= count ?<= 56;
  outport_valid_o <= (count ?>= 32) or (drain and (count ?/= 0));

  process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i or img_start_i then
        wr_ptr <= (others => '0');
        rd_ptr <= (others => '0');
        count <= (others => '0');
        drain <= '0';
      else
        if push then
          ram(to_integer(wr_ptr(5 downto 3))) <= inport_data_i;
          wr_ptr <= wr_ptr + 8;
        end if;
        if pop then
          rd_ptr <= rd_ptr + outport_pop_i;
        end if;
        if push or pop then
          count <= count + (to_unsigned(8, 4) and push) - (outport_pop_i and pop);
        end if;
        if inport_last_i then
          drain <= '1';
        end if;
      end if;
    end if;
  end process;

  -- The five bytes from the read pointer's, shifted to its bit.
  bytes : for k in 0 to 4 generate
    window(39 - 8 * k downto 32 - 8 * k) <= ram(to_integer(rd_ptr(5 downto 3) + k));
  end generate;
  outport_data_o <= shift_left(unsigned(window), to_integer(rd_ptr(2 downto 0)))(39 downto 8);
  -- END-CORE
end architecture;
-- END-COMPONENT

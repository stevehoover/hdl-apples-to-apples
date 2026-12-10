-- The ring (../SPEC.md) in VHDL-2008.
-- BEGIN-COMPONENT
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ring_dut is
  generic (N : positive := 4; DW : positive := 2; W : positive := 16);
  port (
    clk, reset : in  std_logic;
    in_valid   : in  std_logic_vector(N - 1 downto 0);
    in_dest    : in  std_logic_vector(N * DW - 1 downto 0);
    in_data    : in  std_logic_vector(N * W - 1 downto 0);
    in_ready   : out std_logic_vector(N - 1 downto 0);
    out_valid  : out std_logic_vector(N - 1 downto 0);
    out_data   : out std_logic_vector(N * W - 1 downto 0));
end entity;

architecture rtl of ring_dut is
  -- BEGIN-CORE
  type packet_t is record
    dest : unsigned(DW - 1 downto 0);
    data : std_logic_vector(W - 1 downto 0);
  end record;
  type packets_t is array (0 to N - 1) of packet_t;
  signal ring_valid : std_logic_vector(N - 1 downto 0);  -- Written by each stop, for the next.
  signal ring_pkt   : packets_t;
begin
  stops : for i in 0 to N - 1 generate
    constant UP : natural := (i + N - 1) mod N;
    signal pkt : packet_t;
    signal valid, exits : std_logic;
  begin
    pkt <= ring_pkt(UP) when ring_valid(UP) else
           (unsigned(in_dest(i * DW + DW - 1 downto i * DW)), in_data(i * W + W - 1 downto i * W));
    valid <= ring_valid(UP) or in_valid(i);
    exits <= valid when pkt.dest = i else '0';
    process (clk) begin
      if rising_edge(clk) then
        if reset then
          ring_valid(i) <= '0';
        else
          ring_valid(i) <= valid and not exits;
        end if;
        ring_pkt(i) <= pkt;
      end if;
    end process;
    in_ready(i) <= not ring_valid(UP);
    -- END-CORE
    out_valid(i) <= exits;
    out_data(i * W + W - 1 downto i * W) <= pkt.data;
  -- BEGIN-CORE
  end generate;
  -- END-CORE
end architecture;
-- END-COMPONENT

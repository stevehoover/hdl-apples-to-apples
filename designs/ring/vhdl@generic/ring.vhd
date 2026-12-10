-- The ring (../SPEC.md) in VHDL-2008, generic over the payload type: a generic package (ring_types) declares the
-- payload and its array type, and the ring entity takes an instance of it as an interface package generic.
-- BEGIN-COMPONENT
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package ring_types is
  generic (type payload_t);
  type payloads_t is array (natural range <>) of payload_t;
end package;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ring is
  generic (N : positive; DW : positive; package types is new work.ring_types generic map (<>));
  port (
    clk, reset : in  std_logic;
    in_valid   : in  std_logic_vector(N - 1 downto 0);
    in_dest    : in  std_logic_vector(N * DW - 1 downto 0);
    in_data    : in  types.payloads_t(0 to N - 1);
    in_ready   : out std_logic_vector(N - 1 downto 0);
    out_valid  : out std_logic_vector(N - 1 downto 0);
    out_data   : out types.payloads_t(0 to N - 1));
end entity;

architecture rtl of ring is
  -- BEGIN-CORE
  type dests_t is array (0 to N - 1) of unsigned(DW - 1 downto 0);
  signal ring_valid : std_logic_vector(N - 1 downto 0);  -- Written by each stop, for the next.
  signal ring_dest  : dests_t;
  signal ring_data  : types.payloads_t(0 to N - 1);
begin
  stops : for i in 0 to N - 1 generate
    constant UP : natural := (i + N - 1) mod N;
    signal dest : unsigned(DW - 1 downto 0);
    signal data : types.payload_t;
    signal valid, exits : std_logic;
  begin
    dest <= ring_dest(UP) when ring_valid(UP) else unsigned(in_dest(i * DW + DW - 1 downto i * DW));
    data <= ring_data(UP) when ring_valid(UP) else in_data(i);
    valid <= ring_valid(UP) or in_valid(i);
    exits <= valid when dest = i else '0';
    process (clk) begin
      if rising_edge(clk) then
        if reset then
          ring_valid(i) <= '0';
        else
          ring_valid(i) <= valid and not exits;
        end if;
        ring_dest(i) <= dest;
        ring_data(i) <= data;
      end if;
    end process;
    in_ready(i) <= not ring_valid(UP);
    -- END-CORE
    out_valid(i) <= exits;
    out_data(i) <= data;
  -- BEGIN-CORE
  end generate;
  -- END-CORE
end architecture;
-- END-COMPONENT

-- The spec's ring_dut: N=4, 16-bit payloads, with flat ports.
library ieee;
use ieee.std_logic_1164.all;

entity ring_dut is
  port (
    clk, reset : in  std_logic;
    in_valid   : in  std_logic_vector(3 downto 0);
    in_dest    : in  std_logic_vector(7 downto 0);
    in_data    : in  std_logic_vector(63 downto 0);
    in_ready   : out std_logic_vector(3 downto 0);
    out_valid  : out std_logic_vector(3 downto 0);
    out_data   : out std_logic_vector(63 downto 0));
end entity;

architecture rtl of ring_dut is
  package data_types is new work.ring_types generic map (payload_t => std_logic_vector(15 downto 0));
  signal ins, outs : data_types.payloads_t(0 to 3);
begin
  wiring : for i in 0 to 3 generate
    ins(i) <= in_data(16 * i + 15 downto 16 * i);
    out_data(16 * i + 15 downto 16 * i) <= outs(i);
  end generate;
  u_ring : entity work.ring
    generic map (N => 4, DW => 2, types => data_types)
    port map (clk, reset, in_valid, in_dest, ins, in_ready, out_valid, outs);
end architecture;

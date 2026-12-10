-- The UART (../SPEC.md) in VHDL-2008: a transmit and a receive state machine (one clocked process each) sharing a
-- baud-tick prescaler, with a FIFO entity generic in its element type.
-- BEGIN-COMPONENT
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

-- A synchronous FIFO: an entry pushed in a cycle is at the head from the next cycle; full and empty reflect the
-- start of the cycle. The user must not push when full or pop when empty.
entity fifo is
  generic (type element_t; DEPTH : positive := 8);
  port (
    clk, reset : in  std_logic;
    push       : in  std_logic;
    push_data  : in  element_t;
    full       : out std_logic;
    pop        : in  std_logic;
    head       : out element_t;
    empty      : out std_logic);
end entity;

architecture rtl of fifo is
  -- BEGIN-CORE
  constant AW : natural := integer(ceil(log2(real(DEPTH))));
  type mem_t is array (0 to DEPTH - 1) of element_t;
  signal mem    : mem_t;
  signal wr, rd : unsigned(AW downto 0);  -- With a wrap bit, to tell full from empty.
begin
  empty <= '1' when wr = rd else '0';
  full  <= '1' when wr(AW) /= rd(AW) and wr(AW - 1 downto 0) = rd(AW - 1 downto 0) else '0';
  head  <= mem(to_integer(rd(AW - 1 downto 0)));

  process (clk) begin
    if rising_edge(clk) then
      if reset then
        wr <= (others => '0');
        rd <= (others => '0');
      else
        if push then
          wr <= wr + 1;
        end if;
        if pop then
          rd <= rd + 1;
        end if;
      end if;
      if push then
        mem(to_integer(wr(AW - 1 downto 0))) <= push_data;
      end if;
    end if;
  end process;
  -- END-CORE
end architecture;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity uart_dut is
  port (
    clk, reset       : in  std_logic;
    divisor          : in  std_logic_vector(15 downto 0);
    data_bits        : in  std_logic_vector(3 downto 0);
    parity           : in  std_logic_vector(1 downto 0);
    stop_bits        : in  std_logic;
    tx_valid         : in  std_logic;
    tx_data          : in  std_logic_vector(8 downto 0);
    tx_ready         : out std_logic;
    txd              : out std_logic;
    rxd              : in  std_logic;
    rx_valid         : out std_logic;
    rx_data          : out std_logic_vector(8 downto 0);
    rx_parity_error  : out std_logic;
    rx_framing_error : out std_logic;
    rx_ready         : in  std_logic;
    rx_overrun       : out std_logic);
end entity;

architecture rtl of uart_dut is
  -- BEGIN-CORE
  subtype data_t is std_logic_vector(8 downto 0);
  type parity_t is (NONE, EVEN, ODD);
  type rx_entry_t is record
    data                        : data_t;
    parity_error, framing_error : std_logic;
  end record;
  type state_t is (IDLE, START, DATA, PARITY_BIT, STOP);  -- The bit being sent or received.

  -- The parity bit for the low n bits of d.
  function parity_of(d : data_t; n : natural; mode : parity_t) return std_logic is
    variable p : std_logic;
  begin
    p := '1' when mode = ODD else '0';
    for i in d'range loop
      if i < n then
        p := p xor d(i);
      end if;
    end loop;
    return p;
  end function;

  signal nbits : natural range 0 to 15;  -- data_bits
  signal mode  : parity_t;
  signal nstop : natural range 1 to 2;
  signal presc : unsigned(15 downto 0);
  signal tick  : std_logic;

  signal tx_state                           : state_t;
  signal tx_sub                             : unsigned(3 downto 0);  -- Tick within the bit.
  signal tx_bit                             : natural range 0 to 8;  -- Data or stop bit index.
  signal tx_shift, tx_head                  : data_t;
  signal tx_par, tx_full, tx_empty, tx_load : std_logic;

  signal rx_state                   : state_t;
  signal sync                       : std_logic_vector(1 downto 0);  -- The rxd synchronizer.
  signal rx_sub                     : unsigned(3 downto 0);  -- Sample index of the current tick.
  signal rx_bit                     : natural range 0 to 8;  -- Data bit index.
  signal rx_samples                 : std_logic_vector(1 downto 0);  -- Samples 7 and 8.
  signal rx_d                       : data_t;
  signal rx_perr, rx_full, rx_empty : std_logic;
  signal rx_done, line, vote        : std_logic;
  signal rx_head                    : rx_entry_t;
begin
  nbits <= to_integer(unsigned(data_bits));
  mode  <= parity_t'val(to_integer(unsigned(parity)));
  nstop <= 2 when stop_bits else 1;

  -- Baud prescaler: a tick every divisor cycles; a bit lasts 16 ticks.
  tick <= '1' when presc = unsigned(divisor) - 1 else '0';
  process (clk) begin
    if rising_edge(clk) then
      if reset or tick then
        presc <= (others => '0');
      else
        presc <= presc + 1;
      end if;
    end if;
  end process;

  ---- Transmitter ----
  tx_fifo : entity work.fifo
    generic map (element_t => data_t)
    port map (clk, reset, push => tx_valid and not tx_full, push_data => tx_data, full => tx_full,
              pop => tx_load, head => tx_head, empty => tx_empty);
  tx_ready <= not tx_full;

  -- Start a frame from idle, or back to back at the end of the last stop bit.
  tx_load <= '1' when tick = '1' and tx_empty = '0'
                      and (tx_state = IDLE or (tx_state = STOP and tx_sub = 15 and tx_bit = nstop - 1)) else '0';

  transmitter : process (clk) begin
    if rising_edge(clk) then
      if reset then
        tx_state <= IDLE;
        txd      <= '1';
      elsif tx_load then
        tx_state <= START;
        tx_sub   <= (others => '0');
        tx_shift <= tx_head;
        tx_par   <= parity_of(tx_head, nbits, mode);
        txd      <= '0';
      elsif tick = '1' and tx_state /= IDLE then
        tx_sub <= tx_sub + 1;
        if tx_sub = 15 then
          case tx_state is
            when START =>
              tx_state <= DATA;
              tx_bit   <= 0;
              txd      <= tx_shift(0);
            when DATA =>
              if tx_bit = nbits - 1 then
                tx_bit <= 0;
                if mode = NONE then
                  tx_state <= STOP;
                  txd      <= '1';
                else
                  tx_state <= PARITY_BIT;
                  txd      <= tx_par;
                end if;
              else
                tx_bit   <= tx_bit + 1;
                tx_shift <= tx_shift srl 1;
                txd      <= tx_shift(1);
              end if;
            when PARITY_BIT =>
              tx_state <= STOP;
              txd      <= '1';
            when STOP =>
              if tx_bit = nstop - 1 then
                tx_state <= IDLE;
              else
                tx_bit <= tx_bit + 1;
              end if;
            when IDLE =>
              null;
          end case;
        end if;
      end if;
    end if;
  end process;

  ---- Receiver ----
  line    <= sync(1);
  vote    <= (rx_samples(0) and rx_samples(1)) or (line and (rx_samples(0) or rx_samples(1)));
  rx_done <= '1' when tick = '1' and rx_state = STOP and rx_sub = 9 else '0';

  process (clk) begin
    if rising_edge(clk) then
      if reset then
        sync       <= "11";
        rx_overrun <= '0';
      else
        sync       <= sync(0) & rxd;
        rx_overrun <= rx_done and rx_full;
      end if;
    end if;
  end process;

  receiver : process (clk) begin
    if rising_edge(clk) then
      if reset then
        rx_state <= IDLE;
      elsif tick then
        if rx_state = IDLE then
          if not line then  -- Sample 0 of the start bit.
            rx_state <= START;
            rx_sub   <= to_unsigned(1, 4);
            rx_d     <= (others => '0');
            rx_perr  <= '0';
          end if;
        else
          rx_sub <= rx_sub + 1;
          if rx_sub = 7 or rx_sub = 8 then
            rx_samples <= line & rx_samples(1);
          end if;
          case rx_state is
            when START =>
              if rx_sub = 9 and vote = '1' then
                rx_state <= IDLE;  -- A glitch, not a start bit.
              elsif rx_sub = 15 then
                rx_state <= DATA;
                rx_bit   <= 0;
              end if;
            when DATA =>
              if rx_sub = 9 then
                rx_d(rx_bit) <= vote;
              end if;
              if rx_sub = 15 then
                if rx_bit = nbits - 1 then
                  rx_state <= STOP when mode = NONE else PARITY_BIT;
                else
                  rx_bit <= rx_bit + 1;
                end if;
              end if;
            when PARITY_BIT =>
              if rx_sub = 9 then
                rx_perr <= vote xor parity_of(rx_d, nbits, mode);
              end if;
              if rx_sub = 15 then
                rx_state <= STOP;
              end if;
            when STOP =>
              if rx_sub = 9 then
                rx_state <= IDLE;  -- Ignore any second stop bit.
              end if;
            when IDLE =>
              null;
          end case;
        end if;
      end if;
    end if;
  end process;

  rx_fifo : entity work.fifo
    generic map (element_t => rx_entry_t)
    port map (clk, reset, push => rx_done and not rx_full, push_data => (rx_d, rx_perr, not vote),
              full => rx_full, pop => rx_ready and not rx_empty, head => rx_head, empty => rx_empty);
  rx_valid <= not rx_empty;
  -- END-CORE
  rx_data          <= rx_head.data;
  rx_parity_error  <= rx_head.parity_error;
  rx_framing_error <= rx_head.framing_error;
end architecture;
-- END-COMPONENT

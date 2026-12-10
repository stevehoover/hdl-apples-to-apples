-- core_jpeg's 2-D IDCT, jpeg_idct (../../jpeg-idct2d/SPEC.md), in VHDL-2008. Dequantized coefficients arrive one at a
-- time, by position in their 8x8 block, and each block's 64 results leave in column-major order with the block's id:
--
--   coefficients -> block_buffer (4 blocks)  -> idct_1d (rows)    -> block_buffer (2 blocks, read by column)
--                -> idct_1d (columns)        -> results, with the block's id from a FIFO of eight
--
-- One entity, block_buffer, specialized by generics, serves as both the input buffer and the transpose buffer: four
-- banks of synchronous-read memory (a generate loop), so that a cycle reads four values of a row (or column) in the
-- order idct_1d takes them. idct_1d is the jpeg-idct design's (idct_1d.vhd), instantiated for rows and for columns.
-- The id FIFO is inline: a few lines. Reset (and an image start) clears only control state: valids, pointers,
-- states and the input buffer's written-coefficient bits. The jpeg-idct2d design's (../../jpeg-idct2d/vhdl/), copied
-- as a team reuses its own modules: only the code-tier markers differ, as it's a sub-block of jpeg_core here (its
-- entity is stitching: METRICS.md "Code tiers").

-- BEGIN-COMPONENT
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use work.idct_types.all;

-- Blocks of 64 values, written one at a time by row-major position and read four per cycle, a row (or with
-- TRANSPOSE, a column) every eight cycles, in the order idct_1d takes them (out_idx_o 0-7): even-numbered values of
-- the row at indexes 0, 2, 5 and 7, odd-numbered at 1, 3, 4 and 6. BLOCKS blocks (a power of 2) are written and read
-- in turn: a block is complete at in_last_i, and its read-out (two cycles after it's complete and out_ready_i, then
-- 64 cycles) frees it. With SPARSE, values not written since the block was last read out read as 0.
-- BEGIN-CORE
-- BEGIN-STITCH
entity block_buffer is
  generic (W : positive := 16; BLOCKS : positive := 4; TRANSPOSE, SPARSE : boolean := false);
  port (
    clk_i, rst_i : in  std_logic;
    flush_i      : in  std_logic;
    in_valid_i   : in  std_logic;  -- A value, written only if in_accept_o.
    in_data_i    : in  signed(W - 1 downto 0);
    in_idx_i     : in  unsigned(5 downto 0);
    in_last_i    : in  std_logic;  -- Completes the block being written, if in_accept_o.
    in_accept_o  : out std_logic;  -- The block being written isn't complete.
    out_ready_i  : in  std_logic;
    out_valid_o  : out std_logic;
    out_data_o   : out signed_array(0 to 3)(W - 1 downto 0);
    out_idx_o    : out unsigned(2 downto 0));
end entity;

architecture rtl of block_buffer is
  -- END-STITCH
  constant B : natural := integer(ceil(log2(real(BLOCKS))));
  type bank_t is array (0 to BLOCKS * 16 - 1) of signed(W - 1 downto 0);
  type state_t is (IDLE, SETUP, ACTIVE);

  -- Bank k holds values 2k and 2k+1 of each row (TRANSPOSE: of each column), so that a cycle reads one from each.
  -- A value's address in its bank: its block, then its row (column) and which of the pair it is.
  function bank(idx : unsigned(5 downto 0)) return natural is
  begin
    if TRANSPOSE then
      return to_integer(idx(5 downto 4));
    end if;
    return to_integer(idx(2 downto 1));
  end function;
  function offset(idx : unsigned(5 downto 0)) return unsigned is
  begin
    if TRANSPOSE then
      return idx(3 downto 0);
    end if;
    return idx(5 downto 3) & idx(0);
  end function;
  -- The value bank k outputs at read-out position pos (row or column pos(5 downto 3), index pos(2 downto 0)).
  function value(pos : unsigned(5 downto 0); k : natural) return unsigned is
    constant odd : std_logic := pos(0) xor pos(2);
  begin
    if TRANSPOSE then
      return to_unsigned(k, 2) & odd & pos(5 downto 3);
    end if;
    return pos(5 downto 3) & to_unsigned(k, 2) & odd;
  end function;

  -- Blocks complete and not yet read out, and the blocks being written and read.
  signal state          : state_t;
  signal complete       : std_logic_vector(0 to BLOCKS - 1);
  signal wr_blk, rd_blk : unsigned(B - 1 downto 0);
  signal rd_pos         : unsigned(5 downto 0);
  signal wr, rd_done    : std_logic;
  signal rd_next        : unsigned(5 downto 0);
  signal rd_addr        : unsigned(B + 3 downto 0);
  signal rd_data        : signed_array(0 to 3)(W - 1 downto 0);
begin
  wr <= in_valid_i and in_accept_o;
  rd_done <= '1' when state = ACTIVE and rd_pos = 63 else '0';
  in_accept_o <= not complete(to_integer(wr_blk));

  control : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i or flush_i then
        state <= IDLE;
        complete <= (others => '0');
        wr_blk <= (others => '0');
        rd_blk <= (others => '0');
        rd_pos <= (others => '0');
      else
        if in_last_i and in_accept_o then
          complete(to_integer(wr_blk)) <= '1';
          wr_blk <= wr_blk + 1;
        end if;
        if rd_done then
          complete(to_integer(rd_blk)) <= '0';
          rd_blk <= rd_blk + 1;
        end if;
        case state is
          when IDLE =>
            if complete(to_integer(rd_blk)) and out_ready_i then
              state <= SETUP;
            end if;
          when SETUP =>
            state <= ACTIVE;
          when ACTIVE =>
            rd_pos <= rd_pos + 1;
            if rd_pos = 63 then
              state <= IDLE;
            end if;
        end case;
      end if;
    end if;
  end process;
  out_valid_o <= '1' when state = ACTIVE else '0';
  out_idx_o <= rd_pos(2 downto 0);

  -- The banks, read (while reading a block) a cycle ahead: in SETUP the first position, then each next one. A memory
  -- per bank, not SV's one two-dimensional array: GHDL infers no RAM from an array of arrays written at a run-time
  -- bank index, emitting it as discrete flops and muxes.
  rd_next <= rd_pos + 1 when state = ACTIVE else rd_pos;
  rd_addr <= rd_blk & offset(value(rd_next, 0));
  banks : for k in 0 to 3 generate
    signal mem : bank_t;
  begin
    process (clk_i) begin
      if rising_edge(clk_i) then
        if wr = '1' and bank(in_idx_i) = k then
          mem(to_integer(wr_blk & offset(in_idx_i))) <= in_data_i;
        end if;
        if state /= IDLE then
          rd_data(k) <= mem(to_integer(rd_addr));
        end if;
      end if;
    end process;
  end generate;

  zeros : if SPARSE generate
    -- Which values each block has had written since its last read-out, read alongside the banks.
    type written_t is array (0 to BLOCKS - 1) of std_logic_vector(0 to 63);
    signal written    : written_t;
    signal rd_written : std_logic_vector(0 to 3);
  begin
    process (clk_i) begin
      if rising_edge(clk_i) then
        if rst_i or flush_i then
          written <= (others => (others => '0'));
        else
          if rd_done then
            written(to_integer(rd_blk)) <= (others => '0');
          end if;
          if wr then
            written(to_integer(wr_blk))(to_integer(in_idx_i)) <= '1';
          end if;
        end if;
        if state /= IDLE then
          for k in rd_written'range loop
            rd_written(k) <= written(to_integer(rd_blk))(to_integer(value(rd_next, k)));
          end loop;
        end if;
      end if;
    end process;
    zero : for k in 0 to 3 generate
      out_data_o(k) <= rd_data(k) when rd_written(k) else (others => '0');
    end generate;
  else generate
    out_data_o <= rd_data;
  end generate;
  -- END-CORE
end architecture;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.idct_types.all;

-- BEGIN-CORE
-- BEGIN-STITCH
entity jpeg_idct is
  port (
    clk_i, rst_i     : in  std_logic;
    img_start_i      : in  std_logic;  -- Empties the IDCT (held for an image's header).
    img_end_i        : in  std_logic;  -- (Unused, as in the original.)
    inport_valid_i   : in  std_logic;  -- A coefficient, written only if inport_accept_o.
    inport_data_i    : in  std_logic_vector(15 downto 0);
    inport_idx_i     : in  std_logic_vector(5 downto 0);  -- Its position in the block, row-major.
    inport_eob_i     : in  std_logic;  -- Ends the block (with or without a coefficient), if inport_accept_o.
    inport_id_i      : in  std_logic_vector(31 downto 0);  -- The block's id, taken at its end.
    outport_accept_i : in  std_logic;  -- The consumer has space for a block: checked before each block's read-out.
    inport_accept_o  : out std_logic;
    outport_valid_o  : out std_logic;
    outport_data_o   : out std_logic_vector(31 downto 0);
    outport_idx_o    : out std_logic_vector(5 downto 0);  -- Of the result, row-major (results leave by column).
    outport_id_o     : out std_logic_vector(31 downto 0));
end entity;

architecture rtl of jpeg_idct is
  -- END-STITCH
  -- The pipeline: coefficients to rows to columns.
  -- BEGIN-STITCH
  signal row_valid, x_valid, col_valid : std_logic;
  signal row_data                      : signed_array(0 to 3)(15 downto 0);
  signal col_data                      : signed_array(0 to 3)(31 downto 0);
  signal x_data                        : signed(31 downto 0);
  signal row_idx, col_idx              : unsigned(2 downto 0);
  signal x_idx                         : unsigned(5 downto 0);
  -- END-STITCH

  -- Block ids, from each block's end of input to its last result: a FIFO of eight (pointers with a wrap bit).
  -- BEGIN-LIBRARY
  type ids_t is array (0 to 7) of std_logic_vector(31 downto 0);
  signal ids                 : ids_t;
  signal id_wr, id_rd        : unsigned(3 downto 0);
  signal ids_full, ids_empty : std_logic;
  -- END-LIBRARY
begin
  -- BEGIN-STITCH
  u_blocks : entity work.block_buffer
    generic map (W => 16, BLOCKS => 4, SPARSE => true)
    port map (clk_i, rst_i, flush_i => img_start_i, in_valid_i => inport_valid_i, in_data_i => signed(inport_data_i),
              in_idx_i => unsigned(inport_idx_i), in_last_i => inport_eob_i, in_accept_o => inport_accept_o,
              out_ready_i => outport_accept_i, out_valid_o => row_valid, out_data_o => row_data,
              out_idx_o => row_idx);
  u_rows : entity work.idct_1d
    generic map (INPUT_WIDTH => 16, OUT_SHIFT => 11)
    port map (clk_i, rst_i, img_start_i, inport_valid_i => row_valid, inport_data_i => row_data,
              inport_idx_i => row_idx, outport_valid_o => x_valid, outport_data_o => x_data, outport_idx_o => x_idx);
  u_transpose : entity work.block_buffer  -- (Never full: it drains as fast as it fills.)
    generic map (W => 32, BLOCKS => 2, TRANSPOSE => true)
    port map (clk_i, rst_i, flush_i => img_start_i, in_valid_i => x_valid, in_data_i => x_data, in_idx_i => x_idx,
              in_last_i => x_valid and (x_idx ?= 63), in_accept_o => open, out_ready_i => '1',
              out_valid_o => col_valid, out_data_o => col_data, out_idx_o => col_idx);
  u_cols : entity work.idct_1d
    generic map (INPUT_WIDTH => 32, OUT_SHIFT => 15, TRANSPOSE => true)
    port map (clk_i, rst_i, img_start_i, inport_valid_i => col_valid, inport_data_i => col_data,
              inport_idx_i => col_idx, outport_valid_o => outport_valid_o,
              std_logic_vector(outport_data_o) => outport_data_o, std_logic_vector(outport_idx_o) => outport_idx_o);
  -- END-STITCH

  -- Ends of blocks the input buffer doesn't accept are pushed too, as in the original; when the FIFO is empty, its
  -- output is whatever its read pointer addresses.
  -- BEGIN-LIBRARY
  ids_full <= id_wr ?= (id_rd xor "1000");
  ids_empty <= id_wr ?= id_rd;
  id_fifo : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i or img_start_i then
        id_wr <= (others => '0');
        id_rd <= (others => '0');
      else
        if inport_eob_i and not ids_full then
          ids(to_integer(id_wr(2 downto 0))) <= inport_id_i;
          id_wr <= id_wr + 1;
        end if;
        if outport_valid_o and (outport_idx_o ?= 6x"3F") and not ids_empty then
          id_rd <= id_rd + 1;
        end if;
      end if;
    end if;
  end process;
  outport_id_o <= ids(to_integer(id_rd(2 downto 0)));
  -- END-LIBRARY
  -- END-CORE
end architecture;
-- END-COMPONENT

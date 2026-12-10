-- core_jpeg's jpeg_mcu_proc in VHDL-2008: Huffman decoding of the scan, block by block, from the bit buffer. A block
-- starts when the dequantizer has space for it; then for each code: fetch (the bit buffer's next 32 bits), look the
-- code up in its table (jpeg_dht, a cycle), and output its coefficient, popping the code and the coefficient's bits.
-- The first code is the DC difference from the component's previous DC; the rest are AC coefficients after runs of
-- zeros, to the end of the block. jpeg_mcu_id gives each block's id; after the image's last block, end-of-image
-- blocks follow.

-- BEGIN-COMPONENT
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- BEGIN-CORE
-- BEGIN-STITCH
entity jpeg_mcu_proc is
  port (
    clk_i, rst_i           : in  std_logic;
    img_start_i, img_end_i : in  std_logic;
    img_width_i            : in  std_logic_vector(15 downto 0);
    img_mode_i             : in  std_logic_vector(1 downto 0);
    inport_valid_i         : in  std_logic;  -- The bit buffer's next 32 bits.
    inport_data_i          : in  unsigned(31 downto 0);
    lookup_valid_i         : in  std_logic;
    lookup_width_i         : in  unsigned(4 downto 0);
    lookup_value_i         : in  unsigned(7 downto 0);
    outport_blk_space_i    : in  std_logic;
    inport_pop_o           : out unsigned(5 downto 0);  -- Bits consumed.
    lookup_req_o           : out std_logic;
    lookup_table_o         : out unsigned(1 downto 0);  -- Chrominance, AC.
    lookup_input_o         : out unsigned(15 downto 0);
    outport_valid_o        : out std_logic;  -- A coefficient,
    outport_data_o         : out unsigned(15 downto 0);
    outport_idx_o          : out unsigned(5 downto 0);  -- at its position in zig-zag order,
    outport_id_o           : out std_logic_vector(31 downto 0);  -- of this block.
    outport_eob_o          : out std_logic);  -- The block ends.
end entity;

architecture rtl of jpeg_mcu_proc is
  -- END-STITCH
  type state_t is (IDLE, FETCH, LOOKUP, OUTPUT, END_BLOCK, END_IMAGE);
  type dc_t is array (0 to 2) of unsigned(15 downto 0);  -- Per component.

  -- The coefficient from its size's bits, sign-extended as T.81 F.2.2.1's EXTEND does (a leading 0 is negative).
  function extend(v : unsigned(15 downto 0); n : natural range 0 to 15) return unsigned is
  begin
    if n /= 0 and v(n - 1) = '0' then
      return v - shift_left(to_unsigned(1, 16), n) + 1;
    end if;
    return v;
  end function;

  signal state        : state_t;
  signal start, first : std_logic;  -- A block starts; its first code (the DC's) is next.
  signal coeff_idx    : unsigned(6 downto 0);  -- The next coefficient's (64 at the block's end; at most 79).
  signal block_end    : std_logic;
  signal kind         : unsigned(1 downto 0);  -- Y, Cb, Cr or end of image.
  signal width        : unsigned(4 downto 0);
  signal symbol       : unsigned(7 downto 0);
  signal rest         : unsigned(15 downto 0);
  signal size         : natural range 0 to 15;
  signal pred, value  : unsigned(15 downto 0);
  signal coeff, dc    : unsigned(15 downto 0);
  signal dc_pred      : dc_t;
  signal push         : std_logic;
  -- BEGIN-STITCH
  signal end_of_image : std_logic;
begin
  u_id : entity work.jpeg_mcu_id
    port map (clk_i, rst_i, img_start_i, img_end_i, img_width_i, img_mode_i, start_of_block_i => start,
              end_of_block_i => block_end, block_id_o => outport_id_o, end_of_image_o => end_of_image);
  -- END-STITCH
  kind <= unsigned(outport_id_o(31 downto 30));
  block_end <= '1' when state = END_BLOCK else '0';

  -- The sequence: a block's codes, or after the image's last block, end-of-image blocks (until the image ends).
  start <= outport_blk_space_i and (end_of_image or inport_valid_i) when state = IDLE else '0';
  fsm : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i or img_start_i then
        state <= IDLE;
      else
        case state is
          when IDLE =>
            if start then
              state <= END_IMAGE when end_of_image else FETCH;
            end if;
          when FETCH =>
            if coeff_idx >= 63 then
              state <= END_BLOCK;
            elsif inport_valid_i then
              state <= LOOKUP;
            end if;
          when LOOKUP =>
            if lookup_valid_i then
              state <= OUTPUT;
            end if;
          when OUTPUT =>
            state <= FETCH;
          when END_BLOCK =>
            state <= IDLE;
          when END_IMAGE =>
            if not img_end_i then
              state <= IDLE;
            end if;
        end case;
      end if;
      if rst_i = '1' or state = IDLE then
        first <= '1';
      elsif state = OUTPUT then
        first <= '0';
      end if;
    end if;
  end process;

  -- The lookup: the code's length and symbol (run of zeros (7 downto 4), coefficient size in bits (3 downto 0)), and
  -- the 16 bits after the code.
  code : process (clk_i) begin
    if rising_edge(clk_i) then
      if state = LOOKUP and lookup_valid_i = '1' then
        width <= lookup_width_i;
        symbol <= lookup_value_i;
        rest <= resize(shift_right(inport_data_i, 16 - to_integer(lookup_width_i)), 16);
      end if;
    end if;
  end process;
  size <= to_integer(symbol(3 downto 0));
  lookup_req_o <= inport_valid_i when state = FETCH else '0';
  lookup_table_o <= (kind ?/= 0) & not first;
  lookup_input_o <= inport_data_i(31 downto 16);
  inport_pop_o <= resize(width, 6) + size when state = OUTPUT else (others => '0');

  -- The coefficient; a DC coefficient's added to its component's previous DC (reset at each image's start).
  pred <= dc_pred(to_integer(kind)) when coeff_idx = 0 else (others => '0');
  value <= extend(shift_right(rest, 16 - size), size) + pred;
  coefficient : process (clk_i) begin
    if rising_edge(clk_i) then
      if state = OUTPUT then
        coeff <= value;
        if coeff_idx = 0 then
          dc <= value;
        end if;
      end if;
      if img_start_i then
        dc_pred <= (others => (others => '0'));
      elsif block_end then
        dc_pred(to_integer(kind)) <= dc;
      end if;
    end if;
  end process;

  -- The coefficient index: a step per code after the DC's, plus an AC code's run of zeros (ZRL, F0: 15 and its own
  -- step), or to 64 at an end of block (EOB, 00).
  index : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i = '1' or img_start_i = '1' or block_end = '1' then
        coeff_idx <= (others => '0');
      elsif state = FETCH and first = '0' and inport_valid_i = '1' then
        coeff_idx <= coeff_idx + 1;
      elsif state = OUTPUT and coeff_idx /= 0 then
        coeff_idx <= to_unsigned(64, 7) when symbol = 0 else coeff_idx + symbol(7 downto 4);
      end if;
    end if;
  end process;

  -- Output, the cycle after OUTPUT (an EOB code's: not valid), or each cycle of an end-of-image block.
  emit : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i then
        push <= '0';
      else
        push <= '1' when state = OUTPUT or state = END_IMAGE else '0';
      end if;
    end if;
  end process;
  outport_valid_o <= push and (coeff_idx ?< 64);
  outport_data_o <= coeff;
  outport_idx_o <= coeff_idx(5 downto 0);
  outport_eob_o <= '1' when state = END_BLOCK or (state = END_IMAGE and push = '1') else '0';
  -- END-CORE
end architecture;
-- END-COMPONENT

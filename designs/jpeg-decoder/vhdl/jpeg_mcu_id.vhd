-- core_jpeg's jpeg_mcu_id in VHDL-2008: the kind (Y, Cb, Cr) and position of each block, in the scan's order of
-- blocks within MCUs (monochrome: Y; 4:4:4: Y Cb Cr; 4:2:0: four Y blocks, a 2x2 square, then Cb and Cr), and the end
-- of the image: the block after the last row's last MCU, for which it reports an end-of-image (EOI) block.

-- BEGIN-COMPONENT
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- BEGIN-CORE
-- BEGIN-STITCH
entity jpeg_mcu_id is
  port (
    clk_i, rst_i                     : in  std_logic;
    img_start_i, img_end_i           : in  std_logic;
    img_width_i                      : in  std_logic_vector(15 downto 0);
    img_mode_i                       : in  std_logic_vector(1 downto 0);
    start_of_block_i, end_of_block_i : in  std_logic;
    block_id_o                       : out std_logic_vector(31 downto 0);  -- Kind, row (14 bits), column (blocks).
    end_of_image_o                   : out std_logic);
end entity;

architecture rtl of jpeg_mcu_id is
  -- END-STITCH
  type mode_t is (MONOCHROME, YCBCR_444, YCBCR_420, UNSUPPORTED);
  type kind_t is (Y, CB, CR, EOI);

  signal mode                                 : mode_t;
  signal kind                                 : kind_t;
  signal mcu_idx                              : unsigned(2 downto 0);
  signal block_x, block_y, y_count, mcu_row   : unsigned(15 downto 0);
  signal blocks_x, next_x, y_next             : unsigned(15 downto 0);
  signal row_end, mcu_row_end                 : boolean;
begin
  mode <= mode_t'val(to_integer(unsigned(img_mode_i)));

  -- The block's kind, and in 4:2:0 its index in the MCU (0-3: Y, 4: Cb, 5: Cr).
  kinds : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i or img_start_i then
        kind <= Y;
        mcu_idx <= "000";
      elsif start_of_block_i and end_of_image_o then
        kind <= EOI;
        mcu_idx <= "000";
      elsif mode = MONOCHROME then
        kind <= Y;
      elsif mode = YCBCR_444 and end_of_block_i = '1' then
        kind <= Y when kind = CR else kind_t'succ(kind);
      elsif mode = YCBCR_420 and end_of_block_i = '1' then
        mcu_idx <= "000" when mcu_idx = 5 else mcu_idx + 1;
        kind <= CB when mcu_idx = 3 else CR when mcu_idx = 4 else Y;
      end if;
    end if;
  end process;

  -- The block's position. Monochrome and 4:4:4 step a block at a time (at the end of an MCU's last block); 4:2:0
  -- places each Y block in its MCU's 2x2 square as it starts, from y_count (the Y blocks started in the MCU row, four
  -- per MCU) and mcu_row (the MCU row's top block row). The image ends at the end of the last block row (in 4:2:0, as
  -- the last MCU's Cr block starts).
  blocks_x <= shift_right(unsigned(img_width_i) + 7, 3);  -- Blocks across.
  next_x <= block_x + 1;
  y_next <= y_count + 1;
  row_end <= next_x = blocks_x;
  mcu_row_end <= y_next = 2 * blocks_x;
  position : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i or img_start_i then
        block_x <= (others => '0');
        block_y <= (others => '0');
        y_count <= (others => '0');
        mcu_row <= (others => '0');
        end_of_image_o <= '0';
      elsif end_of_block_i = '1' and (mode = MONOCHROME or (mode = YCBCR_444 and kind = CR)) then
        block_x <= (others => '0') when row_end else next_x;
        if row_end then
          block_y <= block_y + 1;
          if img_end_i then
            end_of_image_o <= '1';
          end if;
        end if;
      elsif start_of_block_i = '1' and mode = YCBCR_420 and kind = Y then
        block_x <= '0' & y_count(15 downto 2) & mcu_idx(0);  -- (Twice the MCU's index, plus the column.)
        block_y <= mcu_row + mcu_idx(1);
        if mcu_idx < 4 then
          y_count <= (others => '0') when mcu_row_end else y_next;
          if mcu_row_end then
            mcu_row <= mcu_row + 2;
          end if;
        end if;
      elsif start_of_block_i = '1' and mode = YCBCR_420 and kind = CR and img_end_i = '1' and row_end then
        end_of_image_o <= '1';
      end if;
    end if;
  end process;

  block_id_o <= std_logic_vector(to_unsigned(kind_t'pos(kind), 2) & block_y(13 downto 0) & block_x);
  -- END-CORE
end architecture;
-- END-COMPONENT

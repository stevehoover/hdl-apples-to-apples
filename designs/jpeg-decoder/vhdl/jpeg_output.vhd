-- core_jpeg's jpeg_output (../../jpeg-output/SPEC.md) in VHDL-2008: the decoder's output stage. The 2-D IDCT's samples
-- (each block's 64 in column order, with the block's id: its kind and position) are written by position into three
-- block buffers, Y, Cb and Cr (jpeg_output_buffer: a RAM, a level count and a one-sample output stage, specialized by
-- generics), and each Y block's id, as a record, into a FIFO (jpeg_output_fifo, generic in its element type). Once a
-- block is buffered in all three (4:2:0: a whole MCU), its pixels are read out one per cycle in raster order (in 4:2:0,
-- each chroma sample for a 2x2 of pixels), converted to RGB and registered as the output, with their coordinates from
-- the id. The buffer's interface and the instantiations are the stitching; the FIFO (interface included) is library
-- code. Behavior is the original's, quirks included (noted "Original:"); reset clears only control state. The
-- jpeg-output design's (../../jpeg-output/vhdl/), copied as a team reuses its own modules: only the code-tier markers
-- differ, as it's a sub-block of jpeg_core here (its entity and its outputs' wiring are stitching: METRICS.md "Code
-- tiers").

-- BEGIN-COMPONENT
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

-- A block buffer: a RAM of BLOCKS 64-sample blocks, each sample written at its position in the block that the write
-- count has reached, and read out in order (raster order; for 4:2:0 chroma, an MCU's pixels in turn) through an
-- output stage: the RAM's registered read and a skid register, which keeps a sample offered but not taken.
-- BEGIN-CORE
-- BEGIN-STITCH
entity jpeg_output_buffer is
  generic (BLOCKS : positive := 8; CHROMA : boolean := false);
  port (
    clk_i, rst_i : in  std_logic;
    flush_i      : in  std_logic;  -- (An image start.)
    upsample_i   : in  std_logic;  -- 4:2:0 chroma read order (and levels in pixels).
    push_i       : in  std_logic;
    push_idx_i   : in  unsigned(5 downto 0);  -- The sample's position in its block.
    push_data_i  : in  std_logic_vector(31 downto 0);
    pop_i        : in  std_logic;
    data_o       : out std_logic_vector(31 downto 0);  -- The next sample (or, if there's none, the RAM's last read).
    level_o      : out unsigned(31 downto 0));  -- Samples written and not popped (4:2:0 chroma: pixels, 4 a sample).
end entity;

architecture rtl of jpeg_output_buffer is
  -- END-STITCH
  constant AW : natural := integer(ceil(log2(real(BLOCKS * 64))));
  type ram_t is array (0 to BLOCKS * 64 - 1) of std_logic_vector(31 downto 0);

  -- 4:2:0 chroma: pixel p of an MCU (in Y block p(7 downto 6), row p(5 downto 3), column p(2 downto 0)) reads row
  -- p(7) & p(5 downto 4) and column p(6) & p(2 downto 1) of the chroma block in slot `mcu`, which advances every 256
  -- pixels.
  function chroma_pos(p : unsigned(7 downto 0)) return unsigned is
  begin
    return p(7) & p(5 downto 4) & p(6) & p(2 downto 1);
  end function;

  signal ram                       : ram_t;
  signal wr_ptr, rd_ptr, rd_addr   : unsigned(AW - 1 downto 0);
  signal rd_data, skid_data        : std_logic_vector(31 downto 0);
  signal rd_valid, skid, valid     : std_logic;
  signal read_ok, advance          : std_logic;
  signal push_n                    : natural range 0 to 4;
  signal pix                       : unsigned(7 downto 0);
  signal mcu                       : unsigned(AW - 7 downto 0);
  signal up_addr                   : unsigned(5 downto 0);  -- The next 4:2:0 read's position.
begin
  -- The level: 32 bits, as the original's, since after an image's last pixel a 4:2:0 chroma level grows unbounded.
  push_n <= 0 when not push_i else 4 when upsample_i else 1;
  level : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i or flush_i then
        level_o <= (others => '0');
      elsif push_i or (pop_i and valid) then
        level_o <= level_o + push_n - (pop_i and valid);
      end if;
    end if;
  end process;

  -- A read is taken (the address advances) when there's a sample to read and the output stage is free or being
  -- popped. (Original: a chroma buffer reads while its level counts more than one sample, including the one in its
  -- output stage; the Y buffer while its write count is ahead of its reads.)
  read_ok <= level_o ?> 1 when CHROMA else wr_ptr ?/= rd_ptr;
  advance <= read_ok and (not valid or pop_i);

  -- (Original: a flush doesn't clear up_addr, so an image's first 4:2:0 read can use the last's.)
  pointers : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i or flush_i then
        wr_ptr <= (others => '0');
        rd_ptr <= (others => '0');
        pix <= (others => '0');
        mcu <= (others => '0');
      else
        if push_i then
          wr_ptr <= wr_ptr + 1;
        end if;
        if advance then
          rd_ptr <= rd_ptr + 1;
          pix <= pix + 1;
          if pix = 255 then
            mcu <= mcu + 1;
          end if;
        end if;
      end if;
      if rst_i then
        up_addr <= (others => '0');
      elsif advance then
        up_addr <= chroma_pos(pix + 1);
      end if;
    end if;
  end process;

  -- The RAM: written whenever a sample comes (a flush doesn't stop it), and read every cycle, registered. (Original:
  -- the read isn't held, and a pop with no sample shows it.)
  rd_addr <= mcu & up_addr when upsample_i else rd_ptr;
  memory : process (clk_i) begin
    if rising_edge(clk_i) then
      if push_i then
        ram(to_integer(wr_ptr(AW - 1 downto 6) & push_idx_i)) <= push_data_i;
      end if;
      rd_data <= ram(to_integer(rd_addr));
    end if;
  end process;

  -- The output stage: the sample read (if a read was taken), or the skid register's, which takes a read sample that
  -- isn't popped and holds it until it is.
  output : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i or flush_i then
        rd_valid <= '0';
        skid <= '0';
      else
        rd_valid <= advance;
        skid <= valid and not pop_i;
      end if;
      if rd_valid and not skid and not pop_i then
        skid_data <= rd_data;
      end if;
    end if;
  end process;
  valid <= rd_valid or skid;
  data_o <= skid_data when skid else rd_data;
end architecture;
-- END-CORE

library ieee;
use ieee.std_logic_1164.all;

-- A FIFO of DEPTH values of type T (pushes when full are dropped), its head readable even when empty.
-- BEGIN-CORE
-- BEGIN-LIBRARY
entity jpeg_output_fifo is
  generic (type T; DEPTH : positive := 8);
  port (
    clk_i, rst_i, flush_i : in  std_logic;
    push_i                : in  std_logic;
    data_i                : in  T;
    pop_i                 : in  std_logic;
    valid_o               : out std_logic;
    data_o                : out T);
end entity;

architecture rtl of jpeg_output_fifo is
  type mem_t is array (0 to DEPTH - 1) of T;
  signal mem            : mem_t;
  signal wr_ptr, rd_ptr : natural range 0 to DEPTH - 1;
  signal count          : natural range 0 to DEPTH;
  signal push, pop      : std_logic;
begin
  push <= push_i when count /= DEPTH else '0';
  pop <= pop_i and valid_o;
  process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i or flush_i then
        wr_ptr <= 0;
        rd_ptr <= 0;
        count <= 0;
      else
        if push then
          mem(wr_ptr) <= data_i;
          wr_ptr <= (wr_ptr + 1) mod DEPTH;
        end if;
        if pop then
          rd_ptr <= (rd_ptr + 1) mod DEPTH;
        end if;
        if push /= pop then
          count <= count + 1 when push else count - 1;
        end if;
      end if;
    end if;
  end process;
  valid_o <= '1' when count /= 0 else '0';
  data_o <= mem(rd_ptr);
end architecture;
-- END-LIBRARY
-- END-CORE

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- BEGIN-CORE
-- BEGIN-STITCH
entity jpeg_output is
  port (
    clk_i, rst_i                                          : in  std_logic;
    img_start_i, img_end_i                                : in  std_logic;
    img_width_i, img_height_i                             : in  std_logic_vector(15 downto 0);
    img_mode_i                                            : in  std_logic_vector(1 downto 0);
    inport_valid_i                                        : in  std_logic;
    inport_data_i                                         : in  std_logic_vector(31 downto 0);
    inport_idx_i                                          : in  std_logic_vector(5 downto 0);
    inport_id_i                                           : in  std_logic_vector(31 downto 0);
    outport_accept_i                                      : in  std_logic;
    inport_accept_o                                       : out std_logic;
    outport_valid_o                                       : out std_logic;
    outport_width_o, outport_height_o                     : out std_logic_vector(15 downto 0);
    outport_pixel_x_o, outport_pixel_y_o                  : out std_logic_vector(15 downto 0);
    outport_pixel_r_o, outport_pixel_g_o, outport_pixel_b_o : out std_logic_vector(7 downto 0);
    idle_o                                                : out std_logic);
end entity;

architecture rtl of jpeg_output is
  -- END-STITCH
  type mode_t is (MONOCHROME, YCBCR_444, YCBCR_420, UNSUPPORTED);
  type kind_t is (Y, CB, CR, EOI);  -- EOI: the blocks after an image's last.
  type block_id_t is record
    kind : kind_t;
    y    : unsigned(13 downto 0);  -- The block's position, in blocks.
    x    : unsigned(15 downto 0);
  end record;

  function to_block_id(v : std_logic_vector(31 downto 0)) return block_id_t is
  begin
    return (kind_t'val(to_integer(unsigned(v(31 downto 30)))), unsigned(v(29 downto 16)), unsigned(v(15 downto 0)));
  end function;

  -- Color conversion's products: c/4096 of v (wrapped to 32 bits as the original's), rounded down.
  function scale(v : signed(31 downto 0); c : natural) return signed is
    constant p : signed(63 downto 0) := v * c;
  begin
    return shift_right(p(31 downto 0), 12);
  end function;

  function saturate(v : signed(31 downto 0)) return std_logic_vector is
  begin
    if v < 0 then
      return x"00";
    elsif v > 255 then
      return x"FF";
    end if;
    return std_logic_vector(v(7 downto 0));
  end function;

  signal mode                     : mode_t;
  signal in_id                    : block_id_t;
  signal push_y, push_cb, push_cr : std_logic;
  signal push_id, upsample        : std_logic;
  signal pop, pop_id              : std_logic;
  signal active                   : std_logic;
  signal pix                      : unsigned(5 downto 0);
  signal quad                     : unsigned(1 downto 0);
  signal luma, r, g, b            : signed(31 downto 0);
  -- BEGIN-STITCH
  signal y_data, cb_data, cr_data    : std_logic_vector(31 downto 0);
  signal y_level, cb_level, cr_level : unsigned(31 downto 0);
  signal id_valid                    : std_logic;
  signal id                          : block_id_t;  -- The oldest Y block's: the one being output.
  -- END-STITCH
begin
  -- Samples go to their kind's buffer, end-of-image blocks' to all three; each Y block's id, with its first sample,
  -- to the FIFO.
  mode <= mode_t'val(to_integer(unsigned(img_mode_i)));
  in_id <= to_block_id(inport_id_i);
  push_y <= inport_valid_i when in_id.kind = Y or in_id.kind = EOI else '0';
  push_cb <= inport_valid_i when in_id.kind = CB or in_id.kind = EOI else '0';
  push_cr <= inport_valid_i when in_id.kind = CR or in_id.kind = EOI else '0';
  push_id <= push_y when unsigned(inport_idx_i) = 0 else '0';
  upsample <= '1' when mode = YCBCR_420 else '0';

  -- BEGIN-STITCH
  u_y : entity work.jpeg_output_buffer
    generic map (BLOCKS => 8)
    port map (clk_i, rst_i, flush_i => img_start_i, upsample_i => '0', push_i => push_y,
              push_idx_i => unsigned(inport_idx_i), push_data_i => inport_data_i, pop_i => pop, data_o => y_data,
              level_o => y_level);
  u_cb : entity work.jpeg_output_buffer
    generic map (BLOCKS => 4, CHROMA => true)
    port map (clk_i, rst_i, flush_i => img_start_i, upsample_i => upsample, push_i => push_cb,
              push_idx_i => unsigned(inport_idx_i), push_data_i => inport_data_i, pop_i => pop, data_o => cb_data,
              level_o => cb_level);
  u_cr : entity work.jpeg_output_buffer
    generic map (BLOCKS => 4, CHROMA => true)
    port map (clk_i, rst_i, flush_i => img_start_i, upsample_i => upsample, push_i => push_cr,
              push_idx_i => unsigned(inport_idx_i), push_data_i => inport_data_i, pop_i => pop, data_o => cr_data,
              level_o => cr_level);
  u_ids : entity work.jpeg_output_fifo
    generic map (T => block_id_t, DEPTH => 8)
    port map (clk_i, rst_i, flush_i => img_start_i, push_i => push_id, data_i => in_id, pop_i => pop_id,
              valid_o => id_valid, data_o => id);
  -- END-STITCH

  -- Blocks are taken while there's room for two more Y blocks and a chroma block's worth of 4:2:0 pixels, and always
  -- once idle. (Original: the Cr level stands for both chroma buffers'.)
  inport_accept_o <= '1' when (y_level <= 384 and cr_level <= 128) or idle_o = '1' else '0';

  -- Read-out: a block's 64 pixels (pix), one per cycle that the output register is free, from when it's buffered
  -- (4:2:0: its whole MCU, for the first of the MCU's four Y blocks, counted by quad). (Original: an unsupported
  -- mode waits as 4:2:0 does.)
  pop <= active and (not outport_valid_o or outport_accept_i);
  pop_id <= pop when pix = 63 else '0';
  readout : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i or img_start_i then
        active <= '0';
        pix <= (others => '0');
        quad <= (others => '0');
      elsif not active then
        case mode is
          when MONOCHROME => active <= y_level ?>= 64;
          when YCBCR_444 => active <= (y_level ?>= 64) and (cb_level ?>= 64) and (cr_level ?>= 64);
          when others => active <= (quad ?/= 0) or ((y_level ?>= 256) and (cb_level ?>= 256) and (cr_level ?>= 256));
        end case;
      elsif pop then
        pix <= pix + 1;
        if pix = 63 then
          active <= '0';
          if upsample then
            quad <= quad + 1;
          end if;
        end if;
      end if;
    end if;
  end process;

  -- Color conversion (JFIF YCbCr to RGB, coefficients in 1/4096ths; samples are centered on 0), saturated.
  luma <= 128 + signed(y_data);
  r <= luma when mode = MONOCHROME else luma + scale(signed(cr_data), 5743);  -- 1.402 Cr
  g <= luma when mode = MONOCHROME else  -- 0.34414 Cb, 0.71414 Cr
       luma - scale(signed(cb_data), 1410) - scale(signed(cr_data), 2925);
  b <= luma when mode = MONOCHROME else luma + scale(signed(cb_data), 7258);  -- 1.772 Cb

  -- The output pixel, registered as it's popped (at its block's position x 8, plus its column and row), valid
  -- unless it's an end-of-image block's.
  output : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i then
        outport_valid_o <= '0';
      elsif not outport_valid_o or outport_accept_i then
        outport_valid_o <= active when id.kind /= EOI else '0';
      end if;
      if pop then
        outport_pixel_x_o <= std_logic_vector(id.x(12 downto 0) & pix(2 downto 0));
        outport_pixel_y_o <= std_logic_vector(id.y(12 downto 0) & pix(5 downto 3));
        outport_pixel_r_o <= saturate(r);
        outport_pixel_g_o <= saturate(g);
        outport_pixel_b_o <= saturate(b);
      end if;
    end if;
  end process;

  -- Idle from reset, and from when an end-of-image block is the oldest, until the next image.
  idle : process (clk_i) begin
    if rising_edge(clk_i) then
      if rst_i then
        idle_o <= '1';
      elsif img_start_i then
        idle_o <= '0';
      elsif id_valid = '1' and id.kind = EOI then
        idle_o <= '1';
      end if;
    end if;
  end process;
  -- BEGIN-STITCH
  outport_width_o <= img_width_i;
  outport_height_o <= img_height_i;
  -- END-STITCH
  -- END-CORE
end architecture;
-- END-COMPONENT

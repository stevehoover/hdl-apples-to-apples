// core_jpeg's jpeg_dqt in DFHDL: the quantization tables (DQT segments' bodies, written into a 4 x 64-byte RAM) and a
// two-stage pipeline that dequantizes each coefficient (times its table's entry, read from the RAM in the first
// stage) and moves it from zig-zag order to its row-major position in the block.

// BEGIN-COMPONENT
import dfhdl.*
import dfhdl.hw.constraints.timing

// BEGIN-CORE
// BEGIN-STITCH
class JpegDqt extends RTDesign:
  val img_start_i        = Bit      <> IN  // Drops the coefficients in flight.
  val img_dqt_table_y_i, img_dqt_table_cb_i, img_dqt_table_cr_i = Bits(2) <> IN
  val cfg_valid_i        = Bit      <> IN  // A DQT segment's body: per table, its number then 64 entries.
  val cfg_data_i         = Bits(8)  <> IN
  val cfg_last_i         = Bit      <> IN
  val inport_valid_i     = Bit      <> IN  // A coefficient.
  val inport_data_i      = UInt(16) <> IN
  val inport_idx_i       = UInt(6)  <> IN  // Its position in zig-zag order.
  val inport_id_i        = BlockId  <> IN  // Its block's.
  val inport_eob_i       = Bit      <> IN  // The block ends (with or without a coefficient).
  val outport_accept_i   = Bit      <> IN  // The IDCT can take a block.
  val inport_blk_space_o = Bit      <> OUT // A block may start: the IDCT can take it and no block end is in flight.
  val outport_valid_o    = Bit      <> OUT.REG init 0
  val outport_data_o     = UInt(16) <> OUT.REG
  val outport_idx_o      = UInt(6)  <> OUT.REG // Row-major.
  val outport_id_o       = BlockId  <> OUT.REG
  val outport_eob_o      = Bit      <> OUT
  // END-STITCH

  // Zig-zag order (T.81 Figure 5): the k-th coefficient's row-major position is ZIGZAG(k). The scan runs along the
  // anti-diagonals (row + column = d), down-left on odd ones and up-right on even ones.
  val ZIGZAG: UInt[6] X 64 <> CONST =
    (for (d <- 0 until 15; i <- 0 until 8 if d - i >= 0 && d - i < 8)
      yield if (d % 2 == 1) i * 8 + d - i else (d - i) * 8 + i).toVector

  // The tables: a segment's bytes are numbered from its first table's number (0xFF), as the original does, so that a
  // second table in the same segment overwrites the first's.
  val cfg_idx = UInt(8) <> VAR.REG init 255
  if (cfg_valid_i)
    if (cfg_last_i) cfg_idx.din := 255
    else cfg_idx.din := cfg_idx + 1
  @timing.related(this, includeReset = false) @hw.annotation.flattenMode.transparent
  val noReset = new RTDomain {}
  val tables = new noReset.RTRegion:
    val dqt       = Bits(8) X 256 <> VAR.REG
    val cfg_table = Bits(2)       <> VAR.REG
    if (cfg_valid_i && cfg_idx == 255) cfg_table.din := cfg_data_i(1, 0)
    if (cfg_valid_i && cfg_idx != 255) dqt((cfg_table, cfg_idx.bits(5, 0)).toBits.uint).din := cfg_data_i

  // Stage 1: the coefficient, and its table's entry (by its block's kind: Y, Cb or Cr; end-of-image blocks use table
  // 0) read from the RAM. Stage 2: the dequantized coefficient at its position.
  val kind = inport_id_i.kind
  val table_sel: Bits[2] <> VAL =
    if (kind == BlockKind.Y) img_dqt_table_y_i
    else if (kind == BlockKind.Cb) img_dqt_table_cb_i
    else if (kind == BlockKind.Cr) img_dqt_table_cr_i
    else b"00"
  val valid1 = Bit     <> VAR.REG init 0
  val eob    = Bits(2) <> VAR.REG init all(0) // Per stage.
  valid1.din          := inport_valid_i && !img_start_i
  outport_valid_o.din := valid1 && !img_start_i
  eob.din             := (eob(0), inport_eob_i).toBits
  val stages = new noReset.RTRegion:
    val data1  = UInt(16) <> VAR.REG
    val idx1   = UInt(6)  <> VAR.REG
    val id1    = BlockId  <> VAR.REG
    val entry1 = UInt(8)  <> VAR.REG
    if (inport_valid_i)
      data1.din  := inport_data_i
      idx1.din   := inport_idx_i
      id1.din    := inport_id_i
      entry1.din := tables.dqt((table_sel, inport_idx_i.bits).toBits.uint).uint
    if (valid1)
      outport_data_o.din := data1 * entry1.resize(16)
      outport_idx_o.din  := ZIGZAG(idx1)
      outport_id_o.din   := id1
  outport_eob_o      := eob(1)
  inport_blk_space_o := outport_accept_i && eob == all(0)
end JpegDqt
// END-CORE
// END-COMPONENT

// core_jpeg's jpeg_core (../SPEC.md) in SpinalHDL: the whole baseline JPEG decoder, JPEG file bytes in and RGB pixels
// with their coordinates out, as a pipeline of the original's stages:
//
//   input      JpegInput: markers and segments: DQT bodies to dqt, the frame header's fields, scan bytes
//   bitBuffer  the scan's next 32 bits, from any bit position
//   decoder    Huffman decoding of each block's coefficients (the standard tables, HuffmanTable's, built at
//              elaboration from T.81 Annex K), and each block's id (its kind and position)
//   dqt        dequantization, and zig-zag order to row-major
//   idct       JpegIdct2d: the 2-D IDCT
//   output     JpegOutput: YCbCr to RGB (4:2:0 chroma upsampled) and the pixel output
//
// Flow control: the bit buffer holds back scan bytes when full; a block's decoding starts only when the IDCT can
// take it; the output stage holds back IDCT blocks when its buffers are full. The reused stages are this language's
// jpeg-input, jpeg-idct2d and jpeg-output Components, each in its own package (JpegInput.scala, JpegIdct2d.scala and
// JpegOutput.scala say what changed: only markers and packages), instantiated and connected port by port (stitching).
// The new stages, which only the decoder uses, are Areas of JpegCore, as the SystemVerilog reference's modules
// (../systemverilog/) but without interfaces: each reads the earlier stages' signals by name, and drives the few
// that flow back (the bits consumed, the dequantizer's space for a block). Reset (and an image start) clears only
// control state. The original's writable Huffman tables (SUPPORT_WRITABLE_DHT) aren't implemented: the host uses the
// standard ones, and DHT segments are accepted and ignored, as there. Ports are the component's own vals, and the
// clock domain's wires are renamed clk_i and rst_i (synchronous, by SpinalConfig), as in jpeg-input.
//> using scala 2.13.16
//> using dep com.github.spinalhdl::spinalhdl-core:1.15.1
//> using dep com.github.spinalhdl::spinalhdl-lib:1.15.1
//> using plugin com.github.spinalhdl::spinalhdl-idsl-plugin:1.15.1

// BEGIN-COMPONENT
package jpeg

import spinal.core._
import spinal.lib._
import jpeg.input.JpegInput
import jpeg.idct.JpegIdct2d
import jpeg.output.{BlockId, JpegOutput, Kind, Mode}

// BEGIN-CORE
// A Huffman table (T.81 Annex C), its codes built at elaboration from BITS, the number of codes of each length 1-16,
// and HUFFVAL, the symbols in code order: the symbols take consecutive codes of each length in turn, and each
// length's first code is the previous length's next one, doubled. HUFFVAL lists its symbols, then implies every other
// run/size symbol (a run of zeros (7 downto 4) and a coefficient's size 1-10), in increasing order.
case class HuffmanTable(bits: Seq[Int], huffval: String) {
  val listed = huffval.split('_').toSeq.map(Integer.parseInt(_, 16))
  val symbols = listed ++ (0 until 256).filter(s => s % 16 >= 1 && s % 16 <= 10 && !listed.contains(s))
  val firsts = bits.scanLeft(0)((code, n) => (code + n) << 1)
  val codes = for ((n, i) <- bits.zipWithIndex; code <- firsts(i) until firsts(i) + n) yield (i + 1, code)

  // The next 16 bits' code's length (0 if none matches) and symbol: the codes are prefix-free, so at most one matches.
  def apply(next: Bits): (UInt, Bits) = {
    val width = U(0, 5 bits)
    val symbol = B(0, 8 bits)
    for (((len, code), s) <- codes.zip(symbols)) when(next(15 downto 16 - len).asUInt === code) {
      width := len
      symbol := s
    }
    (width, symbol)
  }
}
// The standard tables (T.81 K.3-K.6), by {chrominance, AC}. The AC tables' 16-bit codes' symbols are implied.
object HuffmanTable {
  val standard = Seq(
    HuffmanTable(Seq(0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0), "00_01_02_03_04_05_06_07_08_09_0A_0B"),
    HuffmanTable(Seq(0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125),
      "01_02_03_00_04_11_05_12_21_31_41_06_13_51_61_07_22_71_14_32_81_91_A1_08_23_42_B1_C1_15_52_D1_F0_24_33_62_72_82"),
    HuffmanTable(Seq(0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0), "00_01_02_03_04_05_06_07_08_09_0A_0B"),
    HuffmanTable(Seq(0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119),
      "00_01_02_03_11_04_05_21_31_06_12_41_51_07_61_71_13_22_32_81_08_14_42_91_A1_B1_C1_09_23_33_52_F0_15_62_72_D1_0A" +
        "_16_24_34_E1_25_F1"))
}

object DecoderState extends SpinalEnum { val IDLE, FETCH, LOOKUP, OUTPUT, END_BLOCK, END_IMAGE = newElement() }

case class Coefficient() extends Bundle {
  val data = UInt(16 bits)
  val idx = UInt(6 bits) // Its position in the block: zig-zag order, then (dequantized) row-major.
  val id = BlockId()     // Its block's.
}
// END-CORE

case class JpegCore() extends Component {
  setDefinitionName("jpeg_core")
  ClockDomain.current.renamePulledWires(clock = "clk_i", reset = "rst_i")
  val inport_valid_i, inport_last_i, outport_accept_i = in(Bool()) // JPEG file bytes, four per word (AXI-Stream).
  val inport_data_i = in(Bits(32 bits))
  val inport_strb_i = in(Bits(4 bits))
  val inport_accept_o, outport_valid_o, idle_o = out(Bool())       // A pixel.
  val outport_width_o, outport_height_o, outport_pixel_x_o, outport_pixel_y_o = out(UInt(16 bits))
  val outport_pixel_r_o, outport_pixel_g_o, outport_pixel_b_o = out(UInt(8 bits))

  // BEGIN-CORE
  // BEGIN-STITCH
  val input = JpegInput()
  input.inport_valid_i := inport_valid_i
  input.inport_data_i := inport_data_i
  input.inport_strb_i := inport_strb_i
  input.inport_last_i := inport_last_i
  input.dqt_cfg_accept_i := True
  input.dht_cfg_accept_i := True
  inport_accept_o := input.inport_accept_o
  val imgStart = input.img_start_o
  val imgEnd = input.img_end_o
  val mode = input.img_mode_o.as(Mode())
  val idct = JpegIdct2d()
  val output = JpegOutput()
  // END-STITCH

  // The bit buffer: the scan's bytes into eight byte registers, and its next 32 bits out, from any bit position (the
  // decoder consumes a code and its coefficient's bits, up to 31, at once). Valid with at least 32 bits buffered, or
  // any after the scan's end. An image start empties it.
  val bitBuffer = new ResetArea(imgStart, cumulative = true) {
    val ram = Vec.fill(8)(Reg(Bits(8 bits)))
    val wrPtr, rdPtr = Reg(UInt(6 bits)) init 0 // In bits: byte (5 downto 3), bit (2 downto 0).
    val count = Reg(UInt(7 bits)) init 0        // Bits buffered.
    val drain = Reg(Bool()) init False          // The scan has ended.
    val popBits = UInt(6 bits)                  // Bits consumed (by the decoder; when valid).
    val valid = count >= 32 || drain && count =/= 0
    input.data_accept_i := count <= 56
    val push = input.data_valid_o && input.data_accept_i
    val pop = valid && popBits =/= 0
    when(push) {
      when(!ClockDomain.current.isResetActive) { ram(wrPtr(5 downto 3)) := input.data_data_o } // (As the original.)
      wrPtr := wrPtr + 8
    }
    when(pop) { rdPtr := rdPtr + popBits }
    when(push || pop) { count := count + (push ? U(8, 7 bits) | U(0)) - (pop ? popBits.resize(7) | U(0)) }
    when(input.data_last_o) { drain := True }

    // The five bytes from the read pointer's, shifted to its bit.
    val window = (0 until 5).map(k => ram(rdPtr(5 downto 3) + k)).reduce(_ ## _)
    val data = (window << rdPtr(2 downto 0))(39 downto 8)
  }

  // Huffman decoding of the scan, block by block, from the bit buffer. A block starts when the dequantizer has space
  // for it; then for each code: fetch (the bit buffer's next 32 bits), look the code up in its table (a cycle), and
  // output its coefficient, popping the code and the coefficient's bits. The first code is the DC difference from the
  // component's previous DC; the rest are AC coefficients after runs of zeros, to the end of the block. After the
  // image's last block, end-of-image blocks follow, until the image ends.
  val decoder = new Area {
    import DecoderState._
    val state = Reg(DecoderState()) init IDLE
    val first = Reg(Bool()) init True       // The block's first code (the DC's) is next.
    val coeffIdx = Reg(UInt(7 bits)) init 0 // The next coefficient's (64 at the block's end; at most 79).
    val blkSpace = Bool()                   // The dequantizer can take a block.
    val start = Bool()                      // A block starts.

    // Each block's kind (Y, Cb, Cr) and position, in the scan's order of blocks within MCUs (monochrome: Y; 4:4:4:
    // Y Cb Cr; 4:2:0: four Y blocks, a 2x2 square, then Cb and Cr), and the end of the image: the block after the last
    // row's last MCU, for which it gives an end-of-image (EOI) block. An image start resets it.
    val ids = new ResetArea(imgStart, cumulative = true) {
      val kind = Reg(Kind()) init Kind.Y
      val mcuIdx = Reg(UInt(3 bits)) init 0 // In 4:2:0, the block's index in the MCU (0-3: Y, 4: Cb, 5: Cr).
      val endOfImage = Reg(Bool()) init False
      val endOfBlock = state === END_BLOCK
      when(start && endOfImage) {
        kind := Kind.EOI
        mcuIdx := 0
      }.elsewhen(mode === Mode.MONOCHROME) {
        kind := Kind.Y
      }.elsewhen(mode === Mode.YCBCR_444 && endOfBlock) {
        kind := kind.mux(Kind.Y -> Kind.CB(), Kind.CB -> Kind.CR(), default -> Kind.Y())
      }.elsewhen(mode === Mode.YCBCR_420 && endOfBlock) {
        mcuIdx := (mcuIdx === 5) ? U(0) | mcuIdx + 1
        kind := mcuIdx.mux(3 -> Kind.CB(), 4 -> Kind.CR(), default -> Kind.Y())
      }

      // The block's position (in blocks). Monochrome and 4:4:4 step a block at a time (at the end of an MCU's last
      // block); 4:2:0 places each Y block in its MCU's 2x2 square as it starts, from yCount (the Y blocks started in
      // the MCU row, four per MCU) and mcuRow (the MCU row's top block row). The image ends at the end of the last
      // block row (in 4:2:0, as the last MCU's Cr block starts).
      val x, y, yCount, mcuRow = Reg(UInt(16 bits)) init 0
      val blocksX = ((input.img_width_o + 7) >> 3).resize(16) // Blocks across.
      val rowEnd = x + 1 === blocksX
      val mcuRowEnd = yCount + 1 === (blocksX << 1).resize(16)
      when(endOfBlock && (mode === Mode.MONOCHROME || mode === Mode.YCBCR_444 && kind === Kind.CR)) {
        x := rowEnd ? U(0) | x + 1
        when(rowEnd) { y := y + 1 }
        when(imgEnd && rowEnd) { endOfImage := True }
      }.elsewhen(start && mode === Mode.YCBCR_420 && kind === Kind.Y) {
        x := (yCount(15 downto 2) @@ mcuIdx(0)).resize(16)
        y := mcuRow + mcuIdx(1).asUInt
        when(mcuIdx < 4) {
          yCount := mcuRowEnd ? U(0) | yCount + 1
          when(mcuRowEnd) { mcuRow := mcuRow + 2 }
        }
      }.elsewhen(start && mode === Mode.YCBCR_420 && kind === Kind.CR && imgEnd && rowEnd) {
        endOfImage := True
      }
      val id = BlockId()
      id.kind := kind
      id.y := y(13 downto 0)
      id.x := x
    }
    val kind = ids.kind.asBits.asUInt

    // The lookup (registered for a cycle) in the code's table: its length, and its symbol: a run of zeros (7 downto
    // 4) and the coefficient's size in bits (3 downto 0).
    val lookupReq = state === FETCH && bitBuffer.valid
    val lookups = HuffmanTable.standard.map(_(bitBuffer.data(31 downto 16)))
    val table = ((ids.kind =/= Kind.Y) ## !first).asUInt
    val lookupValid = RegNext(lookupReq) init False
    val lookupWidth = RegNextWhen(Vec(lookups.map(_._1))(table), lookupReq)
    val lookupValue = RegNextWhen(Vec(lookups.map(_._2))(table), lookupReq)

    // The code (its length and symbol) and the 16 bits after it.
    val width = Reg(UInt(5 bits))
    val symbol = Reg(Bits(8 bits))
    val rest = Reg(UInt(16 bits))
    val size = symbol(3 downto 0).asUInt
    bitBuffer.popBits := (state === OUTPUT) ? (width.resize(6) + size) | U(0)

    // The coefficient: its size's bits, sign-extended as T.81 F.2.2.1's EXTEND does (a leading 0 is negative); a DC
    // coefficient's added to its component's previous DC (cleared at each image's start).
    val raw = rest >> (U(16, 5 bits) - size)
    val extended = (size =/= 0 && !raw(size - 1)) ? (raw - (U(1, 16 bits) << size).resize(16) + 1) | raw
    val dcPred = Vec.fill(3)(Reg(UInt(16 bits)))
    val value = extended + ((coeffIdx === 0) ? dcPred(kind) | U(0))
    val coeff, dc = Reg(UInt(16 bits))

    // The sequence: a block's codes, or after the image's last block, end-of-image blocks. The coefficient index
    // takes a step per code after the DC's, plus an AC code's run of zeros (ZRL, F0: 15 and its own step), or goes to
    // 64 at an end of block (EOB, 00).
    start := state === IDLE && blkSpace && (ids.endOfImage || bitBuffer.valid)
    switch(state) {
      is(IDLE) {
        first := True
        when(start) { when(ids.endOfImage) { state := END_IMAGE } otherwise { state := FETCH } }
      }
      is(FETCH) {
        when(bitBuffer.valid && !first) { coeffIdx := coeffIdx + 1 }
        when(coeffIdx >= 63) { state := END_BLOCK }.elsewhen(bitBuffer.valid) { state := LOOKUP }
      }
      is(LOOKUP) {
        when(lookupValid) {
          state := OUTPUT
          width := lookupWidth
          symbol := lookupValue
          rest := (bitBuffer.data.asUInt >> (U(16, 5 bits) - lookupWidth)).resize(16)
        }
      }
      is(OUTPUT) {
        state := FETCH
        first := False
        coeff := value
        when(coeffIdx === 0) { dc := value } otherwise {
          coeffIdx := (symbol === 0) ? U(64) | coeffIdx + symbol(7 downto 4).asUInt
        }
      }
      is(END_BLOCK) {
        state := IDLE
        coeffIdx := 0
        dcPred(kind) := dc
      }
      is(END_IMAGE) { when(!imgEnd) { state := IDLE } }
    }
    when(imgStart) {
      state := IDLE
      coeffIdx := 0
      dcPred.foreach(_ := 0)
    }

    // Output: the cycle after OUTPUT (an EOB code's: not valid), or each cycle of an end-of-image block.
    val push = RegNext(state === OUTPUT || state === END_IMAGE) init False
    val coeffs = Flow(Coefficient())
    coeffs.valid := push && coeffIdx < 64
    coeffs.data := coeff
    coeffs.idx := coeffIdx(5 downto 0)
    coeffs.id := ids.id
    val eob = state === END_BLOCK || state === END_IMAGE && push // The block ends.
  }

  // Dequantization: the quantization tables (DQT segments' bodies, per table its number then 64 entries, written into
  // a 4 x 64-byte Mem), and a two-stage pipeline that multiplies each coefficient by its table's entry (read in the
  // first stage) and moves it from zig-zag order to its row-major position in the block. An image start drops the
  // coefficients in flight.
  val dqt = new Area {
    // The tables: a segment's bytes are numbered from its first table's number (0xFF), as the original does, so that
    // a second table in the same segment overwrites the first's.
    val tables = Mem(UInt(8 bits), 256)
    val cfgIdx = Reg(UInt(8 bits)) init 0xFF
    val cfgTable = Reg(UInt(2 bits))
    val cfgData = input.dqt_cfg_data_o.asUInt
    when(input.dqt_cfg_valid_o) {
      cfgIdx := input.dqt_cfg_last_o ? U(0xFF) | cfgIdx + 1
      when(cfgIdx === 0xFF) { cfgTable := cfgData(1 downto 0) }
    }
    tables.write(cfgTable @@ cfgIdx(5 downto 0), cfgData, enable = input.dqt_cfg_valid_o && cfgIdx =/= 0xFF)

    // Zig-zag order (T.81 Figure 5): the k-th coefficient's row-major position is zigzag(k). The scan runs along the
    // anti-diagonals (row + column = d), down-left on odd ones and up-right on even ones.
    val zigzag = for (d <- 0 until 15; i <- 0 until 8 if d - i >= 0 && d - i < 8)
      yield U(if (d % 2 == 1) i * 8 + d - i else (d - i) * 8 + i, 6 bits)

    // Stage 1: the coefficient, and its table's entry (by its block's kind; end-of-image blocks use table 0).
    val in = decoder.coeffs
    val tableSel = in.id.kind.mux(Kind.Y -> input.img_dqt_table_y_o, Kind.CB -> input.img_dqt_table_cb_o,
      Kind.CR -> input.img_dqt_table_cr_o, Kind.EOI -> B(0, 2 bits))
    val valid1 = RegNext(in.valid && !imgStart) init False
    val coeff1 = RegNextWhen(in.payload, in.valid)
    val entry1 = tables.readSync(tableSel.asUInt @@ in.idx, enable = in.valid)
    val eob = Reg(Bits(2 bits)) init 0 // Per stage.
    eob := eob(0) ## decoder.eob
    decoder.blkSpace := idct.inport_accept_o && eob === 0

    // Stage 2: the dequantized coefficient at its position.
    val valid = RegNext(valid1 && !imgStart) init False
    val data = RegNextWhen((coeff1.data * entry1).resize(16), valid1)
    val idx = RegNextWhen(Vec(zigzag)(coeff1.idx), valid1)
    val id = RegNextWhen(coeff1.id, valid1)
  }

  // BEGIN-STITCH
  idct.img_start_i := imgStart
  idct.img_end_i := imgEnd
  idct.inport_valid_i := dqt.valid
  idct.inport_data_i := dqt.data.asSInt
  idct.inport_idx_i := dqt.idx
  idct.inport_eob_i := dqt.eob(1)
  idct.inport_id_i := dqt.id.asBits
  idct.outport_accept_i := output.inport_accept_o
  output.img_start_i := imgStart
  output.img_end_i := imgEnd
  output.img_width_i := input.img_width_o
  output.img_height_i := input.img_height_o
  output.img_mode_i := mode
  output.inport_valid_i := idct.outport_valid_o
  output.inport_data_i := idct.outport_data_o
  output.inport_idx_i := idct.outport_idx_o
  output.inport_id_i := idct.outport_id_o
  output.outport_accept_i := outport_accept_i
  outport_valid_o := output.outport_valid_o
  outport_width_o := output.outport_width_o
  outport_height_o := output.outport_height_o
  outport_pixel_x_o := output.outport_pixel_x_o
  outport_pixel_y_o := output.outport_pixel_y_o
  outport_pixel_r_o := output.outport_pixel_r_o
  outport_pixel_g_o := output.outport_pixel_g_o
  outport_pixel_b_o := output.outport_pixel_b_o
  idle_o := output.idle_o
  // END-STITCH
  // END-CORE
}
// END-COMPONENT

object Main extends App {
  // (Device.NONE: the default device marks StreamFifo's async-read Mem `ram_style = "distributed"`, for Vivado.)
  SpinalConfig(targetDirectory = args(0), genLineComments = true, device = Device.NONE,
    defaultConfigForClockDomains = ClockDomainConfig(resetKind = SYNC)).generateVerilog(JpegCore())
}

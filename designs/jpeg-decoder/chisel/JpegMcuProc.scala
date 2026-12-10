// core_jpeg's jpeg_mcu_proc and jpeg_mcu_id: Huffman decoding of the scan, block by block, from the bit buffer. A
// block starts when the dequantizer has space for it; then for each code: fetch (the bit buffer's next 32 bits), look
// the code up in its table (JpegDht, a cycle), and output its coefficient, popping the code and the coefficient's bits.
// The first code is the DC difference from the component's previous DC; the rest are AC coefficients after runs of
// zeros, to the end of the block. McuId gives each block's id; after the image's last block, end-of-image blocks
// follow.

// BEGIN-COMPONENT
import chisel3._
import chisel3.util._

// BEGIN-CORE
object McuState extends ChiselEnum { val Idle, Fetch, Lookup, Emit, EndBlock, EndImage = Value }

// BEGIN-STITCH
class Coeff extends Bundle {
  val data = UInt(16.W)
  val idx = UInt(6.W) // Its position in the block.
  val id = new BlockId
}
class CoeffPort extends Bundle {
  val coeff = Output(Valid(new Coeff))
  val eob = Output(Bool())  // The block ends (with or without a coefficient).
  val space = Input(Bool()) // A block may start.
}

class McuProc extends Module {
  val img = IO(Input(new Image))
  val in = IO(Flipped(new ScanBits))
  val lookup = IO(new LookupPort)
  val out = IO(new CoeffPort) // Coefficients in zig-zag order.
  // END-STITCH
  import McuState._
  val state = RegInit(Idle)
  val start = Wire(Bool())        // A block starts.
  val first = RegInit(true.B)     // Its first code (the DC's) is next.
  val coeffIdx = RegInit(0.U(7.W)) // The next coefficient's (64 at the block's end; at most 79).

  // BEGIN-STITCH
  val ids = withReset(reset.asBool || img.start) { Module(new McuId) }
  ids.img := img
  ids.start := start
  ids.end := state === EndBlock
  // END-STITCH
  val kind = ids.id.kind

  // The sequence: a block's codes, or after the image's last block, end-of-image blocks (until the image ends).
  start := state === Idle && out.space && (ids.endOfImage || in.valid)
  switch(state) {
    is(Idle) { when(start) { state := Mux(ids.endOfImage, EndImage, Fetch) } }
    is(Fetch) { when(coeffIdx >= 63.U) { state := EndBlock }.elsewhen(in.valid) { state := Lookup } }
    is(Lookup) { when(lookup.resp.valid) { state := Emit } }
    is(Emit) { state := Fetch }
    is(EndBlock) { state := Idle }
    is(EndImage) { when(!img.end) { state := Idle } }
  }
  when(img.start) { state := Idle }
  when(state === Idle) { first := true.B }.elsewhen(state === Emit) { first := false.B }

  // The lookup: the code's length and symbol (run of zeros (7, 4), coefficient size in bits (3, 0)), and the 16 bits
  // after the code.
  lookup.req.valid := state === Fetch && in.valid
  lookup.req.bits.table := (kind =/= BlockKind.Y) ## !first
  lookup.req.bits.input := in.data(31, 16)
  val found = state === Lookup && lookup.resp.valid
  val code = RegEnable(lookup.resp.bits, found)
  val rest = RegEnable((in.data << lookup.resp.bits.width)(31, 16), found)
  val size = code.symbol(3, 0)
  in.pop := Mux(state === Emit, code.width +& size, 0.U)

  // The coefficient: its size's bits, sign-extended as T.81 F.2.2.1's EXTEND does (a leading 0 is negative); a DC
  // coefficient's added to its component's previous DC (reset at each image's start).
  def extend(v: UInt, n: UInt) = Mux(n =/= 0.U && !v(n - 1.U), v - (1.U << n) + 1.U, v)
  val dcPred = Reg(Vec(3, UInt(16.W)))
  val value = extend(rest >> (16.U - size), size) + Mux(coeffIdx === 0.U, dcPred(kind.asUInt), 0.U)
  val coeff = RegEnable(value, state === Emit)
  val dc = RegEnable(value, state === Emit && coeffIdx === 0.U)
  when(img.start) { dcPred := VecInit.fill(3)(0.U(16.W)) }.elsewhen(state === EndBlock) { dcPred(kind.asUInt) := dc }

  // The coefficient index: a step per code after the DC's, plus an AC code's run of zeros (ZRL, F0: 15 and its own
  // step), or to 64 at an end of block (EOB, 00).
  when(img.start || state === EndBlock) { coeffIdx := 0.U }
    .elsewhen(state === Fetch && !first && in.valid) { coeffIdx := coeffIdx + 1.U }
    .elsewhen(state === Emit && coeffIdx =/= 0.U) {
      coeffIdx := Mux(code.symbol === 0.U, 64.U, coeffIdx + code.symbol(7, 4))
    }

  // Output, the cycle after Emit (an EOB code's: not valid), or each cycle of an end-of-image block.
  val push = RegNext(state === Emit || state === EndImage, false.B)
  out.coeff.valid := push && coeffIdx < 64.U
  out.coeff.bits.data := coeff
  out.coeff.bits.idx := coeffIdx(5, 0)
  out.coeff.bits.id := ids.id
  out.eob := state === EndBlock || state === EndImage && push
  // END-CORE
}

// The kind (Y, Cb, Cr) and position of each block, in the scan's order of blocks within MCUs (monochrome: Y; 4:4:4:
// Y Cb Cr; 4:2:0: four Y blocks, a 2x2 square, then Cb and Cr), and the end of the image: the block after the last
// row's last MCU, for which it reports an end-of-image (Eoi) block. Its reset is also an image start (McuProc's
// withReset).
// BEGIN-CORE
// BEGIN-STITCH
class McuId extends Module {
  val img = IO(Input(new Image))
  val start, end = IO(Input(Bool())) // Of a block.
  val id = IO(Output(new BlockId))
  val endOfImage = IO(Output(Bool()))
  // END-STITCH
  import BlockKind._
  val mono = img.mode === Mode.Monochrome
  val is444 = img.mode === Mode.YCbCr444
  val is420 = img.mode === Mode.YCbCr420

  // The block's kind, and in 4:2:0 its index in the MCU (0-3: Y, 4: Cb, 5: Cr).
  val kind = RegInit(Y)
  val mcuIdx = RegInit(0.U(3.W))
  val eoi = RegInit(false.B)
  when(start && eoi) {
    kind := Eoi
    mcuIdx := 0.U
  }.elsewhen(mono) { kind := Y }
    .elsewhen(is444 && end) { kind := MuxLookup(kind, Y)(Seq(Y -> Cb, Cb -> Cr)) }
    .elsewhen(is420 && end) {
      mcuIdx := Mux(mcuIdx === 5.U, 0.U, mcuIdx + 1.U)
      kind := Mux(mcuIdx === 3.U, Cb, Mux(mcuIdx === 4.U, Cr, Y))
    }

  // The block's position. Monochrome and 4:4:4 step a block at a time (at the end of an MCU's last block); 4:2:0
  // places each Y block in its MCU's 2x2 square as it starts, from yCount (the Y blocks started in the MCU row, four
  // per MCU) and mcuRow (the MCU row's top block row). The image ends at the end of the last block row (in 4:2:0, as
  // the last MCU's Cr block starts).
  val blockX, blockY, yCount, mcuRow = RegInit(0.U(16.W))
  val blocksX = (img.width + 7.U) >> 3 // Blocks across.
  val nextX = blockX + 1.U
  val yNext = yCount + 1.U
  val rowEnd = nextX === blocksX
  val mcuRowEnd = yNext === blocksX ## 0.U(1.W)
  when(end && (mono || is444 && kind === Cr)) {
    blockX := Mux(rowEnd, 0.U, nextX)
    when(rowEnd) { blockY := blockY + 1.U }
    when(img.end && rowEnd) { eoi := true.B }
  }.elsewhen(start && is420 && kind === Y) {
    blockX := yCount(15, 2) ## mcuIdx(0)
    blockY := mcuRow + mcuIdx(1)
    when(mcuIdx < 4.U) {
      yCount := Mux(mcuRowEnd, 0.U, yNext)
      when(mcuRowEnd) { mcuRow := mcuRow + 2.U }
    }
  }.elsewhen(start && is420 && kind === Cr && img.end && rowEnd) { eoi := true.B }

  id.kind := kind
  id.y := blockY(13, 0)
  id.x := blockX
  endOfImage := eoi
  // END-CORE
}
// END-COMPONENT

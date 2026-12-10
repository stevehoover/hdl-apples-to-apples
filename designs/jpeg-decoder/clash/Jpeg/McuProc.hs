-- core_jpeg's jpeg_mcu_proc and jpeg_mcu_id: Huffman decoding of the scan, block by block, from the bit buffer. A
-- block starts when the dequantizer has space for it; then for each code: fetch (the bit buffer's next 32 bits), look
-- the code up in its table (dht, a cycle), and output its coefficient, popping the code and the coefficient's bits.
-- The first code is the DC difference from the component's previous DC; the rest are AC coefficients after runs of
-- zeros, to the end of the block. mcuId gives each block's id; after the image's last block, end-of-image blocks
-- follow. Registers with reset (register) hold control state only.
module Jpeg.McuProc where

-- BEGIN-COMPONENT
import Clash.Prelude
import Jpeg.Dht (dht)
import Jpeg.Output (BlockId (..), Kind (..), Mode (..))
import qualified Jpeg.Output as Output

-- BEGIN-CORE
-- BEGIN-STITCH
-- A coefficient (valid), at its position in its block, and the block's end (with or without a coefficient).
data Coef = Coef {valid :: Bool, value :: Signed 16, idx :: Unsigned 6, block :: BlockId, eob :: Bool}
  deriving (Generic, NFDataX)
-- END-STITCH

data State = Idle | Fetch | Lookup | Output | EndBlock | EndImage
  deriving (Eq, Generic, NFDataX)

-- BEGIN-STITCH
mcuProc :: forall dom. HiddenClockResetEnable dom =>
  Signal dom Bool -> Signal dom Bool -> -- image start, end
  Signal dom (Unsigned 16) -> Signal dom Mode -> -- image width, mode
  Signal dom Bool -> Signal dom (BitVector 32) -> -- the bit buffer's next 32 bits (valid, bits)
  Signal dom Bool -> -- space for a block
  (Signal dom (Unsigned 6), Signal dom Coef) -- bits consumed; coefficients (zig-zag order)
mcuProc imgStart imgEnd width mode inValid bits space = (popped, Coef <$> valid <*> coef <*> idx' <*> blk <*> eob)
  where
    (blk, endOfImage) = mcuId imgStart imgEnd width mode start endBlock
    (looked, found) = dht request table (slice d31 d16 <$> bits)
    -- END-STITCH
    kind = Output.kind <$> blk
    idx' = truncateB <$> coefIdx
    endBlock = state .==. pure EndBlock

    -- The sequence: a block's codes, or after the image's last block, end-of-image blocks (until the image ends).
    start = state .==. pure Idle .&&. space .&&. (endOfImage .||. inValid)
    -- (Nothing holds: as `_ -> s`, GHC would give each alternative its own state as a constant, hiding the hold.)
    state = regMaybe Idle (mux imgStart (pure (Just Idle)) (next <$> state <*> start <*> endOfImage <*> coefIdx
      <*> inValid <*> looked <*> imgEnd))
    next s go eoi i v l e = case s of
      Idle | go -> Just (if eoi then EndImage else Fetch)
      Fetch | i >= 63 -> Just EndBlock
            | v -> Just Lookup
      Lookup | l -> Just Output
      Output -> Just Fetch
      EndBlock -> Just Idle
      EndImage | not e -> Just Idle
      _ -> Nothing
    first = register True (mux (state .==. pure Idle) (pure True) (mux (state .==. pure Output) (pure False) first))

    -- The lookup: in Fetch, once the bits are valid, in the table of the block's component and the code's kind (DC,
    -- AC).
    request = state .==. pure Fetch .&&. inValid
    table = (\k f -> bitCoerce (k /= Y, not f) :: Index 4) <$> kind <*> first

    -- Its result: the code's length and symbol (run of zeros [7:4], coefficient size in bits [3:0]), and the 16 bits
    -- after the code.
    (len, symbol, rest) = unbundle (delayEn undefined (state .==. pure Lookup .&&. looked) (code <$> found <*> bits))
    code (l, s) b = (l, s, truncateB (b `shiftR` (16 - fromEnum l)) :: BitVector 16)
    size = unpack . slice d3 d0 <$> symbol :: Signal dom (Unsigned 4)
    popped = mux (state .==. pure Output) ((\l n -> zeroExtend l + zeroExtend n) <$> len <*> size) 0

    -- The coefficient: its size's bits, sign-extended as T.81 F.2.2.1's EXTEND does (a leading 0 is negative); a DC
    -- coefficient's added to its component's previous DC (reset at each image's start).
    extend n v = if n /= 0 && not (testBit v (fromEnum n - 1)) then v - bit (fromEnum n) + 1 else v
    decoded = (\r n i k ps -> extend n (unpack (r `shiftR` (16 - fromEnum n))) + (if i == 0 then ps !! k else 0))
      <$> rest <*> size <*> coefIdx <*> component <*> dcPred
    coef = delayEn undefined (state .==. pure Output) decoded
    dc = delayEn undefined (state .==. pure Output .&&. coefIdx .==. 0) decoded
    dcPred = delay (repeat undefined :: Vec 3 (Signed 16))
      (mux imgStart (pure (repeat 0)) (mux endBlock (replace <$> component <*> dc <*> dcPred) dcPred))
    component = bitCoerce <$> kind :: Signal dom (Unsigned 2) -- (Never Eoi's, 3, when used.)

    -- The coefficient index (64 at the block's end; at most 79): a step per code after the DC's, plus an AC code's
    -- run of zeros (ZRL, F0: 15 and its own step), or to 64 at an end of block (EOB, 00).
    coefIdx = register (0 :: Unsigned 7) (mux (imgStart .||. endBlock) 0
      (step <$> state <*> first <*> inValid <*> symbol <*> coefIdx))
    step s f v sym i
      | s == Fetch && not f && v = i + 1
      | s == Output && i /= 0 = if sym == 0 then 64 else i + unpack (zeroExtend (slice d7 d4 sym))
      | otherwise = i

    -- Output, the cycle after Output (an EOB code's: not valid), or each cycle of an end-of-image block.
    push = register False (state .==. pure Output .||. state .==. pure EndImage)
    valid = push .&&. coefIdx .<. 64
    eob = endBlock .||. state .==. pure EndImage .&&. push

-- The kind (Y, Cb, Cr) and position of each block, in the scan's order of blocks within MCUs (monochrome: Y; 4:4:4:
-- Y Cb Cr; 4:2:0: four Y blocks, a 2x2 square, then Cb and Cr), and the end of the image: the block after the last
-- row's last MCU, for which it reports an end-of-image (Eoi) block.
-- BEGIN-STITCH
mcuId :: forall dom. HiddenClockResetEnable dom =>
  Signal dom Bool -> Signal dom Bool -> Signal dom (Unsigned 16) -> Signal dom Mode -> -- image start, end, width, mode
  Signal dom Bool -> Signal dom Bool -> -- a block starts, ends
  (Signal dom BlockId, Signal dom Bool) -- the block's id; the image has ended
mcuId imgStart imgEnd width mode sob eob = (BlockId <$> kind <*> (truncateB <$> blockY) <*> blockX, endOfImage)
  where
    -- END-STITCH
    -- The block's kind, and in 4:2:0 its index in the MCU (0-3: Y, 4: Cb, 5: Cr).
    kind = register Y (mux imgStart (pure Y) (nextKind <$> mode <*> sob <*> eob <*> endOfImage <*> mcuIdx <*> kind))
    nextKind m s e eoi i k
      | s && eoi = Eoi
      | m == Monochrome = Y
      | m == Ycbcr444 && e = case k of Y -> Cb; Cb -> Cr; _ -> Y
      | m == Ycbcr420 && e = case i of 3 -> Cb; 4 -> Cr; _ -> Y
      | otherwise = k
    mcuIdx = register (0 :: Unsigned 3) (mux imgStart 0 (nextIdx <$> mode <*> sob <*> eob <*> endOfImage <*> mcuIdx))
    nextIdx m s e eoi i
      | s && eoi = 0
      | m == Ycbcr420 && e = if i == 5 then 0 else i + 1
      | otherwise = i

    -- The block's position. Monochrome and 4:4:4 step a block at a time (at the end of an MCU's last block); 4:2:0
    -- places each Y block in its MCU's 2x2 square as it starts, from yCount (the Y blocks started in the MCU row, four
    -- per MCU) and mcuRow (the MCU row's top block row). The image ends at the end of the last block row (in 4:2:0,
    -- as the last MCU's Cr block starts).
    blocksX = (\w -> (w + 7) `shiftR` 3) <$> width -- Blocks across.
    rowEnd = blockX + 1 .==. blocksX
    mcuRowEnd = yCount + 1 .==. 2 * blocksX
    stepped = eob .&&. (mode .==. pure Monochrome .||. mode .==. pure Ycbcr444 .&&. kind .==. pure Cr)
    placed = sob .&&. mode .==. pure Ycbcr420 .&&. kind .==. pure Y
    counted = placed .&&. mcuIdx .<. 4
    clear x = register 0 (mux imgStart 0 x)
    blockX = clear (mux stepped (mux rowEnd 0 (blockX + 1))
      (mux placed ((\y i -> y `shiftR` 2 `shiftL` 1 + resize (i .&. 1)) <$> yCount <*> mcuIdx) blockX))
    blockY = clear (mux (stepped .&&. rowEnd) (blockY + 1)
      (mux placed ((\r i -> r + resize (i `shiftR` 1 .&. 1)) <$> mcuRow <*> mcuIdx) blockY)) :: Signal dom (Unsigned 16)
    yCount = clear (mux counted (mux mcuRowEnd 0 (yCount + 1)) yCount)
    mcuRow = clear (mux (counted .&&. mcuRowEnd) (mcuRow + 2) mcuRow)
    endOfImage = register False (mux imgStart (pure False) (mux (ends .&&. imgEnd .&&. rowEnd) (pure True) endOfImage))
    ends = stepped .||. sob .&&. mode .==. pure Ycbcr420 .&&. kind .==. pure Cr
-- END-CORE
-- END-COMPONENT

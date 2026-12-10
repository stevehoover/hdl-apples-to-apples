-- core_jpeg's jpeg_output (../../../jpeg-output/SPEC.md) in Clash: the decoder's output stage. The 2-D IDCT's samples
-- (each block's 64 in column order, with the block's id: its kind and position) are written by position into three
-- block buffers, Y, Cb and Cr (`buffer`: a blockRamU, a level count and a one-sample output stage), and each Y block's
-- id into a FIFO (`fifo`, the uart design's, flushed by an image start). Once a block is buffered in all three (4:2:0:
-- a whole MCU), its pixels are read out one per cycle in raster order (in 4:2:0, each chroma sample for a 2x2 of
-- pixels), converted to RGB and registered as the output, with their coordinates from the id. Sub-blocks are functions
-- on signals; `buffer`'s signature and their applications are the stitching (the FIFO is library code: clash-prelude
-- has no single-clock FIFO). Behavior is the original's, quirks included (noted "Original:"); registers with reset
-- (register) hold control state only. The jpeg-output design's (../../../jpeg-output/clash/JpegOutput.hs), copied as a
-- team reuses its own modules: here a sub-block of jpeg_core (../JpegCore.hs), so its module name is Jpeg.Output
-- (build.sh compiles each top-level .hs file as a design) and its module tier (the jpeg_output top entity) is gone; its
-- logic is unchanged. Its interface (the In, Pixel and Out records, jpegOutput's signature and its result's wiring) is
-- stitching here (METRICS.md "Code tiers"), as in the SystemVerilog reference. The decoder's other stages use its Mode,
-- Kind and BlockId.
{-# LANGUAGE RecordWildCards #-}
module Jpeg.Output where

-- BEGIN-COMPONENT
import Clash.Prelude
import Data.Maybe (isJust)

-- BEGIN-CORE
data Mode = Monochrome | Ycbcr444 | Ycbcr420 | Unsupported
  deriving (Eq, Generic, NFDataX, BitPack)

data Kind = Y | Cb | Cr | Eoi -- Eoi: the blocks after an image's last.
  deriving (Eq, Generic, NFDataX, BitPack)

data BlockId = BlockId {kind :: Kind, blockY :: Unsigned 14, blockX :: Unsigned 16} -- Position, in blocks.
  deriving (Generic, NFDataX, BitPack)

type Sample = Signed 32

-- BEGIN-STITCH
data In = In
  { imgStart :: "img_start_i" ::: Bool
  , imgEnd :: "img_end_i" ::: Bool -- (Unused, as in the original.)
  , imgWidth :: "img_width_i" ::: BitVector 16
  , imgHeight :: "img_height_i" ::: BitVector 16
  , imgMode :: "img_mode_i" ::: Mode
  , inValid :: "inport_valid_i" ::: Bool
  , inData :: "inport_data_i" ::: Sample
  , inIdx :: "inport_idx_i" ::: Unsigned 6 -- Its position in the block, row-major.
  , inId :: "inport_id_i" ::: BlockId -- (One port: its fields have no port names.)
  , outAccept :: "outport_accept_i" ::: Bool
  }

data Pixel = Pixel
  { pixelX :: "outport_pixel_x_o" ::: BitVector 16
  , pixelY :: "outport_pixel_y_o" ::: BitVector 16
  , red :: "outport_pixel_r_o" ::: BitVector 8
  , green :: "outport_pixel_g_o" ::: BitVector 8
  , blue :: "outport_pixel_b_o" ::: BitVector 8
  }
  deriving (Generic, NFDataX)

data Out = Out
  { inAccept :: "inport_accept_o" ::: Bool
  , outValid :: "outport_valid_o" ::: Bool
  , outWidth :: "outport_width_o" ::: BitVector 16
  , outHeight :: "outport_height_o" ::: BitVector 16
  , pixel :: Pixel
  , idle :: "idle_o" ::: Bool
  }
-- END-STITCH

-- A counter, cleared by a flush, of the cycles in which it's enabled.
counter :: (HiddenClockResetEnable dom, KnownNat n) => Signal dom Bool -> Signal dom Bool -> Signal dom (Unsigned n)
counter flush en = n
  where n = register 0 (mux flush 0 (mux en (n + 1) n))

-- A block buffer: a RAM of 2^b 64-sample blocks, each sample written at its position in the block that the write
-- count has reached, and read out in order (raster order; for 4:2:0 chroma, an MCU's pixels in turn) through an
-- output stage: the RAM's registered read and a skid register, which keeps a sample offered but not taken. Its
-- outputs: the next sample (or, if there's none, the RAM's last read) and its level, the samples written and not
-- yet popped (4:2:0 chroma: pixels, four per sample).
-- BEGIN-STITCH
buffer :: forall b dom. (HiddenClockResetEnable dom, KnownNat b) =>
  SNat b -> Bool -> -- 2^b blocks; chroma
  Signal dom Bool -> -- flush (an image start)
  Signal dom Bool -> -- upsample: 4:2:0 chroma read order (and levels in pixels)
  Signal dom (Maybe (Unsigned 6, Sample)) -> -- push: a sample, at its position in its block
  Signal dom Bool -> -- pop
  (Signal dom Sample, Signal dom (Unsigned 32))
buffer SNat chroma flush upsample push pop = (dat, level)
  where
    -- END-STITCH
    -- The level: 32 bits, as the original's, since after an image's last pixel a 4:2:0 chroma level grows unbounded.
    pushed = isJust <$> push
    taken = pop .&&. valid
    level = register 0 (mux flush 0 (count <$> pushed <*> upsample <*> taken <*> level))
    count p up t n
      | p || t = n + (if p then (if up then 4 else 1) else 0) - (if t then 1 else 0)
      | otherwise = n

    -- A read is taken (the address advances) when there's a sample to read and the output stage is free or being
    -- popped. (Original: a chroma buffer reads while its level counts more than one sample, including the one in
    -- its output stage; the Y buffer while its write count is ahead of its reads.)
    readable = if chroma then level .>. 1 else wrPtr ./=. rdPtr
    advance = readable .&&. (not <$> valid .||. pop)
    wrPtr = counter flush pushed :: Signal dom (Unsigned (b + 6))
    rdPtr = counter flush advance

    -- 4:2:0 chroma: pixel p of an MCU (in Y block p[7:6], row p[5:3], column p[2:0]) reads row {p[7], p[5:4]} and
    -- column {p[6], p[2:1]} of the chroma block in slot `mcu`, which advances every 256 pixels. upAddr holds the
    -- next read's position. (Original: a flush doesn't clear it, so an image's first read can use the last's.)
    chromaPos p = unpack (slice d7 d7 p ++# slice d5 d4 p ++# slice d6 d6 p ++# slice d2 d1 p) :: Unsigned 6
    pix = counter flush advance :: Signal dom (Unsigned 8) -- (For chroma, rdPtr itself: Clash shares the register.)
    mcu = counter flush (advance .&&. pix .==. 255)
    upAddr = register 0 (mux advance (chromaPos . (+ 1) <$> pix) upAddr)

    -- The RAM: written whenever a sample comes (a flush doesn't stop it), and read every cycle, registered.
    -- (Original: the read isn't held, and a pop with no sample shows it.)
    at :: Unsigned b -> Unsigned 6 -> Unsigned (b + 6)
    at = curry bitCoerce
    block p = fst (bitCoerce p :: (Unsigned b, Unsigned 6))
    rdAddr = mux upsample (at <$> mcu <*> upAddr) rdPtr
    rdData = blockRamU NoClearOnReset (SNat @(2 ^ b * 64)) rdAddr (write <$> wrPtr <*> push)
    write w = fmap (\(i, d) -> (at (block w) i, d))

    -- The output stage: the sample read (if a read was taken), or the skid register's, which takes a read sample
    -- that isn't popped and holds it until it is.
    rdValid = register False (mux flush (pure False) advance)
    skid = register False (mux flush (pure False) (valid .&&. not <$> pop))
    valid = rdValid .||. skid
    skidData = delayEn undefined (rdValid .&&. not <$> skid .&&. not <$> pop) rdData
    dat = mux skid skidData rdData

-- A FIFO of 2^n entries (the uart design's, adapted), emptied by a flush: (whether it holds an entry, the oldest entry
-- or, if it's empty, whatever its storage holds at the read pointer), given an entry to write (dropped when full)
-- and whether to remove the oldest.
-- BEGIN-LIBRARY
fifo :: forall n dom a. (HiddenClockResetEnable dom, KnownNat n, NFDataX a) =>
  SNat n -> Signal dom Bool -> Signal dom (Maybe a) -> Signal dom Bool -> (Signal dom Bool, Signal dom a)
fifo SNat flush entry pop = (valid, oldest)
  where
    oldest = asyncRam (SNat @(2 ^ n)) rd (mux push (fmap . (,) <$> wr <*> entry) (pure Nothing))
    push = isJust <$> entry .&&. count ./=. natToNum @(2 ^ n) .&&. not <$> flush
    popped = pop .&&. valid
    wr = counter flush push :: Signal dom (Unsigned n)
    rd = counter flush popped
    valid = count ./=. 0
    count = register (0 :: Unsigned (n + 1)) (mux flush 0 (step <$> push <*> popped <*> count))
    step p q c
      | p /= q = if p then c + 1 else c - 1
      | otherwise = c
-- END-LIBRARY

-- BEGIN-STITCH
jpegOutput :: forall dom. HiddenClockResetEnable dom => Signal dom In -> Signal dom Out
jpegOutput input = Out <$> accept <*> valid <*> (imgWidth <$> input) <*> (imgHeight <$> input) <*> pixel <*> idle
  where
    -- END-STITCH
    start = imgStart <$> input
    mode = imgMode <$> input
    upsample = (== Ycbcr420) <$> mode

    -- Samples go to their kind's buffer, end-of-image blocks' to all three; each Y block's id, with its first sample,
    -- to the FIFO.
    samples k In{..}
      | inValid && kind inId `elem` (k :> Eoi :> Nil) = Just (inIdx, inData)
      | otherwise = Nothing
    ys = samples Y <$> input
    newId = mux ((== Just 0) . fmap fst <$> ys) (Just . inId <$> input) (pure Nothing)

    -- BEGIN-STITCH
    (yData, yLevel) = buffer d3 False start (pure False) ys pop
    (cbData, cbLevel) = buffer d2 True start upsample (samples Cb <$> input) pop
    (crData, crLevel) = buffer d2 True start upsample (samples Cr <$> input) pop
    (idValid, blk) = fifo d3 start newId popId -- The oldest Y block's id: the one being output.
    -- END-STITCH

    -- Blocks are taken while there's room for two more Y blocks and a chroma block's worth of 4:2:0 pixels, and
    -- always once idle. (Original: the Cr level stands for both chroma buffers'.)
    accept = yLevel .<=. 384 .&&. crLevel .<=. 128 .||. idle

    -- Read-out: a block's 64 pixels (pix), one per cycle that the output register is free, from when it's buffered
    -- (4:2:0: its whole MCU, for the first of the MCU's four Y blocks, counted by quad). (Original: an unsupported
    -- mode waits as 4:2:0 does.)
    pop = active .&&. (not <$> valid .||. outAccept <$> input)
    popId = pop .&&. pix .==. 63
    pix = counter start pop :: Signal dom (Unsigned 6)
    quad = counter start (popId .&&. upsample) :: Signal dom (Unsigned 2)
    active = register False (mux start (pure False) (mux active (not <$> popId) buffered))
    buffered = ready <$> mode <*> quad <*> yLevel <*> cbLevel <*> crLevel
    ready m q y cb cr = case m of
      Monochrome -> y >= 64
      Ycbcr444 -> y >= 64 && cb >= 64 && cr >= 64
      _ -> q /= 0 || y >= 256 && cb >= 256 && cr >= 256

    -- Color conversion (JFIF YCbCr to RGB, coefficients in 1/4096ths; samples are centered on 0), saturated.
    rgb m y cb cr
      | m == Monochrome = (luma, luma, luma)
      | otherwise = (luma + scale cr 5743, luma - scale cb 1410 - scale cr 2925, luma + scale cb 7258)
      where
        luma = 128 + y
        scale c k = (c * k) `shiftR` 12 -- (32-bit products, as the original's.)
    saturate v = if v < 0 then 0 else if v > 255 then 255 else truncateB (pack v) :: BitVector 8

    -- The output pixel, registered as it's popped (at its block's position x 8, plus its column and row), valid
    -- unless it's an end-of-image block's.
    valid = register False (mux (not <$> valid .||. outAccept <$> input) (active .&&. (/= Eoi) . kind <$> blk) valid)
    pixel = delayEn undefined pop (out <$> blk <*> pix <*> (rgb <$> mode <*> yData <*> cbData <*> crData))
    out BlockId{..} p (r, g, b) = Pixel (pack (truncateB blockX :: Unsigned 13) ++# slice d2 d0 p)
      (pack (truncateB blockY :: Unsigned 13) ++# slice d5 d3 p) (saturate r) (saturate g) (saturate b)

    -- Idle from reset, and from when an end-of-image block is the oldest, until the next image.
    idle = register True (mux start (pure False) (mux (idValid .&&. (== Eoi) . kind <$> blk) (pure True) idle))
-- END-CORE
-- END-COMPONENT

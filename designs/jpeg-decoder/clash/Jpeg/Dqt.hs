-- core_jpeg's jpeg_dqt: the quantization tables (DQT segments' bodies, written into a 4 x 64-byte RAM) and a
-- two-stage pipeline that dequantizes each coefficient (times its table's entry, read from the RAM in the first stage)
-- and moves it from zig-zag order to its row-major position in the block. The RAM is an asyncRam read into a register
-- enabled by an incoming coefficient (a blockRam's hidden enable would gate its writes too).
{-# LANGUAGE RecordWildCards #-}
module Jpeg.Dqt where

-- BEGIN-COMPONENT
import Clash.Prelude
import qualified Jpeg.Input as Input
import Jpeg.McuProc (Coef (..))
import Jpeg.Output (BlockId (..), Kind (..))

-- BEGIN-CORE
-- Zig-zag order (T.81 Figure 5): the k-th coefficient's row-major position is zigzag !! k. The scan runs along the
-- anti-diagonals (row + column = d), down-left on odd ones and up-right on even ones.
zigzag :: Vec 64 (Unsigned 6)
zigzag = $(listToVecTH [fromIntegral (if odd d then i * 8 + d - i else (d - i) * 8 + i) :: Unsigned 6
  | d <- [0 .. 14 :: Int], i <- [0 .. 7], d - i >= 0, d - i <= 7])

-- BEGIN-STITCH
dqt :: HiddenClockResetEnable dom =>
  Signal dom Bool -> -- image start: drops the coefficients in flight
  Signal dom (Vec 3 (BitVector 2)) -> -- the components' (Y, Cb, Cr) tables
  Signal dom Input.Stream -> -- a DQT segment's body: per table, its number then 64 entries
  Signal dom Coef -> -- coefficients (zig-zag order)
  Signal dom Bool -> -- the IDCT can take a block
  (Signal dom Bool, Signal dom Coef) -- a block may start (the IDCT can take it and no block end is in flight); results
-- END-STITCH
dqt start tables cfg input accept = (space, Coef <$> valid2 <*> value2 <*> idx2 <*> id2 <*> eob2)
  where
    space = accept .&&. not . or <$> eobs
    -- The tables: a segment's bytes are numbered from its first table's number (FF), as the original does, so that a
    -- second table in the same segment overwrites the first's.
    cfgValid = Input.valid <$> cfg
    cfgIdx = register (0xFF :: Unsigned 8) (mux cfgValid (mux (Input.isLast <$> cfg) 0xFF (cfgIdx + 1)) cfgIdx)
    cfgTable = delayEn undefined (cfgValid .&&. cfgIdx .==. 0xFF) (slice d1 d0 . Input.payload <$> cfg)
    store v i t b = if v && i /= 0xFF then Just (unpack (t ++# slice d5 d0 i) :: Unsigned 8, b) else Nothing
    entries = asyncRam d256 (entry <$> tables <*> input) (store <$> cfgValid <*> cfgIdx <*> cfgTable
      <*> (Input.payload <$> cfg))

    -- Stage 1: the coefficient, and its table's entry (by its block's kind; end-of-image blocks use table 0).
    entry ts Coef{..} = unpack (table ++# pack idx) :: Unsigned 8
      where table = case kind block of Y -> ts !! 0; Cb -> ts !! 1; Cr -> ts !! 2; Eoi -> 0
    inValid = valid <$> input
    valid1 = register False (inValid .&&. not <$> start)
    (value1, idx1, id1) = unbundle (delayEn undefined inValid ((\Coef{..} -> (value, idx, block)) <$> input))
    entry1 = delayEn undefined inValid entries
    eobs = register (repeat False :: Vec 2 Bool) ((+>>) . eob <$> input <*> eobs) -- Per stage.

    -- Stage 2: the dequantized coefficient at its position.
    valid2 = register False (valid1 .&&. not <$> start)
    (value2, idx2, id2) = unbundle (delayEn undefined valid1 (dequantize <$> value1 <*> entry1 <*> idx1 <*> id1))
    dequantize v e i b = (v * bitCoerce (zeroExtend e :: BitVector 16), zigzag !! i, b)
    eob2 = last <$> eobs
-- END-CORE
-- END-COMPONENT

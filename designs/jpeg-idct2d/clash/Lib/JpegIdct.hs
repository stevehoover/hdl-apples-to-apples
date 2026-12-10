-- core_jpeg's 1-D IDCT, idct: the jpeg-idct design's (../../../jpeg-idct/clash/JpegIdct.hs, whose header describes
-- it), copied as a team reuses its own modules: here a sub-block of jpeg_idct (../JpegIdct2d.hs), which uses it for
-- rows and for columns, so its module tier (the jpeg_idct_x and jpeg_idct_y top entities) isn't needed. It's in a
-- subdirectory (module Lib.JpegIdct) because the toolchain's build.sh compiles each top-level .hs file as a design,
-- and Clash rejects one without a top entity. The code-tier markers differ: its interface (the In and Out records and
-- idct's signature) is stitching here (METRICS.md "Code tiers"). And `finish` decides each result per entry: the
-- original's `update which`, applied in two guards, Clash merges into one `imap` shared by both, so a result's
-- register is enabled in both guards' cycles and reloads its own value in the other's; its sign-extension bits then
-- aren't copies of one net, which Yosys merges in SystemVerilog's (and here in the transpose buffer's memory, behind
-- them: 1,408 flops, 15% of the area).
{-# LANGUAGE RecordWildCards #-}
module Lib.JpegIdct where

-- BEGIN-COMPONENT
import Clash.Prelude
import Data.Maybe (fromMaybe)

-- BEGIN-CORE
-- BEGIN-STITCH
-- A row's coefficients, four per cycle, by index (0-7).
data In w = In
  { imgStart :: "img_start_i" ::: Bool
  , imgEnd :: "img_end_i" ::: Bool
  , valid :: "inport_valid_i" ::: Bool
  , data0 :: "inport_data0_i" ::: Signed w
  , data1 :: "inport_data1_i" ::: Signed w
  , data2 :: "inport_data2_i" ::: Signed w
  , data3 :: "inport_data3_i" ::: Signed w
  , idx :: "inport_idx_i" ::: Index 8
  }

-- The row's results, one per cycle, numbered by a running index.
data Out = Out
  { outValid :: "outport_valid_o" ::: Bool
  , outData :: "outport_data_o" ::: Signed 32
  , outIdx :: "outport_idx_o" ::: Unsigned 6
  }
-- END-STITCH

type Value = Signed 32

-- cos(k pi/16) x 4096
type Cosine = Signed 13
cosine :: Vec 8 Cosine
cosine = $(listToVecTH [round (4096 * cos (k * pi / 16)) :: Signed 13 | k <- [0 .. 7 :: Double]])

-- The even part's sum or difference (i0) and the five multipliers' operands (a value and a cosine), as the input
-- index selects; Nothing holds.
front :: KnownNat w => In w -> (Value, Vec 5 (Value, Cosine)) -> (Value, Vec 5 (Value, Cosine))
front In{..} (i0, ops) = (fromMaybe i0 i0', zipWith fromMaybe ops ops')
  where
    (i0', ops') = case idx of
      0 -> (Just (a + c), op b 2 :> op d 6 :> repeat Nothing)
      1 -> (Nothing, op a 1 :> op d 7 :> op c 5 :> op b 3 :> op i0 4 :> Nil)
      2 -> (Just (a - c), repeat Nothing)
      5 -> (Nothing, op b 6 :> op d 2 :> Nothing :> Nothing :> op i0 4 :> Nil)
      k | k < 5 -> (Nothing, op a 7 :> op d 1 :> op c 3 :> op b 5 :> Nothing :> Nil) -- 3, 4
      _ -> (Nothing, repeat Nothing)
    (a, b, c, d) = (resize data0, resize data1, resize data2, resize data3)
    op x k = Just (x, cosine !! (k :: Index 8))

-- The butterflies, on the products of the input index three cycles earlier.
data Butterfly = Butterfly {t0, t1, t2, t3, t4, t5, t6, t7, s5, s6, s7, t65, t56 :: Value}
  deriving (Generic, NFDataX)

butterfly :: Index 8 -> Vec 5 Value -> Butterfly -> Butterfly
butterfly k (m0 :> m1 :> m2 :> m3 :> m4 :> Nil) b@Butterfly{..} = case k of
  0 -> b{t3 = m0 + m1} -- s3
  1 -> b{s7 = m0 + m1, s6 = m2 + m3, t0 = m4} -- s0
  2 -> b{t0 = t0 + t3, t3 = t0 - t3, t7 = s6 + s7}
  3 -> b{t4 = m0 - m1 + (m2 - m3)}
  4 -> b{t0 = m0 - m1, s5 = m2 - m3} -- s4
  5 -> b{t3 = m0 - m1, t4 = m4, t5 = t0 - s5, t6 = s7 - s6} -- s2, s1
  6 -> b{t1 = t4 + t3, t2 = t4 - t3, t65 = t6 - t5, t56 = t5 + t6}
  _ -> b{s5 = t65 * 181 `quot` 256, s6 = t56 * 181 `quot` 256} -- x 1/sqrt 2

-- The row's eight results, sums and differences of the butterflies' outputs (result 7 held until the previous
-- row's has been sent).
finish :: Int -> (Bool, Index 8) -> Butterfly -> (Vec 8 Value, Value) -> (Vec 8 Value, Value)
finish shift (v, k) Butterfly{..} (rs, r7) = (imap result rs, if v && k == 3 then row !! 7 else r7)
  where
    (xs, ys) = (t0 :> t1 :> t2 :> t3 :> Nil, t7 :> s6 :> s5 :> t4 :> Nil)
    row = map (`shiftR` shift) (zipWith (+) xs ys ++ reverse (zipWith (-) xs ys))
    result i r
      | v && k == 3 && i `elem` (0 :> 3 :> 4 :> Nil) = row !! i
      | v && k == 6 && i == 7 = r7
      | v && k == 7 && i `elem` (1 :> 2 :> 5 :> 6 :> Nil) = row !! i
      | otherwise = r

-- BEGIN-STITCH
idct :: (HiddenClockResetEnable dom, KnownNat w) =>
  Int -> (Unsigned 6 -> Unsigned 6) -> Signal dom (In w) -> Signal dom Out
idct shift outIndex input = out <$> sent <*> (fst <$> results) <*> ptr
  where
    -- END-STITCH
    -- Registers: datapath ones (delay) without reset, the sequencing (valids, pending, ptr) with.
    i0Ops = delay undefined (front <$> input <*> i0Ops)
    products = delay undefined (map (\(x, c) -> truncateB (x `mul` c)) . snd <$> i0Ops)
    muls = delay undefined products
    stages = zip <$> valids <*> idxs
    valids = register (replicate d4 False) ((+>>) . valid <$> input <*> valids)
    idxs = delay (replicate d4 undefined) ((+>>) . idx <$> input <*> idxs)
    bf = delay undefined (butterfly . snd . (!! 2) <$> stages <*> muls <*> bf)
    results = delay undefined (finish shift . last <$> stages <*> bf <*> results)
    start = imgStart <$> input
    pending = register (replicate d7 False) $
      mux start (pure (repeat False)) ((+>>) . fst . last <$> stages <*> pending)
    sent = last <$> pending
    ptr = register 0 (mux start 0 (mux sent (ptr + 1) ptr))
    out v rs p = Out v (rs !! (truncateB p :: Unsigned 3)) (outIndex p)
    -- END-CORE
-- END-COMPONENT

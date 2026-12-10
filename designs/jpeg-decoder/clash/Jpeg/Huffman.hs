-- A Huffman table's codes (T.81 Annex C), built at compile time for Dht.hs's Template Haskell splices (GHC's stage
-- restriction keeps a splice's functions in another module): the symbols, in HUFFVAL's order, take consecutive codes
-- of each length in turn, and each length's first code is the previous length's next one, doubled.
module Jpeg.Huffman where

-- BEGIN-COMPONENT
import Clash.Prelude
import qualified Prelude as P

-- BEGIN-CORE
-- A code: its length, its value (right-aligned) and its symbol.
type Code = (Unsigned 5, BitVector 16, BitVector 8)

-- The codes, given BITS (the number of codes of each length 1-16) and the symbols listed in HUFFVAL, followed by
-- every other run/size symbol (a run of zeros, s[7:4], and a coefficient's size 1-10) in increasing order: the
-- AC tables' listings leave out their 16-bit codes' symbols, which are those.
codes :: [Int] -> [Int] -> [Code]
codes bits listed = P.zip3 lens (P.map fromIntegral values) (P.map fromIntegral symbols)
  where
    lens = P.concat (P.zipWith P.replicate bits [1 ..])
    values = P.concat [[first .. first + n - 1] | (first, n) <- P.zip (P.scanl (\code n -> (code + n) * 2) 0 bits) bits]
    symbols = listed P.++ [s | s <- [0 .. 255], s `P.mod` 16 `P.elem` [1 .. 10], s `P.notElem` listed]
-- END-CORE
-- END-COMPONENT

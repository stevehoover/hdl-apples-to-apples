-- core_jpeg's jpeg_dht in the host's configuration (SUPPORT_WRITABLE_DHT = 0): the four standard Huffman tables of
-- ITU T.81 Annex K, generated at compile time from the standard's own definitions (Huffman.hs), and a lookup
-- registered for a cycle. (The original's DHT configuration port only accepts and ignores DHT segments here, so it's
-- left out: jpeg_core accepts them itself.)
module Jpeg.Dht where

-- BEGIN-COMPONENT
import Clash.Prelude
import Jpeg.Huffman (Code, codes)

-- BEGIN-CORE
-- The tables (T.81 K.3-K.6): BITS, the number of codes of each length 1-16, and HUFFVAL, the symbols in code order.
-- In the AC tables, the symbols of the 16-bit codes are left out (Huffman.hs).
yDc, cDc :: Vec 12 Code
yDc = $(listToVecTH (codes [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0] [0x00 .. 0x0B]))
cDc = $(listToVecTH (codes [0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0] [0x00 .. 0x0B]))
yAc, cAc :: Vec 162 Code
yAc = $(listToVecTH (codes [0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125]
  [ 0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07
  , 0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xA1, 0x08, 0x23, 0x42, 0xB1, 0xC1, 0x15, 0x52, 0xD1, 0xF0
  , 0x24, 0x33, 0x62, 0x72, 0x82 ]))
cAc = $(listToVecTH (codes [0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119]
  [ 0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71
  , 0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xA1, 0xB1, 0xC1, 0x09, 0x23, 0x33, 0x52, 0xF0
  , 0x15, 0x62, 0x72, 0xD1, 0x0A, 0x16, 0x24, 0x34, 0xE1, 0x25, 0xF1 ]))

-- A lookup: the length and symbol of the code the next 16 bits start with (0s if none). The codes are prefix-free,
-- so at most one matches: their entries are ORed.
decode :: KnownNat n => Vec (n + 1) Code -> BitVector 16 -> (Unsigned 5, BitVector 8)
decode table input = unpack (fold (.|.) (map match table))
  where match (len, code, symbol) = if input `shiftR` (16 - fromEnum len) == code then pack (len, symbol) else 0

-- BEGIN-STITCH
dht :: HiddenClockResetEnable dom =>
  Signal dom Bool -> -- request
  Signal dom (Index 4) -> -- table: luminance DC, luminance AC, chrominance DC, chrominance AC
  Signal dom (BitVector 16) -> -- the next 16 bits of the scan
  (Signal dom Bool, Signal dom (Unsigned 5, BitVector 8)) -- the request's result, a cycle later: length, symbol
-- END-STITCH
dht req table input = (register False req, delayEn undefined req (lookup <$> table <*> input))
  where
    lookup t i = (decode yDc i :> decode yAc i :> decode cDc i :> decode cAc i :> Nil) !! t
-- END-CORE
-- END-COMPONENT

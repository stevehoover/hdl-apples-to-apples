-- core_jpeg's jpeg_bitbuffer: the scan's bytes into an eight-byte circular buffer, and its next 32 bits out, from any
-- bit position: the decoder consumes a Huffman code and its coefficient's bits (up to 31) at once. Output is valid
-- with at least 32 bits buffered, or any after the scan's end. The buffer is a Vec register (no reset): it's read at
-- five addresses at once, and an asyncRam has one read port.
module Jpeg.BitBuffer where

-- BEGIN-COMPONENT
import Clash.Prelude
import qualified Jpeg.Input as Input

-- BEGIN-CORE
-- BEGIN-STITCH
bitBuffer :: HiddenClockResetEnable dom =>
  Signal dom Bool -> -- image start: empties the buffer
  Signal dom Input.Stream -> -- the scan's bytes (last: the scan has ended, with no byte)
  Signal dom (Unsigned 6) -> -- bits consumed (when valid)
  (Signal dom Bool, Signal dom Bool, Signal dom (BitVector 32)) -- accepting a byte; valid; the next 32 bits (MSB first)
bitBuffer start scan popped = (accept, valid, bits)
  where
    -- END-STITCH
    -- Pointers in bits: byte [5:3], bit [2:0].
    wrPtr = register (0 :: Unsigned 6) (mux start 0 (mux push (wrPtr + 8) wrPtr))
    rdPtr = register (0 :: Unsigned 6) (mux start 0 (mux pop (rdPtr + popped) rdPtr))
    count = register (0 :: Unsigned 7) (mux start 0 (level <$> push <*> pop <*> popped <*> count))
    level u p n c
      | u || p = c + (if u then 8 else 0) - (if p then zeroExtend n else 0)
      | otherwise = c
    drain = register False (mux start (pure False) (mux (Input.isLast <$> scan) (pure True) drain)) -- The scan ended.

    push = Input.valid <$> scan .&&. accept
    pop = valid .&&. popped ./=. 0
    accept = count .<=. 56
    valid = count .>=. 32 .||. drain .&&. count ./=. 0

    -- The buffer: written a byte at a time (not while emptied, by reset or an image start, as in the original).
    flush = start .||. unsafeToActiveHigh hasReset
    ram = delay (repeat undefined :: Vec 8 Input.Byte)
      (write <$> (push .&&. not <$> flush) <*> wrPtr <*> (Input.payload <$> scan) <*> ram)
    write w p b = imap (\i r -> if w && i == bitCoerce (slot p) then b else r)
    slot p = unpack (slice d5 d3 p) :: Unsigned 3

    -- The five bytes from the read pointer's, shifted to its bit.
    bits = window <$> ram <*> rdPtr
    window bytes p = slice d39 d8 (pack (map (\k -> bytes !! (slot p + k)) (0 :> 1 :> 2 :> 3 :> 4 :> Nil))
      `shiftL` fromEnum (slice d2 d0 p))
-- END-CORE
-- END-COMPONENT

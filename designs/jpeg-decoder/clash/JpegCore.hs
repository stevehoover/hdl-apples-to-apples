-- core_jpeg's jpeg_core (../SPEC.md) in Clash: the whole baseline JPEG decoder, JPEG file bytes in and RGB pixels with
-- their coordinates out, as a pipeline of stages, each a function on signals in its own module (Jpeg/):
--
--   Input      markers and segments: DQT bodies to dqt, the frame header's fields to the stages, scan bytes
--   BitBuffer  the scan's next 32 bits, from any bit position
--   McuProc    Huffman decoding of each block's coefficients (with Dht, the standard tables generated from T.81
--              Annex K by Huffman, and mcuId, each block's kind and position)
--   Dqt        dequantization, and zig-zag order to row-major
--   Idct2d     the 2-D IDCT (block buffers and Idct, for rows and for columns)
--   Output     YCbCr to RGB (4:2:0 chroma upsampled) and the pixel output
--
-- Flow control: the bit buffer holds back scan bytes when full; a block's decoding starts only when the IDCT can take
-- it; the output stage holds back IDCT blocks when its buffers are full. Input, Idct2d and Idct, and Output are the
-- jpeg-input, jpeg-idct2d and jpeg-output designs' (each file's header says what changed: module names, the module
-- tier and code-tier markers); the entropy decoding is new. Throughout, registers with reset (register) hold control
-- state only, and the RAMs are synchronous-read, as the original's. The original's writable Huffman tables
-- (SUPPORT_WRITABLE_DHT) aren't implemented: the host uses the standard ones, and DHT segments are accepted and
-- ignored, as there. jpegCore only connects the stages: its core is stitching. Its result is jpeg_output's, with
-- jpeg_input's inport_accept_o: those are jpeg_core's outputs.
{-# LANGUAGE RecordWildCards #-}
module JpegCore where

import Clash.Annotations.TH (makeTopEntityWithName)
-- BEGIN-COMPONENT
import Clash.Prelude
import Jpeg.BitBuffer (bitBuffer)
import Jpeg.Dqt (dqt)
import qualified Jpeg.Idct as Idct
import qualified Jpeg.Idct2d as Idct2d
import qualified Jpeg.Input as Input
import Jpeg.McuProc (Coef (..), mcuProc)
import qualified Jpeg.Output as Output

data In = In
  { inValid :: "inport_valid_i" ::: Bool -- JPEG file bytes, four per word (AXI-Stream).
  , inData :: "inport_data_i" ::: BitVector 32
  , inStrb :: "inport_strb_i" ::: BitVector 4
  , inLast :: "inport_last_i" ::: Bool
  , outAccept :: "outport_accept_i" ::: Bool
  }

jpegCore :: HiddenClockResetEnable dom => Signal dom In -> Signal dom Output.Out
jpegCore input = (\o h -> o{Output.inAccept = Input.inportAccept h}) <$> out <*> hdr
  where
    -- BEGIN-CORE
    -- BEGIN-STITCH
    hdr = Input.jpegInput (toInput <$> input <*> scanAccept)
    toInput In{..} = Input.In inValid inData inStrb inLast True True
    start = Input.imgStart <$> hdr
    end = Input.imgEnd <$> hdr
    mode = unpack . Input.imgMode <$> hdr
    (scanAccept, bitsValid, bits) = bitBuffer start (Input.entropy <$> hdr) popped
    (popped, coefs) = mcuProc start end (unpack . Input.imgWidth <$> hdr) mode bitsValid bits space
    (space, dequantized) = dqt start (tables <$> hdr) (Input.dqt <$> hdr) coefs (Idct2d.accepting <$> samples)
    tables h = Input.tableY h :> Input.tableCb h :> Input.tableCr h :> Nil
    samples = Idct2d.jpegIdct2d (toIdct <$> start <*> end <*> dequantized <*> (Output.inAccept <$> out))
    toIdct s e Coef{..} = Idct2d.In s e valid value idx eob (pack block)
    out = Output.jpegOutput (toOutput <$> hdr <*> mode <*> samples <*> input)
    toOutput h m (Idct2d.Out _ (Idct.Out v d i) b) In{..} =
      Output.In (Input.imgStart h) (Input.imgEnd h) (Input.imgWidth h) (Input.imgHeight h) m v d i (unpack b) outAccept
    -- END-STITCH
    -- END-CORE
-- END-COMPONENT

createDomain vSystem{vName="Dom", vResetKind=Synchronous}

top :: "clk_i" ::: Clock Dom -> "rst_i" ::: Reset Dom -> Signal Dom In -> Signal Dom Output.Out
top clk rst = withClockResetEnable clk rst enableGen jpegCore

makeTopEntityWithName 'top "jpeg_core"

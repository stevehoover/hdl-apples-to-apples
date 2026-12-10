-- core_jpeg's jpeg_input (../../../jpeg-input/SPEC.md) in Clash: a Mealy machine over the input byte stream. The
-- jpeg-input design's (../../../jpeg-input/clash/JpegInput.hs), copied as a team reuses its own modules: here a
-- sub-block of jpeg_core (../JpegCore.hs), so its module name is Jpeg.Input (build.sh compiles each top-level .hs file
-- as a design) and its module tier (the jpeg_input top entity) is gone; its logic is unchanged. Its interface (the
-- records and jpegInput's signature) is stitching here (METRICS.md "Code tiers"), as in the SystemVerilog reference.
{-# LANGUAGE RecordWildCards #-}
module Jpeg.Input where

-- BEGIN-COMPONENT
import Clash.Prelude
import Data.Maybe (isJust)

-- BEGIN-CORE
type Byte = BitVector 8

-- BEGIN-STITCH
data In = In
  { inValid :: "inport_valid_i" ::: Bool
  , inData :: "inport_data_i" ::: BitVector 32
  , inStrb :: "inport_strb_i" ::: BitVector 4
  , inLast :: "inport_last_i" ::: Bool
  , dqtAccept :: "dqt_cfg_accept_i" ::: Bool
  , dhtAccept :: "dht_cfg_accept_i" ::: Bool
  , dataAccept :: "data_accept_i" ::: Bool
  }

-- A byte stream's outputs (the ports' names are prefixed with the stream's).
data Stream = Stream {valid :: "valid_o" ::: Bool, payload :: "data_o" ::: Byte, isLast :: "last_o" ::: Bool}

data Out = Out
  { inportAccept :: "inport_accept_o" ::: Bool
  , imgStart :: "img_start_o" ::: Bool
  , imgEnd :: "img_end_o" ::: Bool
  , imgWidth :: "img_width_o" ::: BitVector 16
  , imgHeight :: "img_height_o" ::: BitVector 16
  , imgMode :: "img_mode_o" ::: BitVector 2
  , tableY :: "img_dqt_table_y_o" ::: BitVector 2
  , tableCb :: "img_dqt_table_cb_o" ::: BitVector 2
  , tableCr :: "img_dqt_table_cr_o" ::: BitVector 2
  , dqt :: "dqt_cfg" ::: Stream
  , dht :: "dht_cfg" ::: Stream
  , entropy :: "data" ::: Stream
  }
-- END-STITCH

-- Segments with a length: tables (DQT, DHT), the frame header (SOF0), the scan header (SOS), and skipped ones.
data Segment = Dqt | Dht | Sof | Sos | Skip
  deriving (Eq, Generic, NFDataX)

data Marker = Soi | Eoi | Pad | Starts Segment | NoMarker
  deriving (Eq, Generic, NFDataX)

-- The marker ending with byte b (after an FF).
marker :: Byte -> Marker
marker b = case b of
  0xD8 -> Soi
  0xD9 -> Eoi
  0x00 -> Pad
  0xDB -> Starts Dqt
  0xC4 -> Starts Dht
  0xC0 -> Starts Sof
  0xDA -> Starts Sos
  _ | b `elem` (0xC2 :> 0xDD :> 0xFE :> Nil) || b >= 0xD0 && b <= 0xD7 || b >= 0xE0 && b <= 0xEF -> Starts Skip
    | otherwise -> NoMarker

-- LenH, LenL: the segment's length; Body: its body.
data Phase = Idle | Active | LenH | LenL | Body | Entropy
  deriving (Eq, Generic, NFDataX)

data Mode = Monochrome | Ycbcr444 | Ycbcr420 | Unsupported
  deriving (Generic, NFDataX, BitPack)

-- The frame header's fields, by their offset in SOF0's body.
data Header = Header
  {height, width :: BitVector 16, comps :: Byte, factors :: Vec 3 Byte, tables :: Vec 3 (BitVector 2), mode :: Mode}
  deriving (Generic, NFDataX)

capture :: Unsigned 6 -> Byte -> Header -> Header
capture i b h = case i of
  1 -> h{height = b ++# 0}
  2 -> h{height = slice d15 d8 (height h) ++# b}
  3 -> h{width = b ++# 0}
  4 -> h{width = slice d15 d8 (width h) ++# b}
  5 -> h{comps = b}
  7 -> h{factors = replace 0 b (factors h)}
  8 -> h{tables = replace 0 (truncateB b) (tables h)}
  10 -> h{factors = replace 1 b (factors h)}
  11 -> h{tables = replace 1 (truncateB b) (tables h)}
  13 -> h{factors = replace 2 b (factors h)}
  14 -> h{tables = replace 2 (truncateB b) (tables h)}
  _ -> h

-- The mode the header describes, if supported, else the current one (factors: horizontal, vertical nibbles).
modeOf :: Header -> Mode
modeOf h = case comps h of
  1 -> Monochrome
  3 | factors h == repeat 0x11 -> Ycbcr444
    | factors h == 0x22 :> 0x11 :> 0x11 :> Nil -> Ycbcr420
  _ -> mode h

data State = State
  { phase :: Phase
  , seg :: Segment          -- Set at a segment's marker.
  , remaining :: Unsigned 16  -- In a segment's body (its length's low byte minus 2; the high byte is ignored).
  , lane :: Unsigned 2      -- The input word's current byte.
  , prev :: Byte            -- The previous byte (0 after a word with last).
  , offset :: Unsigned 6    -- In SOF0's body.
  , header :: Header
  , held :: Maybe Byte      -- Entropy-coded data, sent when the next byte shows it isn't EOI.
  , ended, started :: Bool
  }
  deriving (Generic, NFDataX)

blank :: Header
blank = Header 0 0 0 (repeat 0) (repeat 0) Unsupported

initial :: State
initial = State Idle Skip 0 0 0 0 blank Nothing True False

step :: State -> In -> (State, Out)
step State{..} In{..} = (s', out)
  where
    -- (`byte` would name a Verilog net, a SystemVerilog keyword.)
    octet = if testBit inStrb (fromEnum lane) then reverse (unpack inData :: Vec 4 Byte) !! lane else 0
    mark = if prev == 0xFF then marker octet else NoMarker
    accept = case phase of
      Body | seg == Dqt -> dqtAccept
      Body | seg == Dht -> dhtAccept
      Entropy -> dataAccept || mark == Pad
      _ -> True
    taken = inValid && accept
    phase'
      | taken && inLast = Idle
      | otherwise = case (phase, mark) of
          (Idle, Soi) -> Active
          (Active, Eoi) -> Idle
          (Active, Starts _) -> LenH
          (LenH, _) | inValid -> LenL
          (LenL, _) | inValid -> Body
          (Body, _)
            | taken && remaining <= 1 -> if seg == Sos then Entropy else Active
          (Entropy, Eoi) -> Idle
          _ -> phase
    header'
      | mark == Starts Sof = blank
      | phase == Body && seg == Sof =
          (capture offset octet header){mode = if phase' == Active then modeOf header else mode header}
      | otherwise = header
    soi = phase == Idle && mark == Soi
    eoi = inValid && mark == Eoi
    s' = State
      { phase = phase'
      , seg = case (phase, mark) of
          (Active, Starts s) -> s
          _ -> seg
      , remaining = case phase of
          LenL | inValid -> unpack (zeroExtend octet) - 2
          Body | taken -> remaining - 1
          _ -> remaining
      , lane = if taken then (if inLast then 0 else lane + 1) else lane
      , prev = if taken then (if inLast then 0 else octet) else prev
      , offset = case phase of
          LenH | seg == Sof -> 0
          Body | seg == Sof && taken -> offset + 1
          _ -> offset
      , header = header'
      , held = held'
      , ended = if soi then False else if eoi then True else ended
      , started = if soi then True else if inValid && mark == Starts Sos then False else started
      }
    held'
      | inValid && dataAccept = if phase == Entropy && mark /= Pad && mark /= Eoi then Just octet else Nothing
      | phase /= Entropy = Nothing
      | otherwise = held
    sending = isJust held && inValid
    table kind = Stream (phase == Body && seg == kind && inValid) octet (inLast || remaining == 1)
    out = Out
      { inportAccept = (lane == 3 || inLast) && accept
      , imgStart = started
      , imgEnd = ended || eoi
      , imgWidth = width header
      , imgHeight = height header
      , imgMode = pack (mode header)
      , tableY = tables header !! 0
      , tableCb = tables header !! 1
      , tableCr = tables header !! 2
      , dqt = table Dqt
      , dht = table Dht
      , entropy = Stream (sending && mark /= Eoi) (fromJustX held) (sending && mark == Eoi)
      }

-- BEGIN-STITCH
jpegInput :: HiddenClockResetEnable dom => Signal dom In -> Signal dom Out
jpegInput =
  -- END-STITCH
  mealy step initial
-- END-CORE
-- END-COMPONENT

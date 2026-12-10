-- The UART (../SPEC.md) in Clash: Mealy machines over ADT states for the transmitter and receiver, and a FIFO on
-- asyncRam (clash-prelude has no synchronous FIFO; its asyncFIFOSynchronizer is a dual-clock FIFO whose flags lag
-- by synchronizer stages). Wrapped in the testbench's module, whose ports are named by `:::` annotations.
{-# LANGUAGE RecordWildCards #-}
module Uart where

import Clash.Annotations.TH (makeTopEntityWithName)
-- BEGIN-COMPONENT
import Clash.Prelude hiding (Parity, parity)
import Data.Maybe (isJust)

-- BEGIN-CORE
data Parity = NoParity | Even | Odd
  deriving (Eq, Generic, NFDataX, BitPack)

data Config = Config {divisor :: Unsigned 16, dataBits :: Index 10, parity :: Parity, twoStops :: Bool}
  deriving (Generic, NFDataX)

data RxFrame = RxFrame {rxData :: BitVector 9, parityError :: Bool, framingError :: Bool}
  deriving (Generic, NFDataX)

-- A bit's place in a frame.
data Slot = Start | Data (Index 9) | ParityBit | Stop (Index 2)
  deriving (Generic, NFDataX)

-- The position in a frame: the bit, and the tick within it.
data Pos = Pos Slot (Index 16)
  deriving (Generic, NFDataX)

next :: Config -> Slot -> Slot
next Config{..} slot = case slot of
  Start -> Data 0
  Data i | resize i + 1 < dataBits -> Data (i + 1)
  Data _ | parity /= NoParity -> ParityBit
  Stop _ -> Stop 1
  _ -> Stop 0

lastSlot :: Config -> Slot -> Bool
lastSlot Config{..} (Stop i) = i == (if twoStops then 1 else 0)
lastSlot _ _ = False

-- The position after the next tick.
step :: Config -> Pos -> Pos
step cfg (Pos slot n)
  | n == maxBound = Pos (next cfg slot) 0
  | otherwise = Pos slot (n + 1)

-- The parity bit for data d (whose bits beyond dataBits are 0).
parityBit :: Config -> BitVector 9 -> Bit
parityBit cfg d = reduceXor d `xor` boolToBit (parity cfg == Odd)

-- Whether a frame is being sent, its position and its data (both held while idle).
data Tx = Tx Bool Pos (BitVector 9)
  deriving (Generic, NFDataX)

txLine :: Config -> Tx -> Bit
txLine cfg (Tx True (Pos slot _) d) = case slot of
  Start -> 0
  Data i -> d ! i
  ParityBit -> parityBit cfg d
  Stop _ -> 1
txLine _ _ = 1

-- On a tick: continue the frame, or start the next one from the FIFO's oldest entry, if any.
-- Outputs: whether that entry is taken, and the line's value when a bit starts (Nothing: unchanged), per case: from
-- the next state's mux, it would hide the state's enables from Yosys (see toolchains/clash/README.md).
transmitter :: Tx -> (Config, Bool, Maybe (BitVector 9)) -> (Tx, (Bool, Maybe Bit))
transmitter s@(Tx busy pos@(Pos slot n) d) (cfg@Config{..}, tick, entry) = case entry of
  _ | not tick -> (s, (False, Nothing))
  _ | busy && n < maxBound -> (Tx True (Pos slot (n + 1)) d, (False, Nothing))
  _ | busy && not (lastSlot cfg slot) -> (s', (False, Just (txLine cfg s')))
    where s' = Tx True (Pos (next cfg slot) 0) d
  Just e -> (Tx True (Pos Start 0) (e .&. complement (maxBound `shiftL` fromEnum dataBits)), (True, Just 0))
  Nothing -> (Tx False pos d, (False, Nothing))

-- Whether a frame is being received, the position of the next tick's sample, samples 7 and 8 of the current bit,
-- the data so far, and whether the parity bit was wrong (all held while idle).
data Rx = Rx Bool Pos (BitVector 2) (BitVector 9) Bool
  deriving (Generic, NFDataX)

-- On a tick: sample the line; output a frame on its first stop bit's middle sample.
receiver :: Rx -> (Config, Bool, Bit) -> (Rx, Maybe RxFrame)
receiver s@(Rx busy pos@(Pos slot n) recent d perr) (cfg, tick, line)
  | not tick = (s, Nothing)
  | not busy = (if line == 0 then Rx True (Pos Start 1) 0 0 False else s, Nothing)
  | otherwise = (Rx (not ends) (step cfg pos) recent' d' perr', if ends then frame slot else Nothing)
  where
    v = boolToBit (popCount (recent ++# pack line) >= 2)  -- The majority of samples 7, 8 and 9.
    ends = n == 9 && case slot of Start -> v == 1; Stop _ -> True; _ -> False  -- A glitch, or the stop bit.
    frame (Stop _) = Just (RxFrame d perr (v == 0))
    frame _ = Nothing
    recent' = if n == 7 || n == 8 then slice d0 d0 recent ++# pack line else recent
    -- Data bit i, OR'ed into the word (cleared at the start): replaceBit would give each bit its own enable.
    d' = case slot of Data i | n == 9 -> d .|. zeroExtend (pack v) `shiftL` fromEnum i; _ -> d
    perr' = case slot of ParityBit | n == 9 -> v /= parityBit cfg d; _ -> perr

-- An 8-entry FIFO: (not full, the oldest entry), given an entry to write (dropped when full) and whether to remove
-- the oldest. Pointers carry an extra bit, to tell full from empty.
fifo :: (HiddenClockResetEnable dom, NFDataX a) =>
  Signal dom (Maybe a) -> Signal dom Bool -> (Signal dom Bool, Signal dom (Maybe a))
fifo entry pop = (notFull, mux empty (pure Nothing) (Just <$> asyncRam d8 (addr <$> rd) write))
  where
    wr = regEn (0 :: Unsigned 4) (isJust <$> write) (wr + 1)
    rd = regEn 0 (pop .&&. not <$> empty) (rd + 1)
    empty = wr .==. rd
    notFull = wr - rd ./=. 8
    write = mux notFull (fmap . (,) . addr <$> wr <*> entry) (pure Nothing)
    addr = truncateB :: Unsigned 4 -> Unsigned 3
-- END-CORE

uart :: HiddenClockResetEnable dom =>
  Signal dom Config -> Signal dom (Maybe (BitVector 9)) -> Signal dom Bit -> Signal dom Bool ->
  (Signal dom Bool, Signal dom Bit, Signal dom (Maybe RxFrame), Signal dom Bool)
uart cfg txIn rxd rxReady = (txReady, txd, rxOut, overrun)
  where
    -- BEGIN-CORE
    presc = register (0 :: Unsigned 16) (mux tick 0 (presc + 1))
    tick = presc .==. (subtract 1 . divisor <$> cfg)
    (txReady, txHead) = fifo txIn txTaken
    (txTaken, txNext) = mealyB transmitter (Tx False (Pos Start 0) 0) (cfg, tick, txHead)
    txd = regMaybe 1 txNext
    line = register 1 (register 1 rxd)
    frame = mealy receiver (Rx False (Pos Start 0) 0 0 False) (bundle (cfg, tick, line))
    (rxNotFull, rxOut) = fifo frame rxReady
    overrun = register False (isJust <$> frame .&&. not <$> rxNotFull)
    -- END-CORE
-- END-COMPONENT

createDomain vSystem{vName="Dom", vResetKind=Synchronous}

uartDut :: "clk" ::: Clock Dom -> "reset" ::: Reset Dom ->
  "divisor" ::: Signal Dom (Unsigned 16) -> "data_bits" ::: Signal Dom (Index 10) ->
  "parity" ::: Signal Dom Parity -> "stop_bits" ::: Signal Dom Bool ->
  "tx_valid" ::: Signal Dom Bool -> "tx_data" ::: Signal Dom (BitVector 9) ->
  "rxd" ::: Signal Dom Bit -> "rx_ready" ::: Signal Dom Bool ->
  ("tx_ready" ::: Signal Dom Bool, "txd" ::: Signal Dom Bit,
   "rx" ::: Signal Dom ("valid" ::: Bool, "data" ::: BitVector 9, "parity_error" ::: Bool, "framing_error" ::: Bool),
   "rx_overrun" ::: Signal Dom Bool)
uartDut clk rst divisor' dataBits' parity' stopBits txValid txData rxd rxReady = (txReady, txd, rxPorts <$> rx, overrun)
  where
    cfg = Config <$> divisor' <*> dataBits' <*> parity' <*> stopBits
    tx = mux txValid (Just <$> txData) (pure Nothing)
    (txReady, txd, rx, overrun) = withClockResetEnable clk rst enableGen uart cfg tx rxd rxReady
    rxPorts f = let RxFrame{..} = fromJustX f in (isJust f, rxData, parityError, framingError)

makeTopEntityWithName 'uartDut "uart_dut"

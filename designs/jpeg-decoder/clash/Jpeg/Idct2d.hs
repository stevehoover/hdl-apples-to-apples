-- core_jpeg's 2-D IDCT, jpeg_idct (../../../jpeg-idct2d/SPEC.md), in Clash. Dequantized coefficients arrive one at a
-- time, by position in their 8x8 block, and each block's 64 results leave in column-major order with the block's id:
--
--   coefficients -> blockBuffer (4 blocks)   -> idct (rows)     -> blockBuffer (2 blocks, read by column)
--                -> idct (columns)           -> results, with the block's id from a FIFO of eight
--
-- Sub-blocks are functions on signals: blockBuffer serves as both the input buffer and the transpose buffer, its
-- block count a type-level natural (2^n blocks), its value width the type of its values (`Signed w`), its read
-- direction and sparseness elaboration-time Bools. Its four banks are asyncRams read through a register enabled
-- while a block is being read (Clash's blockRam would gate the writes with the read's enable). idct is the jpeg-idct
-- design's (Idct.hs), applied to rows and to columns. The id FIFO is inline, over an asyncRam. Registers with reset
-- (register) hold control state only: states, pointers, valids and the input buffer's written bits.
-- The jpeg-idct2d design's (../../../jpeg-idct2d/clash/), copied as a team reuses its own modules: here a sub-block
-- of jpeg_core (../JpegCore.hs), so its module names are Jpeg.Idct2d and Jpeg.Idct (build.sh compiles each top-level
-- .hs file as a design) and its module tier (the jpeg_idct top entity) is gone; its logic is unchanged. Its interface
-- (the records and jpegIdct2d's signature) is stitching here (METRICS.md "Code tiers"), as in the SystemVerilog
-- reference.
{-# LANGUAGE RecordWildCards #-}
module Jpeg.Idct2d where

-- BEGIN-COMPONENT
import Clash.Prelude
import qualified Jpeg.Idct as Idct

-- BEGIN-CORE
-- BEGIN-STITCH
data In = In
  { imgStart :: "img_start_i" ::: Bool -- Empties the IDCT (held for an image's header).
  , imgEnd :: "img_end_i" ::: Bool -- (Unused, as in the original.)
  , coefValid :: "inport_valid_i" ::: Bool -- A coefficient, written only if accepted.
  , coef :: "inport_data_i" ::: Signed 16
  , coefPos :: "inport_idx_i" ::: Unsigned 6 -- Its position in the block, row-major.
  , eob :: "inport_eob_i" ::: Bool -- Ends the block (with or without a coefficient), if accepted.
  , blockId :: "inport_id_i" ::: BitVector 32 -- The block's id, taken at its end.
  , outAccept :: "outport_accept_i" ::: Bool -- The consumer has space for a block: checked before its read-out.
  }

data Out = Out
  { accepting :: "inport_accept_o" ::: Bool
  , result :: Idct.Out -- Indexed row-major (results leave column by column).
  , resultId :: "outport_id_o" ::: BitVector 32
  }

jpegIdct2d :: HiddenClockResetEnable dom => Signal dom In -> Signal dom Out
jpegIdct2d input = Out <$> accept <*> results <*> ids
  where
    -- The pipeline: coefficients to rows to columns.
    start = imgStart <$> input
    (accept, rows) = blockBuffer d2 False True start (write <$> input) (eob <$> input) (outAccept <$> input)
    xs = Idct.idct 11 id (toIdct <$> start <*> rows)
    (_, cols) = blockBuffer d1 True False start (written <$> xs) (lastOf <$> xs) (pure True) -- (Never full.)
    results = Idct.idct 15 (`rotateL` 3) (toIdct <$> start <*> cols)
    write In{..} = (coefValid, coefPos, coef)
    written (Idct.Out v d i) = (v, i, d)
    lastOf (Idct.Out v _ i) = v && i == 63
    toIdct s (Row v (d0 :> d1 :> d2 :> d3 :> Nil) i) = Idct.In s False v d0 d1 d2 d3 i
    -- END-STITCH

    -- Block ids, from each block's end of input to its last result: a FIFO of eight (pointers with a wrap bit).
    -- Ends of blocks the input buffer doesn't accept are pushed too, as in the original; when it's empty, its output
    -- is whatever its read pointer addresses.
    -- BEGIN-LIBRARY
    wr = register (0 :: Unsigned 4) (mux start 0 (mux push (wr + 1) wr))
    rd = register 0 (mux start 0 (mux pop (rd + 1) rd))
    push = eob <$> input .&&. wr ./=. (xor 8 <$> rd) .&&. not <$> start
    pop = (\(Idct.Out v _ i) -> v && i == 63) <$> results .&&. wr ./=. rd
    ids = asyncRam d8 (slot <$> rd) (mux push (Just <$> bundle (slot <$> wr, blockId <$> input)) (pure Nothing))
    slot p = truncateB p :: Unsigned 3
    -- END-LIBRARY

-- Blocks of 64 values, written one at a time by row-major position and read four per cycle, a row (or transposed, a
-- column) every eight cycles, in the order idct takes them (index 0-7): even-numbered values of the row at indexes 0,
-- 2, 5 and 7, odd-numbered at 1, 3, 4 and 6. Its 2^n blocks are written and read in turn: a block is complete at
-- its last write, and its read-out (two cycles after it's complete and the consumer is ready, then 64 cycles) frees
-- it. If sparse, values not written since the block was last read out read as 0.
data Phase = Idle | Setup | Active
  deriving (Eq, Generic, NFDataX)

-- Blocks complete and not yet read out, and the blocks being written and read.
data Ctrl n = Ctrl {phase :: Phase, complete :: Vec (2 ^ n) Bool, wrBlk, rdBlk :: Unsigned n, rdPos :: Unsigned 6}
  deriving (Generic, NFDataX)

-- BEGIN-STITCH
data Row w = Row {rowValid :: Bool, rowData :: Vec 4 (Signed w), rowIdx :: Index 8}

blockBuffer :: forall n w dom. (HiddenClockResetEnable dom, KnownNat w) =>
  SNat n -> Bool -> Bool -> -- 2^n blocks; transposed (read by column); sparse
  Signal dom Bool -> -- flush
  Signal dom (Bool, Unsigned 6, Signed w) -> -- a value (valid, position, value), written if accepted
  Signal dom Bool -> -- last: completes the block being written, if accepted
  Signal dom Bool -> -- ready: checked before each block's read-out
  (Signal dom Bool, Signal dom (Row w)) -- accepted: the block being written isn't complete
blockBuffer SNat transposed sparse flush write lastIn ready = (open <$> ctrl, Row <$> active <*> dat <*> idx)
  where
    -- END-STITCH
    -- Bank k holds values 2k and 2k+1 of each row (transposed: of each column), so that a cycle reads one from
    -- each. A value's address in its bank: its block, then its row (column) and which of the pair it is.
    bank i = unpack (if transposed then slice d5 d4 i else slice d2 d1 i) :: Index 4
    offset i = if transposed then slice d3 d0 i else slice d5 d3 i ++# slice d0 d0 i
    addr blk i = unpack (pack blk ++# offset i) :: Unsigned (n + 4)
    -- The value bank k outputs at read-out position pos (row or column pos[5:3], index pos[2:0]).
    value :: Unsigned 6 -> Index 4 -> Unsigned 6
    value pos k = unpack (if transposed then pack k ++# odd ++# slice d5 d3 pos else slice d5 d3 pos ++# pack k ++# odd)
      where odd = slice d0 d0 pos `xor` slice d2 d2 pos

    open Ctrl{..} = not (complete !! wrBlk)
    done Ctrl{..} = phase == Active && rdPos == 63
    wr = (\(v, _, _) c -> v && open c) <$> write <*> ctrl
    ctrl = register idle (mux flush (pure idle) (step <$> lastIn <*> ready <*> ctrl))
    idle = Ctrl Idle (repeat False) 0 0 0
    step l r c@Ctrl{..} = Ctrl phase' complete' (if ended then wrBlk + 1 else wrBlk) (if done c then rdBlk + 1 else rdBlk)
      (if phase == Active then rdPos + 1 else rdPos)
      where
        ended = l && open c
        complete' = (if done c then replace rdBlk False else id) ((if ended then replace wrBlk True else id) complete)
        phase' = case phase of
          Idle | complete !! rdBlk && r -> Setup
          Setup -> Active
          Active | rdPos == 63 -> Idle
          _ -> phase
    active = (== Active) . phase <$> ctrl
    idx = bitCoerce . (truncateB :: Unsigned 6 -> Unsigned 3) . rdPos <$> ctrl

    -- The banks, read (while reading a block) a cycle ahead: in Setup the first position, then each next one.
    reading = (/= Idle) . phase <$> ctrl
    -- (An increment, not step's mux, which shared would hide rdPos's hold path from Yosys.)
    rdNext = (\Ctrl{..} -> rdPos + (if phase == Active then 1 else 0)) <$> ctrl
    rdAddr = (\c p -> addr (rdBlk c) (value p 0)) <$> ctrl <*> rdNext
    banks = map (\k -> asyncRam (SNat @(2 ^ (n + 4))) rdAddr (store k <$> wr <*> write <*> ctrl)) indicesI
    store k w (_, i, d) c = if w && bank i == k then Just (addr (wrBlk c) i, d) else Nothing
    rdData = delayEn (repeat undefined) reading (bundle banks)

    -- Sparse: which values each block has had written since its last read-out, read alongside the banks.
    dat
      | sparse = zipWith (\ok d -> if ok then d else 0) <$> rdWritten <*> rdData
      | otherwise = rdData
    written = register (repeat 0) (mux flush (pure (repeat 0)) (mark <$> wr <*> write <*> ctrl <*> written))
    mark :: Bool -> (Bool, Unsigned 6, Signed w) -> Ctrl n -> Vec (2 ^ n) (BitVector 64) -> Vec (2 ^ n) (BitVector 64)
    mark w (_, i, _) c ws = if w then replace (wrBlk c) (ws' !! wrBlk c .|. bit (fromEnum i)) ws' else ws'
      where ws' = if done c then replace (rdBlk c) 0 ws else ws
    rdWritten = delayEn (repeat undefined) reading (look <$> written <*> ctrl <*> rdNext)
    look ws c p = map (\k -> bitToBool ((ws !! rdBlk c) ! value p k)) indicesI
-- END-CORE
-- END-COMPONENT

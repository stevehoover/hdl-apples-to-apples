-- The ring (../SPEC.md) in Clash: a component over a Vec of Maybe packets, wrapped in the testbench's module, whose
-- ports are named by `:::` annotations, from which makeTopEntityWithName derives the Synthesize annotation.
module Ring where

import Clash.Annotations.TH (makeTopEntityWithName)
-- BEGIN-COMPONENT
import Clash.Prelude
import Control.Applicative ((<|>))
import Data.Maybe (isJust, isNothing)

type N = 4
type W = 16

-- BEGIN-CORE
data Packet = Packet {dest :: Index N, payload :: BitVector W}
  deriving (Generic, NFDataX)

-- A stop: from the upstream ring register and local input, (to the ring register, (exits, payload), input ready).
stop :: Index N -> Maybe Packet -> Maybe Packet -> (Maybe Packet, (Bool, BitVector W), Bool)
stop addr fromRing fromNode = (if exits then Nothing else pkt, (exits, payload p), isNothing fromRing)
  where
    pkt = fromRing <|> fromNode
    p = fromJustX pkt
    exits = isJust pkt && dest p == addr
-- END-CORE

ring :: HiddenClockResetEnable dom =>
  Signal dom (Vec N (Maybe Packet)) -> Signal dom (Vec N (Bool, BitVector W), Vec N Bool)
ring ins = bundle (outs, readies)
  where
    -- BEGIN-CORE
    regs = register (repeat Nothing) toRings
    (toRings, outs, readies) = unbundle (unzip3 <$> (zipWith3 stop indicesI <$> ((`rotateRight` 1) <$> regs) <*> ins))
-- END-CORE
-- END-COMPONENT

createDomain vSystem{vName="Dom", vResetKind=Synchronous}

-- Stop i's field is the ith from the least significant end of a port.
fields :: (KnownNat n, BitPack a) => BitVector (n * BitSize a) -> Vec n a
fields = reverse . unpack

flat :: (KnownNat n, BitPack a) => Vec n a -> BitVector (n * BitSize a)
flat = pack . reverse

ringDut :: "clk" ::: Clock Dom -> "reset" ::: Reset Dom -> "in_valid" ::: Signal Dom (BitVector N) ->
  "in_dest" ::: Signal Dom (BitVector (N * CLog 2 N)) -> "in_data" ::: Signal Dom (BitVector (N * W)) ->
  ("in_ready" ::: Signal Dom (BitVector N), "out_valid" ::: Signal Dom (BitVector N),
   "out_data" ::: Signal Dom (BitVector (N * W)))
ringDut clk rst valid dest payload = (flat <$> readies, flat . map fst <$> outs, flat . map snd <$> outs)
  where
    packet v d p = if v then Just (Packet d p) else Nothing
    ins = zipWith3 packet <$> (fields <$> valid) <*> (fields <$> dest) <*> (fields <$> payload)
    (outs, readies) = unbundle (withClockResetEnable clk rst enableGen ring ins)

makeTopEntityWithName 'ringDut "ring_dut"

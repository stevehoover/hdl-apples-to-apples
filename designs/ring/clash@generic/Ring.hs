-- The ring (../SPEC.md) in Clash, as a component generic over the payload (and the number of stops), instantiated
-- with the spec's payload in the testbench's module, whose ports are named by `:::` annotations.
module Ring where

import Clash.Annotations.TH (makeTopEntityWithName)
-- BEGIN-COMPONENT
import Clash.Prelude
import Control.Applicative ((<|>))
import Data.Maybe (isJust, isNothing)

-- No type signatures: GHC infers stop and ring polymorphic in the payload (see toolchains/clash/README.md).
-- BEGIN-CORE
-- A stop: from the upstream ring register and the local input (each a (destination, payload) packet), returns
-- (to the ring register, (exits, payload), input ready).
stop addr fromRing fromNode = (if exits then Nothing else pkt, (exits, payload), isNothing fromRing)
  where
    pkt = fromRing <|> fromNode
    (dest, payload) = fromJustX pkt
    exits = isJust pkt && dest == addr
-- END-CORE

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

ringDut :: "clk" ::: Clock Dom -> "reset" ::: Reset Dom -> "in_valid" ::: Signal Dom (BitVector 4) ->
  "in_dest" ::: Signal Dom (BitVector 8) -> "in_data" ::: Signal Dom (BitVector 64) ->
  ("in_ready" ::: Signal Dom (BitVector 4), "out_valid" ::: Signal Dom (BitVector 4),
   "out_data" ::: Signal Dom (BitVector 64))
ringDut clk rst valid dest payload = (flat <$> readies, flat . map fst <$> outs, flat . map snd <$> outs)
  where
    packet v d p = if v then Just (d :: Index 4, p :: BitVector 16) else Nothing
    ins = zipWith3 packet <$> (fields <$> valid) <*> (fields <$> dest) <*> (fields <$> payload)
    (outs, readies) = unbundle (withClockResetEnable clk rst enableGen ring ins)

makeTopEntityWithName 'ringDut "ring_dut"

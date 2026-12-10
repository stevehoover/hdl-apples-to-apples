-- The ring (../SPEC.md) in Clash, with a separate valid bit instead of Maybe.
-- Question: is the base version's ~35% sky130 area cost (vs SystemVerilog) due to Maybe, whose Nothing payload Clash
-- emits as 'x (which Yosys/ABC don't exploit)? Here the packet is registered unconditionally, beside a valid bit.
-- Wrapped in the testbench's module, whose ports are named by `:::` annotations.
module Ring where

import Clash.Annotations.TH (makeTopEntityWithName)
-- BEGIN-COMPONENT
import Clash.Prelude

type N = 4
type W = 16

-- BEGIN-CORE
data Packet = Packet {dest :: Index N, payload :: BitVector W}
  deriving (Generic, NFDataX)

-- A stop: from the upstream ring register and the local input, each (valid, packet), returns
-- (to the ring register, (exits, payload), input ready).
stop :: Index N -> (Bool, Packet) -> (Bool, Packet) -> ((Bool, Packet), (Bool, BitVector W), Bool)
stop addr (upValid, upPkt) (inValid, inPkt) = ((valid && not exits, pkt), (exits, payload pkt), not upValid)
  where
    pkt = if upValid then upPkt else inPkt
    valid = upValid || inValid
    exits = valid && dest pkt == addr
-- END-CORE

ring :: HiddenClockResetEnable dom =>
  Signal dom (Vec N (Bool, Packet)) -> Signal dom (Vec N (Bool, BitVector W), Vec N Bool)
ring ins = bundle (outs, readies)
  where
    -- BEGIN-CORE
    regs = zip <$> register (repeat False) (map fst <$> toRings) <*> delay (repeat undefined) (map snd <$> toRings)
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
    ins = zip <$> (fields <$> valid) <*> (zipWith Packet <$> (fields <$> dest) <*> (fields <$> payload))
    (outs, readies) = unbundle (withClockResetEnable clk rst enableGen ring ins)

makeTopEntityWithName 'ringDut "ring_dut"

-- The five-stage RV32I pipeline (../SPEC.md) in Clash: a pure function per stage, wired with a register per stage.
{-# LANGUAGE NamedFieldPuns, RecordWildCards #-}
module Riscv where

-- BEGIN-COMPONENT
import Clash.Prelude hiding (And, Xor)
import Control.Applicative ((<|>))
import Data.Maybe (fromMaybe, isJust)
-- END-COMPONENT

createDomain vSystem{vName="Dom", vResetKind=Synchronous}

-- BEGIN-COMPONENT
-- BEGIN-CORE
type Value = BitVector 32
type Reg = Index 32

data AluOp = Add | Sub | Sll | Slt | Sltu | Xor | Srl | Sra | Or | And
  deriving (Generic, NFDataX)
data Cond = Beq | Bne | Blt | Bge | Bltu | Bgeu
  deriving (Generic, NFDataX)
data Size = Byte | Half | Full
  deriving (Generic, NFDataX)

-- What EX does with a decoded instruction (FENCE and unspecified encodings are Nop).
data Op = Alu AluOp Bool  -- Bool: the immediate is the second operand.
        | Load Size Bool  -- Bool: unsigned.
        | Store Size | Branch Cond | Jal | Jalr | Lui | Auipc | Nop
  deriving (Generic, NFDataX)

-- An instruction in EX. Registers it doesn't read (rs1, rs2) or write (rd) are 0 (val1, val2 are read regardless).
data Decoded = Decoded {pc :: Value, op :: Op, imm :: Value, rd, rs1, rs2 :: Reg, val1, val2 :: Value}
  deriving (Generic, NFDataX)

data Access = NoAccess | Ld Size Bool | St Size Value
  deriving (Generic, NFDataX)

-- In MEM: rd, the result (ALU result, link address or memory address) and the access.
type InMem = (Reg, Value, Access)
-- In WB: rd and the value to write.
type InWb = (Reg, Value)

decode :: (Reg -> Value) -> (Value, Value) -> Decoded
decode readReg (pc, i) = Decoded {pc, op, imm, rd, rs1, rs2, val1 = readReg rs1I, val2 = readReg rs2I}
  where
    f3 = slice d14 d12 i
    alt = testBit i 30
    reg = unpack :: BitVector 5 -> Reg
    (rdI, rs1I, rs2I) = (reg (slice d11 d7 i), reg (slice d19 d15 i), reg (slice d24 d20 i))
    immI = signExtend (slice d31 d20 i)
    immS = signExtend (slice d31 d25 i ++# slice d11 d7 i)
    immB = signExtend (slice d31 d31 i ++# slice d7 d7 i ++# slice d30 d25 i ++# slice d11 d8 i ++# (0 :: BitVector 1))
    immJ = signExtend (slice d31 d31 i ++# slice d19 d12 i ++# slice d20 d20 i ++# slice d30 d21 i ++# (0 :: BitVector 1))
    immU = slice d31 d12 i ++# 0
    size = case slice d13 d12 i of 0 -> Byte; 1 -> Half; _ -> Full
    (op, imm, rd, rs1, rs2) = case slice d6 d0 i of
      0b0110011 -> (Alu (aluOp alt) False, 0, rdI, rs1I, rs2I)
      0b0010011 -> (Alu (aluOp (alt && f3 == 5)) True, immI, rdI, rs1I, 0)
      0b0000011 -> (Load size (testBit i 14), immI, rdI, rs1I, 0)
      0b0100011 -> (Store size, immS, 0, rs1I, rs2I)
      0b1100011 -> (Branch cond, immB, 0, rs1I, rs2I)
      0b1101111 -> (Jal, immJ, rdI, 0, 0)
      0b1100111 -> (Jalr, immI, rdI, rs1I, 0)
      0b0110111 -> (Lui, immU, rdI, 0, 0)
      0b0010111 -> (Auipc, immU, rdI, 0, 0)
      _ -> (Nop, 0, 0, 0, 0)
    aluOp sub = case f3 of
      0 -> if sub then Sub else Add
      1 -> Sll
      2 -> Slt
      3 -> Sltu
      4 -> Xor
      5 -> if sub then Sra else Srl
      6 -> Or
      _ -> And
    cond = case f3 of 0 -> Beq; 1 -> Bne; 4 -> Blt; 5 -> Bge; 6 -> Bltu; _ -> Bgeu

alu :: AluOp -> Value -> Value -> Value
alu f a b = case f of
  Add -> a + b
  Sub -> a - b
  Sll -> a `shiftL` sh
  Slt -> boolToBV (signed a < signed b)
  Sltu -> boolToBV (a < b)
  Xor -> a `xor` b
  Srl -> a `shiftR` sh
  Sra -> pack (signed a `shiftR` sh)
  Or -> a .|. b
  And -> a .&. b
  where sh = fromEnum (slice d4 d0 b)

taken :: Cond -> Value -> Value -> Bool
taken c a b = case c of
  Beq -> a == b
  Bne -> a /= b
  Blt -> signed a < signed b
  Bge -> signed a >= signed b
  Bltu -> a < b
  Bgeu -> a >= b

signed :: Value -> Signed 32
signed = unpack

-- EX, given the instructions in MEM and WB to forward from: the redirect target, if any, and the instruction for MEM.
execute :: Maybe InMem -> Maybe InWb -> Decoded -> (Maybe Value, InMem)
execute mem wb Decoded{..} = case op of
  Alu f useImm -> (Nothing, (rd, alu f a (if useImm then imm else b), NoAccess))
  Load size unsigned -> (Nothing, (rd, a + imm, Ld size unsigned))
  Store size -> (Nothing, (rd, a + imm, St size b))
  Branch c -> (if taken c a b then Just target else Nothing, (rd, 0, NoAccess))
  Jal -> (Just target, (rd, link, NoAccess))
  Jalr -> (Just ((a + imm) .&. complement 1), (rd, link, NoAccess))
  Lui -> (Nothing, (rd, imm, NoAccess))
  Auipc -> (Nothing, (rd, target, NoAccess))
  Nop -> (Nothing, (rd, 0, NoAccess))
  where
    a = forwarded mem wb rs1 val1
    b = forwarded mem wb rs2 val2
    target = pc + imm
    link = pc + 4

-- A source operand: from the instruction in MEM, else in WB, else as read in ID.
forwarded :: Maybe InMem -> Maybe InWb -> Reg -> Value -> Value
forwarded mem wb r v = fromMaybe v (from ((\(rd, x, _) -> (rd, x)) <$> mem) <|> from wb)
  where
    from (Just (rd, x)) | rd == r && r /= 0 = Just x
    from _ = Nothing

-- The register file read in ID, which sees the value WB is writing.
readReg :: Vec 32 Value -> Maybe InWb -> Reg -> Value
readReg regs wb r
  | r == 0 = 0
  | Just (rd, v) <- wb, rd == r = v
  | otherwise = regs !! r

-- The instruction in EX is a load whose result the one in ID reads.
loadUse :: Maybe Decoded -> Maybe Decoded -> Bool
loadUse (Just Decoded{op = Load{}, rd}) (Just d) = rd /= 0 && (rd == rs1 d || rd == rs2 d)
loadUse _ _ = False

-- MEM's data-memory port: (address, byte strobes, write data).
dmemPort :: Maybe InMem -> (Value, BitVector 4, Value)
dmemPort mem = case mem of
  Just (_, addr, St size v) -> case size of
    Byte -> (addr, 0b0001 `shiftL` lane addr, pack (repeat (slice d7 d0 v) :: Vec 4 (BitVector 8)))
    Half -> (addr, 0b0011 `shiftL` lane addr, pack (repeat (slice d15 d0 v) :: Vec 2 (BitVector 16)))
    Full -> (addr, 0b1111, v)
  Just (_, addr, _) -> (addr, 0, undefined)
  Nothing -> (undefined, 0, undefined)

lane :: Value -> Int
lane addr = fromEnum (slice d1 d0 addr)

-- MEM: the value to write back, given the data memory's read data.
memory :: Value -> InMem -> InWb
memory rdata (rd, result, access) = (rd, value access)
  where
    word = rdata `shiftR` (8 * lane result)
    value (Ld Byte unsigned) = widen unsigned (slice d7 d0 word)
    value (Ld Half unsigned) = widen unsigned (slice d15 d0 word)
    value (Ld Full _) = word
    value _ = result

widen :: forall n. KnownNat n => Bool -> BitVector n -> Value
widen unsigned x = if unsigned then resize x else pack (resize (unpack x :: Signed n))

writeReg :: Maybe InWb -> Vec 32 Value -> Vec 32 Value
writeReg (Just (rd, v)) regs | rd /= 0 = replace rd v regs
writeReg _ regs = regs
-- END-CORE

-- (imem_data, dmem_rdata) -> (imem_addr, (dmem_addr, dmem_wstrb, dmem_wdata))
riscv :: HiddenClockResetEnable dom =>
  Signal dom Value -> Signal dom Value -> (Signal dom Value, Signal dom (Value, BitVector 4, Value))
riscv imemData dmemRdata = (pc, dmemPort <$> inMem)
  where
    -- BEGIN-CORE
    -- Pipeline registers, named for the stage they feed (Nothing: a bubble). ID holds on a stall or redirect, which
    -- invalidates it.
    pc = regEn 0 (not <$> stall) (fromMaybe <$> pc + 4 <*> redirect)
    redirecting = isJust <$> redirect
    idValid = regEn False (redirecting .||. not <$> stall) (not <$> redirecting)
    idPayload = delayEn undefined (not <$> (stall .||. redirecting)) (bundle (pc, imemData))
    inId = mux idValid (Just <$> idPayload) (pure Nothing)
    inEx = register Nothing (mux (isJust <$> redirect .||. stall) (pure Nothing) decoded)
    inMem = register Nothing toMem
    inWb = register Nothing (fmap . memory <$> dmemRdata <*> inMem)
    regs = delay (repeat undefined) (writeReg <$> inWb <*> regs)
    -- ID
    decoded = fmap . decode <$> (readReg <$> regs <*> inWb) <*> inId
    stall = loadUse <$> inEx <*> decoded
    -- EX
    (redirect, toMem) = unbundle (ex <$> inMem <*> inWb <*> inEx)
    ex mem wb (Just d) = let (target, m) = execute mem wb d in (target, Just m)
    ex _ _ Nothing = (Nothing, Nothing)
-- END-CORE
-- END-COMPONENT

topEntity :: Clock Dom -> Reset Dom ->
  Signal Dom Value -> Signal Dom Value -> (Signal Dom Value, Signal Dom (Value, BitVector 4, Value))
topEntity clk rst = exposeClockResetEnable riscv clk rst enableGen
{-# ANN topEntity (Synthesize {t_name = "riscv_dut",
  t_inputs = [PortName "clk", PortName "reset", PortName "imem_data", PortName "dmem_rdata"],
  t_output = PortProduct "" [PortName "imem_addr",
                             PortProduct "" [PortName "dmem_addr", PortName "dmem_wstrb", PortName "dmem_wdata"]]}) #-}

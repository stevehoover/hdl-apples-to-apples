-- The five-stage RV32I/RV32E pipeline with Zba and Zbb (../SPEC.md) in Clash: a pure function per stage, wired with a
-- register per stage.
-- The register count is the type-level parameter n (Index n register numbers): 32 for RV32I, 16 for RV32E.
{-# LANGUAGE NamedFieldPuns, RecordWildCards #-}
module Riscv where

-- BEGIN-COMPONENT
import Clash.Prelude hiding (And, Xor)
import Data.Maybe (fromMaybe, isJust)
-- END-COMPONENT

createDomain vSystem{vName="Dom", vResetKind=Synchronous}

-- BEGIN-COMPONENT
-- BEGIN-CORE
type Value = BitVector 32
type Reg n = Index n

data AluOp = Add | Sub | Sll | Slt | Sltu | Xor | Srl | Sra | Or | And
           | Sh1add | Sh2add | Sh3add                                    -- Zba
           | Andn | Orn | Xnor | Clz | Ctz | Cpop | Max | Maxu | Min | Minu -- Zbb
           | SextB | SextH | ZextH | Rol | Ror | OrcB | Rev8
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
data Decoded n = Decoded {pc :: Value, op :: Op, imm :: Value, rd, rs1, rs2 :: Reg n, val1, val2 :: Value}
  deriving (Generic, NFDataX)

data Access = NoAccess | Ld Size Bool | St Size Value
  deriving (Generic, NFDataX)

-- In MEM: rd, the result (ALU result, link address or memory address) and the access.
type InMem n = (Reg n, Value, Access)
-- In WB: rd and the value to write.
type InWb n = (Reg n, Value)

decode :: KnownNat n => (Reg n -> Value) -> (Value, Value) -> Decoded n
decode readReg (pc, i) = Decoded {pc, op, imm, rd, rs1, rs2, val1 = readReg rs1I, val2 = readReg rs2I}
  where
    f3 = slice d14 d12 i
    f7 = slice d31 d25 i
    reg = unpack . resize  -- Narrowed to the index width (x16-x31 are unspecified for RV32E).
    (rdI, rs1I, rs2I) = (reg (slice d11 d7 i), reg (slice d19 d15 i), reg (slice d24 d20 i))
    immI = signExtend (slice d31 d20 i)
    immS = signExtend (slice d31 d25 i ++# slice d11 d7 i)
    immB = signExtend (slice d31 d31 i ++# slice d7 d7 i ++# slice d30 d25 i ++# slice d11 d8 i ++# (0 :: BitVector 1))
    immJ = signExtend (slice d31 d31 i ++# slice d19 d12 i ++# slice d20 d20 i ++# slice d30 d21 i ++# (0 :: BitVector 1))
    immU = slice d31 d12 i ++# 0
    size = case slice d13 d12 i of 0 -> Byte; 1 -> Half; _ -> Full
    (op, imm, rd, rs1, rs2) = case slice d6 d0 i of
      0b0110011 -> (Alu (aluOp f7) False, 0, rdI, rs1I, rs2I)
      0b0010011 -> (Alu (aluOp (if f3 == 1 || f3 == 5 then f7 else 0)) True, immI, rdI, rs1I, 0)  -- Shifts' funct7.
      0b0000011 -> (Load size (testBit i 14), immI, rdI, rs1I, 0)
      0b0100011 -> (Store size, immS, 0, rs1I, rs2I)
      0b1100011 -> (Branch cond, immB, 0, rs1I, rs2I)
      0b1101111 -> (Jal, immJ, rdI, 0, 0)
      0b1100111 -> (Jalr, immI, rdI, rs1I, 0)
      0b0110111 -> (Lui, immU, rdI, 0, 0)
      0b0010111 -> (Auipc, immU, rdI, 0, 0)
      _ -> (Nop, 0, 0, 0, 0)
    -- From funct7 and funct3 (OP-IMM's unary Zbb instructions by the rs2 field: clz, ctz, cpop, sext.b, sext.h).
    aluOp funct7 = case (funct7, f3) of
      (0b0100000, 0) -> Sub
      (0b0100000, 4) -> Xnor
      (0b0100000, 5) -> Sra
      (0b0100000, 6) -> Orn
      (0b0100000, 7) -> Andn
      (0b0010000, 2) -> Sh1add
      (0b0010000, 4) -> Sh2add
      (0b0010000, 6) -> Sh3add
      (0b0000101, 4) -> Min
      (0b0000101, 5) -> Minu
      (0b0000101, 6) -> Max
      (0b0000101, 7) -> Maxu
      (0b0000100, 4) -> ZextH
      (0b0110000, 1) | testBit i 5 -> Rol  -- OP, else OP-IMM:
                     | otherwise -> case slice d22 d20 i of 0 -> Clz; 1 -> Ctz; 2 -> Cpop; 4 -> SextB; _ -> SextH
      (0b0110000, 5) -> Ror
      (0b0010100, 5) -> OrcB
      (0b0110100, 5) -> Rev8
      (_, 0) -> Add
      (_, 1) -> Sll
      (_, 2) -> Slt
      (_, 3) -> Sltu
      (_, 4) -> Xor
      (_, 5) -> Srl
      (_, 6) -> Or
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
  Sh1add -> (a `shiftL` 1) + b
  Sh2add -> (a `shiftL` 2) + b
  Sh3add -> (a `shiftL` 3) + b
  Andn -> a .&. complement b
  Orn -> a .|. complement b
  Xnor -> complement (a `xor` b)
  Clz -> fromIntegral (countLeadingZeros a)
  Ctz -> fromIntegral (countTrailingZeros a)
  Cpop -> fromIntegral (popCount a)
  Max -> pack (max (signed a) (signed b))
  Maxu -> max a b
  Min -> pack (min (signed a) (signed b))
  Minu -> min a b
  SextB -> widen False (slice d7 d0 a)
  SextH -> widen False (slice d15 d0 a)
  ZextH -> widen True (slice d15 d0 a)
  Rol -> a `rotateL` sh
  Ror -> a `rotateR` sh
  OrcB -> pack (map (\b8 -> if b8 == 0 then 0 else maxBound) (bytes a) :: Vec 4 (BitVector 8))
  Rev8 -> pack (reverse (bytes a))
  where
    sh = fromEnum (slice d4 d0 b)
    bytes = unpack :: Value -> Vec 4 (BitVector 8)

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

-- EX, given the instruction in WB to forward from: the redirect target, if any (taken from MEM), and the instruction
-- for MEM.
execute :: KnownNat n => Maybe (InWb n) -> Decoded n -> (Maybe Value, InMem n)
execute wb Decoded{..} = case op of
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
    a = forwarded wb rs1 val1
    b = forwarded wb rs2 val2
    target = pc + imm
    link = pc + 4

-- A source operand: from the instruction in WB, else as read in ID.
forwarded :: KnownNat n => Maybe (InWb n) -> Reg n -> Value -> Value
forwarded wb r v
  | Just (rd, x) <- wb, rd == r && r /= 0 = x
  | otherwise = v

-- The register file read in ID, which sees the value WB is writing.
readReg :: KnownNat n => Vec n Value -> Maybe (InWb n) -> Reg n -> Value
readReg regs wb r
  | r == 0 = 0
  | Just (rd, v) <- wb, rd == r = v
  | otherwise = regs !! r

-- The instruction in ID reads the result of the one in EX (forwarded only once it is in WB).
dependsOnEx :: KnownNat n => Maybe (Decoded n) -> Maybe (Decoded n) -> Bool
dependsOnEx (Just Decoded{rd}) (Just d) = rd /= 0 && (rd == rs1 d || rd == rs2 d)
dependsOnEx _ _ = False

-- MEM's data-memory port: (address, byte strobes, write data).
dmemPort :: Maybe (InMem n) -> (Value, BitVector 4, Value)
dmemPort mem = case mem of
  Just (_, addr, St size v) -> case size of
    Byte -> (addr, 0b0001 `shiftL` lane addr, pack (repeat (slice d7 d0 v) :: Vec 4 (BitVector 8)))
    Half -> (addr, 0b0011 `shiftL` lane addr, pack (repeat (slice d15 d0 v) :: Vec 2 (BitVector 16)))
    Full -> (addr, 0b1111, v)
  Just (_, addr, _) -> (addr, 0, undefined)
  Nothing -> (undefined, 0, undefined)

-- MEM holds a load or store, which completes in a cycle in which the data memory is ready.
accessing :: Maybe (InMem n) -> Bool
accessing (Just (_, _, NoAccess)) = False
accessing mem = isJust mem

lane :: Value -> Int
lane addr = fromEnum (slice d1 d0 addr)

-- MEM: the value to write back, given the data memory's read data.
memory :: Value -> InMem n -> InWb n
memory rdata (rd, result, access) = (rd, value access)
  where
    word = rdata `shiftR` (8 * lane result)
    value (Ld Byte unsigned) = widen unsigned (slice d7 d0 word)
    value (Ld Half unsigned) = widen unsigned (slice d15 d0 word)
    value (Ld Full _) = word
    value _ = result

widen :: forall n. KnownNat n => Bool -> BitVector n -> Value
widen unsigned x = if unsigned then resize x else pack (resize (unpack x :: Signed n))

writeReg :: KnownNat n => Maybe (InWb n) -> Vec n Value -> Vec n Value
writeReg (Just (rd, v)) regs | rd /= 0 = replace rd v regs
writeReg _ regs = regs
-- END-CORE

-- The core with n registers (d32: RV32I; d16: RV32E; Haskell arguments have no defaults):
-- (imem_data, dmem_rdata, dmem_ready) -> (imem_addr, (dmem_addr, dmem_wstrb, dmem_wdata))
riscv :: (HiddenClockResetEnable dom, KnownNat n) =>
  SNat n -> Signal dom Value -> Signal dom Value -> Signal dom Bool ->
  (Signal dom Value, Signal dom (Value, BitVector 4, Value))
riscv nregs imemData dmemRdata dmemReady = (pc, dmemPort <$> inMem)
  where
    -- BEGIN-CORE
    -- Pipeline registers, named for the stage they feed (Nothing: a bubble). All hold unless the pipeline advances (it
    -- doesn't while MEM waits for the data memory). IF and ID hold on a stall, but a redirect (by the jump in MEM,
    -- decided in EX) takes precedence, squashing IF, ID and EX.
    advance = dmemReady .||. not . accessing <$> inMem
    fetch = advance .&&. (redirecting .||. not <$> stall)
    pc = regEn 0 fetch (fromMaybe <$> pc + 4 <*> redirect)
    redirecting = isJust <$> redirect
    idValid = regEn False fetch (not <$> redirecting)
    idPayload = delayEn undefined (advance .&&. not <$> (stall .||. redirecting)) (bundle (pc, imemData))
    inId = mux idValid (Just <$> idPayload) (pure Nothing)
    inEx = regEn Nothing advance (mux (isJust <$> redirect .||. stall) (pure Nothing) decoded)
    redirect = regEn Nothing advance (mux redirecting (pure Nothing) exRedirect)
    inMem = regEn Nothing advance (mux redirecting (pure Nothing) toMem)
    inWb = regEn Nothing advance (fmap . memory <$> dmemRdata <*> inMem)
    regs = delay (replicate nregs undefined) (writeReg <$> inWb <*> regs)
    -- ID
    decoded = fmap . decode <$> (readReg <$> regs <*> inWb) <*> inId
    stall = dependsOnEx <$> inEx <*> decoded
    -- EX
    (exRedirect, toMem) = unbundle (ex <$> inWb <*> inEx)
    ex wb (Just d) = let (target, m) = execute wb d in (target, Just m)
    ex _ Nothing = (Nothing, Nothing)
-- END-CORE
-- END-COMPONENT

topEntity :: Clock Dom -> Reset Dom -> Signal Dom Value -> Signal Dom Value -> Signal Dom Bool ->
  (Signal Dom Value, Signal Dom (Value, BitVector 4, Value))
topEntity clk rst = exposeClockResetEnable (riscv d16) clk rst enableGen
{-# ANN topEntity (Synthesize {t_name = "riscv_dut",
  t_inputs = [PortName "clk", PortName "reset", PortName "imem_data", PortName "dmem_rdata",
              PortName "dmem_ready"],
  t_output = PortProduct "" [PortName "imem_addr",
                             PortProduct "" [PortName "dmem_addr", PortName "dmem_wstrb", PortName "dmem_wdata"]]}) #-}

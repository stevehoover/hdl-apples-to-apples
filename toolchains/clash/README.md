# Clash

[Clash](https://clash-lang.org) is a functional HDL: hardware is described as ordinary Haskell functions over
`Signal`s, and the Clash compiler (a GHC frontend plus its own normalizer) turns `topEntity` into
Verilog/SystemVerilog/VHDL. Designs can be simulated as Haskell. BSD-2 licensed, mature (since ~2010; QBayLogic
offers commercial support). Here: Clash 1.10.4 on GHC 9.10.3.

## Install

`install.sh` downloads a pinned `ghcup` binary into `tools/.ghcup` (via `GHCUP_INSTALL_BASE_PREFIX`), installs
GHC 9.10.3 and cabal 3.14.2.0 with it, then builds `exe:clash` in `project/` (a tiny cabal project whose `clash`
executable just calls `Clash.Main.defaultMain`). This is the layout of Clash's starter project; the project
also provides the packages designs import (clash-prelude and the ghc-typelits plugins).

- No sudo or system Haskell. Prerequisites: curl, a C toolchain, and the usual libs GHC's bindist needs
  (libgmp, libffi, libtinfo/ncurses, present on Ubuntu 24.04).
- ~12 minutes on 12 cores (under load), almost all of it cabal compiling ~130 dependencies (clash-lib and
  clash-ghc are the slow ones). Downloads: GHC bindist ~200 MB, cabal ~10 MB, Hackage index and sources.
- Disk: `tools/.ghcup` 2.9 GB (GHC), `tools/cabal` 1.7 GB (package store, index), `project/dist-newstyle`
  150 MB.
- `cabal update` would take the latest Hackage index, so `project/cabal.project` pins `index-state` for
  reproducible dependency versions. GHC version: pick one in clash-ghc's `tested-with` (9.6–9.12 for 1.10.4);
  ghcup's "recommended" GHC may be newer than Clash supports.
- `CABAL_DIR` (set in `bin/env`) keeps cabal's store and config under `tools/`.

## Use

`build.sh` runs the built `clash` executable directly (`cabal list-bin clash`; `cabal run` re-resolves the plan
on every call, adding seconds), with `GHC_ENVIRONMENT` pointed at the project's `.ghc.environment.*` file
(`write-ghc-environment-files: always`) so the design's `import Clash.Prelude` resolves:

```
clash --verilog -i<src_dir> -outputdir <work> -fclash-hdldir <work>/hdl <src_dir>/Ring.hs
```

Output goes to `<hdldir>/<Module>.<topEntity>/<name>.v` (plus a manifest), so `build.sh` copies just the `.v`.

- The `clash` executable enables Clash's default extensions (DataKinds, TypeOperators, NoImplicitPrelude, ...),
  so the source needs no `LANGUAGE` pragmas; a cabal *library* with Clash code would have to list them. Record
  conveniences (`RecordWildCards`, `NamedFieldPuns`) aren't among them, so the riscv design adds a pragma.
- `Clash.Prelude` exports names a CPU naturally uses: `And` and `Xor` (`Data.Bits` newtypes), `forward`
  (`Clash.Signal.Delayed`), `extend` (`Resize`). Defining your own gives "Ambiguous occurrence" errors at each use;
  `import Clash.Prelude hiding (And, Xor)` or rename. Likewise a UART's `Parity` type and `parity` field
  (`Clash.Class.Parity`).
- FIFOs: clash-prelude has none for one clock (`asyncFIFOSynchronizer` is dual-clock, with flags lagging through
  synchronizers; FIFOs are in the separate clash-cores package). A small one is a few lines over `asyncRam`
  (combinational read, no reset) with read/write pointers (the uart design).
- `fromIntegral` from a `BitVector` to `Int` (e.g. a shift amount) goes through `Integer`, and Clash warns
  "Dubious primitive instantiation for integerToInt#"; `fromEnum` converts directly.
- Domains: `System` uses an *asynchronous* reset. For the spec's synchronous reset, the design declares its own
  domain: `createDomain vSystem{vName="Dom", vResetKind=Synchronous}`.
- Port names come from a `Synthesize` annotation on `topEntity`; without one, ports are `clk`, `rst`, `en`,
  `eta`, `result`... Products of signals and signals of tuples both flatten with (nested) `PortProduct ""`:
  riscv's `(Signal dom Value, Signal dom (Value, BitVector 4, Value))` gives four named output ports.
- Port names can instead live in the types: `"clk_i" ::: Clock Dom` arguments, tuple elements and record fields
  like `valid :: "valid_o" ::: Bool`, from which `makeTopEntityWithName 'f "name"` (`Clash.Annotations.TH`)
  derives the `Synthesize` annotation; a record or tuple argument or result becomes one port per field, and a named
  one (`"dqt_cfg" ::: Stream`, `"rx" ::: Signal Dom ("valid" ::: Bool, ...)`) prefixes its fields' names
  (`dqt_cfg_valid_o`, `rx_valid`). No `topEntity` is needed, and unused inputs keep their ports. The designs'
  components take hidden clocks (`HiddenClockResetEnable dom`) and use any domain; the module tier is such a
  function, with `withClockResetEnable` and the synchronous-reset domain.
- The labels must be spelled out in the function's own signature: behind a type synonym (`type Module w = "clk_i"
  ::: Clock Dom -> ...`), makeTopEntityWithName warns "Type application with non ConT head" and the ports get
  default names (`clk`, `eta_0`) or the wrong labels. A record with a type parameter (`In w`, its fields `Signed w`)
  is fine. Several `makeTopEntityWithName`s in one source give several modules (jpeg-idct's two IDCTs from one
  polymorphic function), each elaborated and flattened separately.
- A `Vec` or `Maybe` port is one packed bus (element 0 in the most significant bits; a `Maybe` as
  `{isJust, fields...}`), so flat ports with element i in the ith field from the LSB are `reverse . unpack` and
  `pack . reverse` of `BitVector` ports, and `Maybe`s split by `isJust`/`fromJustX` (which keeps the payload `x`
  for `Nothing`, as packing the `Maybe` did) and join by `mux valid (Just <$> x) (pure Nothing)` (the ring, uart).
- Haskell names become Verilog net names unescaped, even SystemVerilog keywords: a binding named `byte` gives
  `wire [7:0] byte;`, which slang and Verilator reject (likewise `new`). Rename the binding.
- Fields of a packed register (a tuple or `Vec` of operands with hold-by-`fromMaybe` feedback) keep their declared
  width through yosys: jpeg-idct's 12-bit cosines held as `Signed 32` gave five 32x32 multipliers, on which the
  flow's ABC (`&fraig -x`) ran for over 30 minutes. Type such operands at their width (`Signed 13`) and multiply
  with `mul` and `truncateB`, which keeps the 32-bit wraparound.
- `rotateRight` takes the vector first (`rotateRight v 1`), unlike `shiftR`-style partial application.
- `countLeadingZeros`, `countTrailingZeros` and `popCount` on a `BitVector` synthesize (riscv-change's Zbb), but
  return `Int`, so `fromIntegral` leaves 64-bit nets in the Verilog for synthesis to trim. A `map` whose lambda
  returns only literals (`\b -> if b == 0 then 0 else maxBound`) has an ambiguous element type: annotate the `Vec`.
- One `Enable` for a whole pipeline (a stall that holds every stage, riscv-change's `dmem_ready`): `andEnable` scopes
  the hidden enable over an expression, not a `where` block's bindings, so the riscv core passes `regEn ... advance`
  to each register instead.
- Backquoted `shiftR` is `infixl 8`, tighter than `*`: ``c * k `shiftR` 12`` is ``c * (k `shiftR` 12)``
  (jpeg-output's color conversion; it compiled and simulated wrong). Parenthesize.
- `build.sh` compiles every top-level `.hs` as a design, and Clash rejects a module without a top entity, so a
  shared module (jpeg-idct2d's copy of the 1-D IDCT) goes in a subdirectory (`Lib/JpegIdct.hs`, `module
  Lib.JpegIdct`), found through `-i`.
  A multi-module design (jpeg-decoder) puts its stages in `Jpeg/*.hs` (`module Jpeg.Input`, ...), and qualified
  imports (`import qualified Jpeg.Input as Input`) keep reused designs' same-named records and fields (`In`, `Out`,
  `imgStart`) apart. To check one stage alone, a scratch module (outside the design) can give it a top entity with
  `{-# ANN f (defSyn "name") #-}` and `{-# OPAQUE f #-}`: `makeTopEntityWithName` needs every argument labeled.
- Template Haskell's stage restriction: a splice (`$(listToVecTH (codes bits huffval))`) can only call functions from
  other modules, so jpeg-decoder's Huffman code builder is its own module (`Jpeg/Huffman.hs`), spliced in `Jpeg/Dht.hs`.
- The hidden reset as a `Bool` (to gate a RAM write with it, as SystemVerilog's write in a reset's `else`):
  `unsafeToActiveHigh hasReset`.
- A record port whose fields have no `:::` labels stays one packed port (jpeg-output's `"inport_id_i" ::: BlockId`,
  first field in the MSBs); labeled fields become ports of their own.
- Synchronous-read memories: `blockRamU NoClearOnReset n rdAddr write` (no initial contents, read every cycle).
  `blockRam`'s hidden enable gates the write as well as the read register, so a read held while idle (jpeg-idct2d's
  block buffers) is an `asyncRam` read into a `delayEn` register instead.
- Equal expressions are one value: jpeg-output's chroma buffer has `rdPtr` and `pix` both `counter flush advance`
  (8 bits there), and Clash emits one register where SystemVerilog keeps two (16 fewer flops in all).
- More hidden hold paths (below): an expression the next state also computes is one shared mux net (jpeg-idct2d's
  read-ahead `if active then pos + 1 else pos`, written instead as `pos + (if active then 1 else 0)`); and in
  `case phase of ...; _ -> phase` GHC substitutes the known constructor for `phase` in each alternative, so a 2-bit
  state register gets constants rather than its own value, and no enable (left as is there). A next-state function
  returning `Maybe` (`Nothing` holds) into `regMaybe` keeps the enable (jpeg-decoder's McuProc).
- One function applied in several alternatives becomes one shared application: jpeg-idct's `finish`, with
  `update which` in two guards, gives one `imap` for both, so each result register is enabled in both guards' cycles
  and reloads itself in the other's. Its D input then isn't the shifted sum alone, so Yosys can't merge the
  sign-extension flops (as it does SystemVerilog's), nor, in jpeg-idct2d, the transpose memory's bits behind them
  (1,408 flops: 540,000 µm² against SystemVerilog's 457,000). Deciding each element separately
  (`imap (\i r -> ...)` with the guards inside) fixed it (466,000).
- Register enables (hence clock gates) come from Yosys finding a hold path through the next-state mux tree, and
  it doesn't look through a mux whose output also feeds other logic. Clash code taps those muxes easily, and the
  uart lost enables in each of these ways (power_cg 0.341 -> 0.252 mW, SystemVerilog's, once all were fixed):
  - A Mealy output computed from the next state (`txLine cfg s'`): compute it per case, from the current state
    (the transmitter's line changes only when a bit starts, so it's a `Maybe Bit` into a `regMaybe`).
  - A `case` on the next state (`case step cfg pos of Pos slot 9 -> ...`): decide on the current state, keeping
    the position of the next tick, as SystemVerilog's `rx_sub` does.
  - One constructor value shared by several alternatives (a `where`-bound `continue d' perr'`, or a guard that
    falls through to a default alternative, which Clash duplicates as one shared net): build one constructor
    (`Rx (not ends) (step cfg pos) recent' d' perr'`) from per-field updates (`d' = case slot of ...`).
  - A sum-type state whose idle constructor has no payload (`RxIdle | Receiving ...`) leaves the payload `x` in
    idle, which reaches the data logic rather than holding: a product with a busy flag (`Rx Bool Pos ...`) holds.
  Separately, `replaceBit i v d` gives each bit its own enable (and clock gate), unlike SystemVerilog's
  `rx_d[rx_bit] <= vote`; `` d .|. zeroExtend (pack v) `shiftL` fromEnum i `` (cleared at the start) gives one.
- Output is Verilog-2001 with generate loops per Vec operation (`map`, `zipWith`, `imap`), generated names like
  `c$app_arg_1`, and explicit `x` for undefined bits (e.g. `Nothing`'s payload, the payload's reset value).
  `` `timescale 100fs/100fs`` is emitted per file. Readable with effort; signal names don't survive.
- Area: with a `Maybe` output per stop (`case fromRing <|> fromNode of Just p | dest p == addr -> (Nothing, Just
  (payload p), ...)`), the ring was ~35% larger than the SystemVerilog version (same 76 flops): Clash's normalizer
  applies case-of-case, giving nested selections with separate destination compares for the ring and local
  packets and `x` legs for the `Nothing` alternatives, which Yosys's generic synth turns into AND/NAND trees (~600
  gates vs 72 `$_MUX_` for SV) rather than sharing one mux. `-fclash-aggressive-x-optimization` doesn't change it,
  nor do Yosys `opt -mux_undef` variants. Outputs as `(exits, payload)` pairs, as SV's valid and data (the base
  now), give 243 cells, 2771.4 µm², 2.50 ns (SystemVerilog: 167, 2434.8, 1.47); the rest is the ring register's
  `Maybe` (below).
- **`@valid-bit`** tests that: the same ring with `(Bool, Packet)` instead of `Maybe Packet`, valid bits in a
  `register (repeat False)` and packets in a reset-less `delay (repeat undefined)`, gives 168 cells, 2448.6 µm²,
  1.43 ns. Registering `(Bool, Packet)` pairs with one `register (repeat (False, undefined))` gives 240 cells: the
  `x` reset value of the payload costs ~70 more (Yosys gates the data with reset rather than treating it as
  don't-care), and `Maybe`'s `x` payloads in the logic the remaining ~130 (measured with `Maybe` outputs).
- **`@generic`** has no type signatures on `stop` and `ring` (packets are `(dest, payload)` tuples): GHC infers
  `ring :: (HiddenClockResetEnable dom, KnownNat n, NFDataX a) => Signal dom (Vec n (Maybe (Index n, a))) -> ...`,
  polymorphic in the payload and N (check with `-Wmissing-signatures`); only the module tier's `ringDut` fixes the types. Same
  netlist as the base; core tokens drop from 157 to 109, mostly the signatures and the `Packet` type.
- **Clock gating** (`@low-power`): Clash 1.x has no gated clocks (1.0 removed them: "the clock wasn't actually
  gated, but implemented as an enable line"); registers have enables, from the domain's hidden `Enable` (narrowed
  for a component with `andEnable`) or `regEn`. `autoReg` (a drop-in for `register`; `deriveAutoReg ''Packet` for
  the record) splits a `Maybe` into a valid-bit register and a payload register enabled by `isJust`, so the variant
  differs from the base in two lines. No clock gates are emitted; with Yosys `clockgate` ("tool-gated") it's
  2852.7 µm², 0.342 mW (base 2771.4 µm², 0.499 mW), but untouched by synthesis it's larger than the base (3503.4 µm²,
  0.568 mW), partly because the payload register keeps the reset, with an `x` value (see `@valid-bit`).

## Makerchip integration notes

- **Footprint**: ~4.6 GB (GHC + package store) for a server-side install; impractical to bundle in the VS Code
  extension, but a one-time `ghcup`+cabal install script works per user (12+ minutes). A container image with the
  prebuilt project is the realistic server option; the `clash` executable needs the package db at run time, not
  just a binary.
- **Latency**: ~5 s reported by Clash for this design (GHC typechecking/loading dominates; Clash's own
  normalization and netlisting is ~0.1 s), ~15 s wall clock on a loaded machine. No warm-server mode in
  the CLI; `clashi` (GHCi) can `:verilog` repeatedly with modules loaded, which would make a fast persistent
  compile service.
- **Arbitrary code execution**: compiling runs user Haskell at compile time (Template Haskell; `createDomain`
  is TH, and plugins), with full IO. Sandbox compiles (container, no network, resource limits).
- **Errors**: GHC type errors are precise but verbose (the classic type-level-Nat messages with `KnownNat`
  constraints); source locations are file:line:col, so they map back to the editor. Generated Verilog carries no
  source line mapping, so waveform signals (`c$app_arg_*`) are hard to relate to the source; Clash simulation in
  Haskell (`sampleN`) is the native debug path.
- **Multi-file/libraries**: Haskell modules via `-i` paths; third-party libraries need to be in the package
  environment (i.e. added to `project/a2a-clash.cabal` and built), not fetched per design.

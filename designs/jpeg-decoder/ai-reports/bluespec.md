# jpeg-decoder in Bluespec

## What was built

`designs/jpeg-decoder/bluespec/`: the whole decoder, `jpeg_core`, in Bluespec SystemVerilog: nine packages, one per
stage as in the SV reference, and one `(* synthesize *)` module, `jpeg_core` (in `JpegCore.bsv`), so bsc emits a
single Verilog module with every sub-block inlined (plus the library's `BRAM2.v` and `ResetInverter.v`). No adapter, no
build changes.

- `JpegCore.bsv` (new): `mkJpegCore`, the component, and the drop-in wrapper `jpeg_core` (attributes for the port
  names, `invertCurrentReset` for the active-high reset, as in the reused designs). Its interface reuses jpeg-input's
  `WordIn` as its `inport` subinterface (which gives exactly `inport_valid_i` ... `inport_accept_o`) and forwards the
  output stage's methods.
- `JpegBitBuffer.bsv`, `JpegDht.bsv`, `JpegMcuProc.bsv` (`mkMcuProc` and `mkMcuId`), `JpegDqt.bsv` (new): the entropy
  decoding.
- `JpegInput.bsv`, `JpegIdct2d.bsv` + `JpegIdct.bsv`, `JpegOutput.bsv`: the jpeg-input, jpeg-idct2d and jpeg-output
  designs, copied.

The new stages are composed the way BSV favors: each takes the interfaces it reads and calls as module arguments,
and its own rules call them, so the stages connect themselves. `mkBitBuffer(img, parser.data)` accepts from
jpeg-input's scan-byte stream; `mkMcuProc(img, bits, dht, dqt.in)` (an `Empty` module) pops the bit buffer, calls the
Huffman lookup and puts coefficients into the dequantizer's `CoeffSink` (`put(Coeff)`, `eob`, and `blkSpace` back);
`mkDqt(img, parser.dqt_cfg, idct.inport_accept_o)` takes the DQT stream and the IDCT's readiness as a dynamic module
argument. Enables are method calls (`if (state == Output) bits.pop(width + size)`), carried to the callee's rule by a
`PulseWire`/`RWire`/`DWire`. The image fields go everywhere as jpeg-input's `ImageOut` interface. The reused designs,
whose methods take all their inputs every cycle, are driven by one connecting rule in `mkJpegCore`. bsc schedules it
all (method wires ordering the rules) with no conflict or urgency warnings; the only warnings are the expected G0046
(reset lost at the wrapper boundary), as in the reused designs.

## Reuse

The reused designs' logic is unchanged (each file's header says so). Changes for composition only:

- The drop-in wrappers (`jpeg_input`, `jpeg_idct`, `jpeg_output`) and their `import Clocks` are left out: only
  `jpeg_core` is synthesized.
- `JpegInput.bsv` gains an `export` list (its interfaces and `mkJpegInput`): its parser's `Kind` and `Mode` types
  would otherwise clash with jpeg-output's `Kind` (block kinds) and `Mode` in packages importing both, and BSV has no
  selective import. The new stages use jpeg-output's `Kind`, `Mode` and `BlockId`; jpeg-input's `img.mode_o`
  (`Bit#(2)`) is `unpack`ed to it.
- Markers, as in the SV reference: each reused module's interface (interface declarations, module header, argument
  wires and methods) is now stitching inside the core. `JpegIdct.bsv` is verbatim (already marked so by jpeg-idct2d).

## Huffman tables

Generated at elaboration from T.81 Annex K's BITS and HUFFVAL, with the SV's compact listing (HUFFVAL as hex literals,
the AC tables' 16-bit codes' symbols left out). `huffman(bits, huffval, in)` is an ordinary BSV function evaluated by
bsc's elaborator: `Integer` loops walk the lengths (each length's first code the previous length's next, doubled),
HUFFVAL becomes a `List` of bytes (`unpack` to a `Vector`, `toList`), extended with every other run/size symbol
(`List::filter` over 0-255), and each code contributes `if (in >> (16 - len) == code) found = (len, symbol)`, i.e. a
compare per code into a mux chain (prefix-free, so at most one matches; none gives 0). `standard(t, in)` holds the four
tables' BITS/HUFFVAL and selects by table; `mkDht` registers its result a cycle after the request, as SV's
`jpeg_dht`. Checked exhaustively against the original's `jpeg_dht_std_{y,cx}_{dc,ac}` (4 x 65,536 inputs, a scratch
Verilator bench on a scratch `(* synthesize *)` wrapper of `standard`): 0 mismatches, and 180,220 with the tables
deliberately swapped (the bench detects errors); scratch deleted.

## Stitching

3,902 of 12,102 core tokens (SV: 3,873 of 11,975). By file: `JpegCore.bsv` 364 (SV `jpeg_core.sv`: 1,216), the new
stages 505 (bit buffer 71, tables 117, Huffman decoding 139, dequantizer 178; SV 956), the reused designs 3,033 (input
565, 2-D IDCT 1,422, output 1,046; SV 1,701). Composition by module arguments is what makes the top and the new stages
cheap: no signal is declared just to connect two stages, the new stages' "ports" are only their interface types'
methods, and the top is six instantiations and a connecting rule for the reused designs. What costs is BSV's interface
idiom in the reused designs: each input is an `Action` method argument carried to the rules by a wire declared for it,
and each output a method, so their interfaces are stated three times (interface type, wires, methods), and as
sub-blocks that is all stitching (jpeg-idct2d's and jpeg-output's internal sub-blocks too).

## Memories and library code

- The DQT tables are bsc's `BRAMCore` (`mkBRAMCore2(256, False)`, `BRAM2.v`), as the reused designs' RAMs: written by
  port A, read by port B with the coefficient (its registered output is SV's `entry1`: read only when a coefficient
  comes, held otherwise). Its instantiation is stitching; the `put` calls are logic. Port A's read register and port
  B's write path are unused (pruned by synthesis).
- The bit buffer's eight bytes are a `Vector` of `mkRegU` registers, written a byte at a time at the write pointer and
  read combinationally at five addresses, as SV's array.
- Library code is only the reused designs' (jpeg-idct2d's id FIFO, jpeg-output's `mkDropFifo`).

## Deviations from the SV reference

None in behavior or registers. Counting the register bits bsc declares per stage, the new stages match SV's flops
exactly: bit buffer 84, Huffman lookup 14, Huffman decoding with ids 191, dequantizer 122 plus the DQT RAM's 8-bit
read register (SV's `entry1`) and its 2,048 bits. Details:

- Coefficients are `Int#(16)` (the IDCT's input type), and the dequantizer's stage registers are a `Coeff` struct
  (data, position, block id), the same bits as SV's separate registers, loaded under the same conditions.
- Stage outputs that SV drives as ports are method calls here (the coefficient's `put` when valid, `eob`, the bit
  buffer's `pop` with a `DWire` defaulting to 0, the lookup request): same enables and values.
- Several always-firing rules that each read state another writes would conflict, so the Huffman decoder's sequence,
  coefficient index, lookup registers and coefficient share one rule (`decode`), and `mkMcuId`'s kind and position
  one rule, as jpeg-input's parser does.

## Difficulties and tool problems

Few: after two type errors (`{yCount[15:2], 1'b0}` is 15 bits, and BSV doesn't extend a concatenation to its 16-bit
target; `Vector::unpack` doesn't exist, `unpack` being the Prelude's) it built and passed on the first
simulation (`Sim=PASS`, 143,877 cycles). Local names can't repeat their module's method names (T0011: `valid` and
`width` registers renamed). The name clash between reused packages, and composition by module arguments, are recorded
in the toolchain README. A build takes about 10 s.

## Recorded results

`bin/compare jpeg-decoder bluespec` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | bluespec | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 12,102 / 3,902 / 538 / 12,404 / 12,543 | 11,975 / 3,873 / 398 / 12,123 / 12,123 |
| sky130 area (µm²) / flops | 1,318,353 / 30,112 | 1,262,318 / 30,116 |
| Logic depth | 38 | 35 |
| Power / tool-gated power (mW) | 153.985 / 24.2094 | 174.978 / 47.338 |

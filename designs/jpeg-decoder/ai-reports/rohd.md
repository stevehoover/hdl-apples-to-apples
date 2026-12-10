# jpeg-decoder in ROHD

## What was built

`designs/jpeg-decoder/rohd/`: the whole decoder, `jpeg_core`, as a Dart package (`jpeg_decoder`, rohd 0.7.6) whose one
top-level file, `jpeg_core.dart`, holds the top and the `main` that writes `gen/jpeg_core.sv` (all modules in one
file). No adapter, no build changes. The stages are in `lib/` (`build.sh` runs every top-level file's `main`):

- `jpeg_core.dart`: `JpegCore`, a `Module` with `definitionName: 'jpeg_core'` and the host's port names, as the reused
  designs. Its core is all stitching: the stages built in pipeline order, with the signals fed back upstream (scan
  accept, bit pops, lookup results, block space, the IDCT's and output's accepts) declared first and driven after.
- New: `jpeg_bitbuffer.dart` (`JpegBitBuffer`), `jpeg_dht.dart` (`HuffmanTable`, `standardTables`, `JpegDht`),
  `jpeg_dqt.dart` (`JpegDqt`, the zig-zag order computed by a Dart comprehension) and `jpeg_mcu_proc.dart` (`McuId`
  and `JpegMcuProc`, whose sequence is a `FiniteStateMachine` over a `McuState` enum, as jpeg-input's parser is).
  Each is a `Module` with the SV reference's ports (and names), plus a getter per output.
- Reused: `jpeg_input.dart`, `jpeg_idct.dart` + `idct_1d.dart`, `jpeg_output.dart` (jpeg-input, jpeg-idct2d,
  jpeg-output), and `memory.dart`, their shared RAM builder.

The hierarchy is the SV reference's (McuId inside JpegMcuProc, JpegDht beside it); only the Huffman table is a Dart
object generating logic inline rather than a module.

## Reuse

The reused designs' logic is unchanged. Changes for composition (each file's header says):

- **Markers**, as in the SV reference: their class headers, constructors and `addInput`/`addOutput` lines, and their
  outputs' wiring (`imgMode <= mode`, `outportWidth <= imgWidth`), are now stitching inside the core.
- **`memory()`**: jpeg-idct2d and jpeg-output each had an identical copy; it now lives once in `lib/memory.dart`,
  imported by both (and by the new bit buffer and dequantizer).
- **Imports and `main`**: their `main`s and `dart:io` imports are dropped (one generator, in the top), and
  jpeg-idct2d's `package:jpeg_idct2d/idct_1d.dart` import is now relative.
- Not changed: jpeg-input and jpeg-output each still define an identical `Mode` enum. Dart libraries clash only where
  both are imported, so the new code imports `Mode` from jpeg-input (`show Mode`) and `Kind`/`kindOf` from
  jpeg-output, and the top imports neither enum.

The top reads the reused modules' outputs by name (`input.output('img_start_o')`; they have no getters) and drives
its own outputs by name, with a loop over `outputs.keys` taking each from the output stage (or, for
`inport_accept_o`, from jpeg-input): ROHD's stand-in for SV's `.*`.

## Huffman tables

Generated at elaboration in Dart from T.81 Annex K's BITS and HUFFVAL, with the SV's compact listing (the AC tables'
HUFFVAL without the 16-bit codes' symbols, which are every other run/size symbol in increasing order). `HuffmanTable`
is a plain Dart class: its constructor completes HUFFVAL with a list comprehension, a `sync*` generator applies Annex
C's code assignment, and `lookup(input)` builds the hardware: one `CaseZ` on the 16 input bits, each code an item
whose pattern is its bits then `z` wildcards (`Const(LogicValue.ofString('01zz...'))`), assigning `{length,
symbol}`, default 0. That is ROHD's native form of a prefix match (an SV `casez`; the original is an if-else chain of
prefix compares, the SV reference a loop of compares): the same function, since the codes are prefix-free. `JpegDht`
registers the selected table's result (`selectIndex` on the 2-bit table number) under the request, as SV. Checked
exhaustively against the original's `jpeg_dht_std_{y,cx}_{dc,ac}` (all 4 x 65,536 inputs through the generated
`jpeg_dht`, in a scratch Verilator bench: 0 mismatches; with the tables deliberately swapped, 229,100), scratch
deleted. In a generic-gate synthesis of `jpeg_dht` alone, the `casez` gives 1,159 cells against SV's 1,023 (an OR of
per-code AND terms, tried as an alternative, gave 1,208).

## Stitching

4,788 of 13,690 core tokens (35%; SV: 3,873 of 11,975, 32%).

| | ROHD | SV |
|---|---|---|
| Top | 608 | 1,216 |
| New stages (bit buffer, DHT, DQT, MCU proc + id) | 250, 172, 507, 756 | 84, 340, 188, 344 |
| Reused (input, 2-D IDCT + 1-D IDCT, output) | 521, 1,151, 823 | 251, 825, 625 |

Connecting is cheap: a sub-module is built by passing its sources to its constructor, so the top's whole pipeline is
six constructor calls with positional arguments, a few `<=` for the feedback signals, and the by-name port loop: half
SV's top, which names every connection. Declaring an interface is what costs: each port is written as a constructor
parameter, as `x = addInput('x', x, width: n)` (ROHD makes ports from the sources it's given, and each needs a string
name), and for an output as `addOutput` plus a getter for the parent to read it by. So the new stages' interfaces
cost two to three times SV's port lists, the same pattern as the reused designs (whose stitching is likewise about
1.4-2 times SV's). The DHT's is smaller than SV's because the table is a Dart object, not a module with ports.
`PairInterface`s could group the stage-to-stage protocols (bits/pop, lookup, coefficients/space), but each is used by
exactly one pair of modules, and the reused modules' flat ports would still need field-by-field wiring.

## Memories and library code

- **Bit buffer**: eight bytes from `memory()`, written on an accepted byte (not during reset or an image start, as
  SV's write sits in the reset's else), read combinationally at five addresses (each a mux tree) and shifted to the
  read pointer's bit.
- **DQT tables**: a 256-byte `memory()`, read into `entry1` under the coefficient's valid: SV's registered read.
- Reused: jpeg-idct2d's banks and id FIFO, jpeg-output's RAMs and `IdFifo`, unchanged.
- **Library code marked** (670 tokens; SV: 398): `memory()` once (176), jpeg-idct2d's inline id FIFO (174) and
  jpeg-output's `IdFifo` (320). ROHD has no memory primitive (ROHD-HCL's `RegisterFile` resets every entry;
  `InferredSram` does one read or write per cycle), so the RAM builder is library code where SV uses arrays. Its
  calls are their RAMs' instantiation, so stitching, as in the reused designs.

## Deviations from the SV reference

None in the microarchitecture. Yosys's flop inference (`proc; opt; memory_map`, per module) matches SV's for every
new module in bits, enables and resets: bit buffer 84 (20 reset), DHT 14 (1), MCU proc 121 (60), MCU id 70 (70),
DQT 2,178 (12). The whole design's flop bits are equal module by module (47,748 by this count); the only differences
are in reused designs and inherited: jpeg-input resets 30 more bits than SV, and jpeg-idct2d has 274 more bits with
an enable (260 in its input buffer, whose written bits are rewritten as whole words). Details:

- An image start clears what SV's does: the bit buffer and McuId use `reset: rst | imgStart`, as SV's `if (rst_i ||
  img_start_i)`; the MCU sequencer's FSM too; the DC predictions use `reset: imgStart` alone (SV clears them only at
  an image start); `first` and the output's `push` reset on `rst_i` only.
- Data registers (lookup width/symbol/rest, coefficient, DC, the DQT pipeline's data) are in reset-less `Sequential`
  blocks under hold conditions.
- A DC prediction is read with `selectIndex` (an out-of-range end-of-image kind reads 0, where SV's 3-entry array
  reads x; never used); the DQT table number likewise (ROHD's default of 0 is exactly SV's `: 2'd0`). The zig-zag
  order is a `cases` of 64 constants (SV indexes a constant packed array): both are logic, no flops.
- The MCU sequencer's `OUTPUT` state is `McuState.emit`, as a local named `output` would shadow `Module.output()`.

## Difficulties and tool problems

None blocking: it built on the first try and passed the testbench on the first run (`Sim=PASS`, 143,877 cycles;
build 5-7 s, mostly Dart's kernel compile). `dart analyze` reports only the reused designs' deprecated `swizzle`
uses. The generated SV is 9,755 lines (every RAM word declared and written in a `case`, each read a tree of
`assign`ed muxes), and sub-module instances are named `unnamed_module_N` (the reused modules' constructors take no
instance name). Toolchain README additions: name clashes between reused libraries, feedback signals and connecting
outputs by name, `CaseZ` for prefix matching.

## Recorded results

`bin/compare jpeg-decoder rohd` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | rohd | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 13,690 / 4,788 / 670 / 14,195 / 14,314 | 11,975 / 3,873 / 398 / 12,123 / 12,123 |
| sky130 area (µm²) / flops | 1,264,027 / 30,113 | 1,262,318 / 30,116 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 177.9745 / 46.8167 | 174.978 / 47.338 |

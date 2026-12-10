# ROHD

[ROHD](https://intel.github.io/rohd-website/) (Rapid Open Hardware Development; Intel; BSD-3-Clause) is a
hardware construction framework embedded in [Dart](https://dart.dev): Dart code builds a netlist of `Module`s and
`Logic` signals (`LogicStructure`/`LogicArray` aggregates, `Interface`/`PairInterface` port groups, `flop`,
`Sequential`/`Combinational` blocks, a `Pipeline` abstraction), which ROHD both simulates natively (an event-driven
simulator in Dart) and emits as SystemVerilog. [ROHD-HCL](https://github.com/intel/rohd-hcl) is its component
library (arithmetic, FIFOs, arbiters, ready/valid interfaces and buffers). Pre-1.0 (0.7.x) and evolving fast
(e.g. typed ports, `TypedLogicArray`, ready/valid contracts in recent releases).

## Install

`install.sh` downloads the pinned Dart SDK release zip (255 MB; 715 MB unpacked) into `tools/dart-sdk` and links
`tools/bin/dart`: ~20 s. The `rohd` (and `rohd_hcl`) versions are pinned per implementation in `pubspec.yaml`
(exact versions) and `pubspec.lock` (the whole transitive set, with hashes); the first build's `dart pub get`
fetches them into the pub cache, `tools/pub-cache` (61 MB: `rohd` depends on `package:test`, which pulls in
`analyzer` and ~50 other packages).

- **`PUB_CACHE`** (default `~/.pub-cache`) must point into `tools/`; `install.sh` and `build.sh` set it to
  `tools/pub-cache` (it belongs in `bin/env`, with the other toolchain homes).
- The Dart CLI writes telemetry settings to `~/.dart-tool` regardless of `PUB_CACHE`; `install.sh` runs
  `dart --disable-analytics` once so builds don't print the first-run analytics notice.
- `dart pub get` writes `.dart_tool/` (package config) and `pubspec.lock` into the package directory, so
  `build.sh` builds a copy in `<out_dir>/work`, with `--enforce-lockfile` (fail rather than re-resolve) and
  `--offline` when the cache is warm.

## Use

```bash
cd designs/ring/rohd && dart pub get                    # Resolve packages (writes .dart_tool/)
dart compile kernel ring.dart -o ring.dill && dart run ring.dill out/gen   # main() writes out/gen/ring.sv
```

- **Dart's run modes and their latency** (ring, this machine, noisy):

  | Command | Time |
  |---|---|
  | `dart run ring.dart` (JIT from source) | 10-12 s |
  | `dart compile kernel` + `dart run ring.dill` (`build.sh`) | 3.8 s + 0.5 s |
  | `dart compile exe` (AOT) + run | 9.6 s + 0.02 s |
  | `dart run -r ring.dart` (resident front-end compiler) | 4.5 s cold, 0.55 s warm, 0.8 s after an edit |

  `dart run x.dart` is slow because the VM's own kernel service compiles the source (ROHD is a large library);
  `dart compile kernel` uses the SDK's AOT-compiled front end. Importing `rohd` alone costs ~2 s of kernel
  compile; `rohd_hcl` (one library exporting everything) adds ~1.3 s.
- The generator is ordinary Dart: construct the top `Module`, `await build()`, then `dumpSystemVerilog()` (or
  `SystemVerilogService` for per-module files). `definitionName` sets the SV module name (default: the Dart class
  name); as a constructor argument (`required super.definitionName`), it names each specialization of a
  parameterized class (`designs/jpeg-idct/rohd`). Arithmetic keeps the operands' width (wrapping; `*` too).
- Ports: interface ports are named by `addPairInterfacePorts(..., uniquify:)` (here `in0_valid`, `in0_ready`,
  `out0_data`). A `LogicStructure` port becomes one packed vector (`in0_packet [17:0]`, first element in the LSBs).
  The flat `<design>_dut` is a wrapper module (`RingDut`) that drives the interfaces' fields from slices of its ports
  (`inp[i].data.dest <= inDest.getRange(2 * i, 2 * i + 2)`) and packs outputs with `rswizzle()` (element 0 in the
  LSBs). `addInput`/`addOutput` names are kept exactly, and the clock and
  reset are ordinary inputs given to `Sequential`/`flop`, so a drop-in module (`designs/jpeg-input*/rohd`) needs no
  adapter: `definitionName: 'jpeg_input'` and ports named `clk_i`, `rst_i`, etc. Inputs are added from sources
  passed to the constructor, so `main` builds a `Logic(width: ...)` per input (widths stated twice); outputs no
  logic drives must be tied (`out <= Const(0, width: 8)`), or they're left unassigned.
- Output is correct but verbose (158 lines here): structure fields are sliced into and out of packed vectors with
  many `assign`s, a `mux` of two `LogicStructure`s becomes a separate module (`Mux_S2_L2_L16`), unnamed
  intermediates get generated names (`_q_0`, `d0_1`), and every `assign` carries a comment naming the ROHD operation
  (`// and_`), not a Dart source location. A header comment holds the generation timestamp, so output differs
  between identical builds.
- Gotchas:
  - A `LogicStructure` subclass must override `clone` to return its own type: ports, `flop` and `mux` clone their
    operands, and ROHD checks that the clone preserved the type and shape.
  - Signal width mismatches (`<=`, `&`, `eq`, `mux`) throw at elaboration with a Dart stack trace to the offending
    line, but integer constants are silently truncated: on a 2-bit `a`, `a.eq(5)` compares with 1.
  - Feedback (here, the ring registers read by the next stop) needs the signal created before it's driven: declare
    it (`Logic(...)` or `prototype.clone()`), then drive it with `<=`.
  - `flop(clk, d, reset: reset)` resets to 0 synchronously; omit `reset` for datapath registers (avoiding reset
    muxes). Likewise `Sequential(clk, ..., reset: r)` resets every signal the block drives, so non-reset
    registers go in a separate block.
  - `Pipeline` (used by the riscv): each `p.get(x)` of a stage's own signal is an SSA proxy usable in only one
    `Conditional`; reusing it throws "Signal ... has already been assigned by `ssa`, but
    apparently needs to be connected again". Call `p.get` afresh per use (e.g. `Instr i() => p.get(instr)`), or
    assign the value once to a stage-local `Logic` and read that.
  - `Pipeline` carries every signal any stage references through every stage boundary (synthesis removes the dead
    flops; the riscv's SV is ~2000 lines), and its `reset:` resets all of them, so the riscv uses none: reset
    invalidates fetches, flushing the pipeline. Another stage's `p.get(x, n)` sees that stage's rewritten `x`
    (there's no accessor for a stage's input), so a value needed both before and after a rewrite takes two signals.
  - `Pipeline`'s `stalls[i]` is an enable (hold path) on the flops into stage `i + 1`: a whole-pipeline freeze (the
    riscv-change's `dmem_ready` wait) is one signal in every slot. A stall keeps the stage's input as it is, valid
    included, so a squash arriving during a stall must cancel the stall, or the held instruction survives it.
  - No rotate operator: build one from shifts (`(a << s) | (a >>> (Const(0, width: 5) - s))`). `>>` is arithmetic,
    `>>>` logical (Dart's), and `int.log2Ceil` (an extension in `rohd`) sizes indices from a parameter.
  - `FiniteStateMachine` states' `actions` are combinational (Mealy outputs, defaults in `setupActions`), and
    `events` repeat their conditions: registers a state updates go in a separate `Sequential`, driven by strobes the
    actions set (as in the uart).
  - ROHD-HCL's `Fifo` doesn't gate its enables (push only when `~full`, pop only when `~empty`), and its storage
    `RegisterFile` resets every entry. `ReadyValidFifo` is deprecated for `ReadyValidQueue`, which accepts an
    entry while full if the head leaves in the same cycle (the uart's spec doesn't), so the uart uses `Fifo`.
  - `LogicEnum(MyEnum.values)` (0.7.x) is an enum-typed signal: `eq`, `<` and `resetValues` take enum members, and
    it's emitted as an SV `typedef enum` inside the module (`FiniteStateMachine.currentState` is one). An FSM's reset
    can be any signal: jpeg-input restarts its parser with `rst | take & last`.
  - `mux(sel, Const(...), Const(...))` throws ("Mux<Const> inferred Const ... but its driveable output
    representation is Logic"): mux `Logic` expressions instead (`mux(v[-1], v + 255, v)`).
  - `Logic` has no signed comparisons (`lt`/`gte` are unsigned); `>>` is arithmetic and `>>>` logical, as in Dart.
    A mux among constants: `cases(sel, {2: 1, 3: 4}, width: 32, defaultValue: 0)`.
  - No memory primitive: ROHD-HCL's `RegisterFile` resets every entry and `InferredSram` takes a read or a write per
    cycle, so the JPEG designs' RAMs are lists of registers written by a `Case` on the address (Yosys infers the
    same flops as from an SV array; the generated SV declares each word). Their reads are binary mux trees built
    over the address bits: `selectIndex` emits a `unique case`, which Yosys maps to a one-hot AND-OR (smaller and
    much lower power than an SV array read's mux tree, so not like for like). A `LogicArray` can't be indexed by a
    signal, and `Logic[sig]` selects a single bit.
  - Signals are assigned whole: no assignment to a bit or slice, at a constant or a run-time index. Per-bit state is
    a list of 1-bit signals, or the word is rewritten (`w < w | Const(1, width: 64) << idx`).
  - A sub-module's outputs are read by name (`m.output('out_data')`), so a reusable `Module` adds a getter per output.
    Identical specializations share one generated module; give different ones different `definitionName`s.
  - `build.sh` runs every top-level `*.dart`'s `main`, so code shared between files goes in `lib/`, imported as
    `package:<pubspec name>/<file>.dart` (jpeg-idct2d's copy of the 1-D IDCT). Libraries defining the same name
    (jpeg-input's and jpeg-output's `Mode`) clash only where both are imported: `import 'x.dart' show Kind;`.
  - Sub-modules are connected by passing signals to their constructors, so a signal fed back upstream (an accept, a
    pop) is declared first and driven after the downstream module is built. A module's outputs can be connected
    by name with a loop over `outputs.keys` (jpeg-decoder's top). In a `Module` subclass, a local named `output`
    shadows `output('name')`.
  - Prefix matching (the Huffman tables): `CaseZ` with items `Const(LogicValue.ofString('01zz...'))`, `z` a
    wildcard, emitted as an SV `casez`.
- The `@generic` variant (`Ring<T extends Logic>` over `Packet<T>`) shows payload genericity: the ring clones
  whatever payload prototype the interfaces carry, so a `LogicStructure` payload with extra fields flows through
  unchanged.
- Clock gating: ROHD-HCL's `ClockGate(clk, enable: en)` makes a gated clock (`gatedClk`) for `flop`. Its default
  gate is `clk & flop(~clk, en)`, not an ICG; a `ClockGateControlInterface(gatedClockGenerator: ...)` swaps in a
  cell. The `@low-power` variant (`designs/ring/rohd@low-power/`) supplies `Icg`, a module `with SystemVerilog`
  whose `definitionVerilog` maps to sky130's ICG under `` `ifdef SYNTHESIS`` (its Dart body is only the ROHD
  simulation model).

## Makerchip integration notes

- Runtime: the Dart SDK (715 MB unpacked; the `dart` binary plus the AOT front-end snapshot are what's needed to
  compile) and the pub cache (~60 MB for `rohd` + `rohd_hcl` and their dependencies). Network only for the first
  `pub get` of a given lockfile; a server could pre-populate a shared cache and run `pub get --offline`.
- Latency: ~4 s per cold compile (kernel compile dominates; elaboration and SV emission are ~0.5 s). The resident
  front-end compiler (`dart run -r`, or `dart compilation-server start`) brings recompiles after an edit to
  ~0.8 s: a per-user warm compiler process is the natural server-side setup.
- Compiling runs arbitrary user Dart (with `dart:io` file, process and network access): server-side compilation
  needs sandboxing. Dart can also compile to JavaScript/WebAssembly, so in-browser elaboration is conceivable, but
  ROHD's generator uses `dart:io` only for file output, and that path is untested.
- Errors: Dart compile errors point at the `.dart` source; elaboration errors are exceptions (e.g.
  `PortWidthMismatchException`) whose stack traces point at the Dart line. Generated SV has no Dart source
  locators; names follow the `name:` given to signals (`ring_valid0`) or are generated, so waveform mapping back
  to Dart is by name only.
- Native simulation: ROHD's event-driven `Simulator` runs the design in Dart (inject inputs, `await
  clk.nextPosedge`, read `.value`), with `dumpWaves()` VCD output; a quick ring test (a packet from stop 0 exits at
  stop 2 two cycles later) ran in ~10 s, nearly all compile. `rohd_vf` adds a UVM-like testbench framework, and
  `SimCompare` cross-checks ROHD's simulation against generated-SV simulation (Icarus). For Makerchip, Verilator on
  the generated SV is the more uniform path; the native simulator could back a Dart-only quick-check mode.
- Multi-file/library: normal Dart packages (`pubspec.yaml` dependencies on pub.dev, git or path packages; several
  `.dart` files per package via imports). `build.sh` runs each top-level `*.dart` file's `main`.

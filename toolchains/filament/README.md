# Filament

[Filament](https://filamenthdl.com) ([repo](https://github.com/cucapra/filament); MIT) is a standalone, research HDL
from Cornell's Capra group ([paper](https://rachit.pl/files/pubs/filament.pdf), PLDI 2023) built around *timeline
types*: every port has an availability interval relative to its component's events (`in: ['G, 'G+1] 32`), each
event has a delay (how often the component may be re-invoked), and the compiler proves, with an SMT solver, that
every read happens while its value is available and no instance is reused before its delay: "if it type checks,
it's correctly pipelined". Designs are structural: a component instantiates and invokes others at event offsets
(`m := new Mult[32]<'G+1>(a, b)`); there are no operators or `if` on signals, only primitives (`Add`, `Mux`, `Eq`,
`Register`, ...) that are Verilog modules with Filament signatures (`extern`). Compile-time parameters, `for`
loops, `if` on parameters and bundles (arrays of ports with per-index intervals) provide generation. The compiler
is written in Rust and emits Verilog directly or through [Calyx](https://calyxir.org). Research quality: no
releases, docs partly out of date, little activity since 2025.

## Install

`install.sh` (no sudo) uses the Rust toolchain from `tools/` (installing it if missing, as for Spade), clones the
repo into `tools/filament` at a pinned `main` commit and runs `cargo build --release --bin filament` (~1 min on 12
cores with a warm cargo registry), linking `tools/bin/filament` (an 11 MB binary). Disk: ~390 MB, almost all
`target/`. Calyx is pulled in as crates (`calyx-ir`, `calyx-backend`, ... 0.7.1), so the docs' Calyx/`fud`/cocotb
setup is only needed for Filament's own simulation harness, not to generate Verilog.

Gotchas:

- **z3**: the compiler shells out to an SMT solver (`z3` by default, despite `--help` saying cvc5; `--solver cvc5`
  also works) found on PATH. The OSS CAD Suite ships z3 (4.15.5), so `install.sh` doesn't install one.
- **No `Cargo.lock`** in the repo, so dependency versions float within their semver ranges; a future build of the
  same commit may differ (or break).
- **The docs lag the language.** The tutorial uses the old syntax (`comp main<G: 1>(@[G, G+1] a: 32)`); the current
  one, as in the repo's `tests/` and `primitives/`, is `comp main<'G: 1>(a: ['G, 'G+1] 32)`. Read `primitives/*.fil`
  and `tests/run/*.fil` for working examples.

## Use

```bash
filament designs/ring/filament/ring.fil --library tools/filament > ring.sv
```

- `--library` is where `import "primitives/core.fil";` resolves (the repo's `primitives/` directory, `.fil`
  signatures next to their `.sv` implementations, which are linked into the output).
- The top is the component named `main` (or marked `#[toplevel]`). Its ports become module ports, plus `clk` and
  `reset` (active high, synchronous in the primitives). With no `interface['G]` port, the top has no `go` input:
  'G is taken to occur every cycle.
- **Exact module interfaces**: `#[toplevel] comp ring_dut` keeps its name (`module ring_dut`) and its ports' names
  and widths, so the designs whose spec names the clock and reset `clk` and `reset` need no adapter. But those are
  fixed names, added to every non-extern component (`INTERFACE_PORTS` in
  `crates/filament/src/ir_passes/lower/utils.rs`), so other names (jpeg-input's `clk_i`, `rst_i`) take a Verilog
  wrapper, restating every port. A `#[toplevel]` with plain ports warns "Cannot wrap it in `main`
  component" (harmless here). The output's other module names are global: `compN` (one per monomorphization; 50
  for jpeg-input) and the primitives' (`Add`, `Mux`, `Register`, ...), so two Filament designs, or a host module
  named like a primitive, clash in one Verilog build.
- **A parameterized top** gets its values from a bindings file, `--bindings x.toml` holding `params.<Top> = [16,
  11, 0]` (undocumented; see `apps/blas/util.py`); the module keeps the top's unspecialized name. For several
  specializations (jpeg-idct's two modules), `build.sh` compiles the `.fil` once per `<name>.toml` beside it, into
  `<name>.sv` with every module name prefixed `<name>_` (the top's too), since the outputs' names would clash;
  the implementation's Verilog wrapper names the modules.
- **Top-level bundle ports aren't supported**: the compiler panics ("Bundle ports in the signature are not supported
  when external interface must be preserved"). So the ring is a parameterized `Ring[N, W]` with bundle ports, and
  `ring_dut` packs them into wires with the library's `SplitWire`/`ConcatBundle`, which put element 0 in the MSBs,
  so it reverses the element order with bundle assignments in a loop (`stop_data{i} = data.out{3-i}`); the library
  has no reversal or LSB-first packing.
- **Output**: one Verilog file with the design and *every* primitive module of the imported libraries (2,001 lines
  for the ring; ~900 are unused primitives). Parameterized components are monomorphized into `comp20`, `comp26`,
  ...; instance names are uppercased with a counter (`RING_9`, `VALID_REG_23`), and bundle ports become numbered
  ports (`in_54`). Readable, but not meant for reading. The synthesized netlist equals SystemVerilog's (167 sky130
  cells): yosys drops `ContPrev[W, 0]`'s reset to `'x`.
- Compile time ~0.15 s including the SMT queries.
- **Primitive quirks**: `Mux` is `sel ? in0 : in1` (the *first* data input when `sel` is 1). Constants can't be
  arguments ("constant ports are not supported. Use the `Const[Width, Val]' primitive instead"), so comparing with
  a constant is two instances (the RISC-V decoder wraps them in a two-line `Is[W, V]`). `ContPrev[W, 0]` resets to
  `'x`, which RTL simulation does see, so a register file built from them is clobbered by each reset. No register
  resets to 1, so the UART's `txd` and synchronizer flops hold their complements. The library has no FIFO
  (`primitives/` is combinational operators, registers, serializers and a counter); the UART builds its own.
- **`pow2`/`log2` in bundle sizes need a hint**: the solver treats `pow2` as uninterpreted, so a recursive mux tree
  `Pick[W, K]` with `in[pow2(K)]`, split into `in{0..H}` and `in{H..N}` (`H = pow2(K-1)`), fails with "out of
  bounds access of bundle" until its body states `assume N == pow2(K);`. That's redundant with `let N = pow2(K)`,
  but a fact of the form `x == pow2(y)` makes the compiler add pow2's axioms (`2*x == pow2(y+1)`, ...;
  `crates/filament/src/ir_passes/infer_assumes.rs`). Recursive components work.
- **The solver knows little else of `pow2`/`log2`** (riscv-change): it doesn't know `pow2(x) > 0` (a recursive
  `Slice[N, H-1, 0]` with `H = pow2(K-1)` needs `assume H > 0;`), and a `let K = log2(N)` gives no bounds on `K`, so
  a component parameterized by a size (`Riscv[?NREGS=32]`) states them in its `where` clause, which can name its
  `with` lets (`where K > 0, K <= 5, NREGS == pow2(K)`); each instantiation checks them for its values. Optional
  parameters with defaults (`?NREGS=32`) work on user components too.
- **Output size**: the RISC-V core's Verilog is 7.2k lines, 59 monomorphized components (one per `Is[5, i]` in the
  register file, per `Pick` width and depth, ...) besides the primitives.
- **Errors** are Rust-style (codespan) with spans, and timing errors state both intervals, e.g. for a ring built
  from `Delay` registers: "source port does not provide value for as long as destination requires ... source is
  available for ['G+1, 'G+2] / required for ['G, 'G+1]". Width errors are symbolic (checked for all parameter
  values): "required bundle of width `W' but found bundle of width `log2(N)'". Some unsupported cases are panics.
- **Clock gating**: none. `Register` and `Prev` have a `write_en: interface['G]` port, driven from the invocation's
  event, so they load only in their scheduled cycles, but `Delay` (pipelines) and `ContPrev` (the ring) load every
  cycle, and the ring's validity is ordinary 1-bit signals; the tutorial calls fine-grained clock gating "generally
  not recommended". No `@low-power` variant.
- **No typed data-enabled register**: a register that loads on a run-time condition and holds otherwise (e.g.
  jpeg-idct's multiplier operands) has no latency-typed primitive (`Register`'s enable is its event and its hold a
  static interval), so it's a mux around a `ContPrev`, whose cycle the type hides; the stages after it are typed a
  cycle early, and the types no longer check that pipeline's alignment.
- **No memories** (neither language nor library): jpeg-idct2d's and jpeg-output's RAMs are bundles of registers
  written through a recursive decoder (`Decode[K]`) and read through a mux tree (`Pick[W, K]`), one monomorphized
  module per level, so 1,024 words compile in ~1.5 s to 30k lines of Verilog.
- **The implicit `reset` isn't readable** by a component's code ("undefined port name: reset"): only primitives see
  it. So logic can't depend on reset (e.g. SV's "no memory write during reset"), and a register without a reset
  isn't expressible (`ContPrev[W, 0]` resets to `'x`).
- **One input used at several invocation offsets** (jpeg-idct2d: the image start reaches JpegIdct's stage at 'G+2
  and the column IDCT's at 'G+4) needs a port per offset: a port's interval can't outlast its event's delay ("bundle's
  availability is greater than the delay of the event"), and there's no cast from invocation t's 'G+2 to t+2's 'G
  (the same wire). The Verilog wrapper connects the one input to each.
- **Imports** resolve relative to the importing file (and `--library`), so a design can keep a reused component's
  `.fil` in a subdirectory (`build.sh` takes one `.fil` at the top). A scalar `bundle x: ['G, 'G+1] W;` declares a
  signal for compile-time `if` branches to assign. A file imported twice (diamond) is fine, but component names are
  global: two reused designs that each define a helper `Is` can't be imported together (jpeg-decoder moves them to
  one `common.fil`).
- **Compile-time computation** (jpeg-decoder's Huffman tables, zig-zag order): parameters are `u64`, written in
  decimal only (no hex), with `+ - * / %`, `pow2`/`log2` and `if C {a} else {b}` expressions; no arrays or
  functions. A port-less, event-less component (`comp F[X]() -> () with { some V; } { ... V := ...; }`) is a function:
  `f := new F[3];` (no invocation) then `f::V`, with recursion for loops and separate `if` blocks (no `else if`)
  assigning the result. An untaken `if` block isn't elaborated (so `new Pow[1000, 5-K]` under `if K < 6` is safe).
  Every monomorphization still emits an empty Verilog module: the decoder's tables leave ~1,700, and dominate its
  7 s compile.
- **No cast between invocations**: a wire used at 'G and, by a component typed with latency, at 'G+k needs one. A
  two-event `extern` primitive is one (jpeg-decoder's `recast.sv`: `comp Recast[W]<'G: 1, 'H: 1>(in: ['G, 'G+1] W)
  -> (out: ['H, 'H+1] W)`, a Verilog `assign`), invoked as `Recast[1]<'G, 'G+4>(x)`; an extern whose signature has
  no `clk`/`reset` gets none.

### Why the ring's timing isn't in its types

Timeline types describe one *invocation* of a component: intervals are offsets from that invocation's event `'G`,
values flow forward from `'G` to `'G+k`, and an event's delay says when the next invocation may start. The type
system never relates one invocation's values to another's. That fits feed-forward pipelines (each input is a
transaction that flows through at static latency) but not the ring:

1. **State crosses invocations.** The ring (`<'G: 1>`, invoked every cycle) writes each hop register in cycle t
   and reads it in cycle t+1, i.e. in the *next* invocation. The honest register type, `Delay`'s
   `in: ['G, 'G+1] -> out: ['G+1, 'G+2]`, makes the stop's read at `['G, 'G+1]` a type error (above), because
   "invocation t's `'G+1`" isn't expressible as "invocation t+1's `'G`". The idiom for feedback is `ContPrev` (also
   `Prev`), an `extern` primitive typed `in: ['G, 'G+1] -> prev: ['G, 'G+1]`: it hides the cycle of latency, and
   its behavior is trusted Verilog, not checked. With it, every signal in the ring is in `['G, 'G+1]`, so type
   checking verifies widths but nothing about timing; the ring is cycle-exact because the primitives are.
2. **Latency is data-dependent.** Modeling each packet as a transaction (invoked at its source, output at
   `'G+k`) needs `k = (dest - src) mod N`, a run-time value; Filament latencies are compile-time expressions over
   parameters (existential `some` parameters hide them from callers, but they're still static).
3. **Arbitration is dynamic.** Filament's resource check (no instance reused before its delay) is a static schedule;
   the ring's "ring has priority, `in_ready = !up_valid`" is a run-time decision on valid bits, which are ordinary
   1-bit signals with no meaning to the type system.

So Filament can express the ring only as a timing-trivial structural netlist (one interval, state in trusted
primitives), which costs 2x SystemVerilog's core tokens (every gate is an instance) and gets nothing from the
types. That's the finding: timeline types target static, feed-forward pipelines; cyclic, stateful,
data-dependent-latency designs are outside what they check.

The RISC-V pipeline ([riscv.fil](../../designs/riscv/filament/riscv.fil); its header says why) is written the same
way, and so is Filament's own RISC-V example (`apps/frisc`, with its register file in Verilog): forwarding reads an
older instruction's later stage, the PC and register file are state across invocations, and the load-use stall
and squashes make an instruction's stage timing data-dependent. Its register file reads each register's `prev`
with an explicit write-through bypass, as SystemVerilog's: reading the write mux's output instead (the next value)
makes yosys map those flops to plain, not enable, flops, so they get no tool clock gating (tool-gated power was 8.6
vs 4.4 mW).

The UART ([uart.fil](../../designs/uart/filament/uart.fil)) is the same again: Filament's only state machines are
the ones it generates for an event's static schedule (`'G+k`), while the UART's advance on ticks every `divisor`
(run-time) cycles and on FIFO and line state, so its FSMs are counters and flags in `ContPrev`s with next-state
netlists.

There's no `@generic` variant: Filament signals are bit vectors only (no structs or type parameters), and the ring
is already as payload-independent as the language allows (`Ring[N, W]` carries any `W`-bit payload).

## Makerchip integration notes

- **Dependencies**: the 11 MB `filament` binary, its `primitives/` directory (`.fil` signatures + `.sv`
  implementations, read at compile time) and an SMT solver binary (z3, a 36 MB binary; or cvc5). Building it
  needs Rust (~2 GB for the toolchain and `target/`); a server should build the pinned commit once.
- **Latency**: ~0.15 s per compile, including z3; no warm-up needed.
- **Security**: compiling doesn't run user code, with one exception: a `generate (tool) using "<manifest>.toml"`
  block in the source registers an external generator (e.g. FloPoCo) whose manifest names the executable to run at
  compile time. A service must reject or whitelist `generate` blocks. `extern "<file>.sv"` reads (and copies into
  the output) files relative to the source, so confine the file system.
- **Errors and debug**: precise, source-spanned diagnostics, ideal for an editor; but the generated Verilog has no
  source locators and monomorphized names (`comp20`, `RING_9`), so waveform-to-source mapping would need the
  compiler's name map (`--dump-interface` writes an interface JSON for the top's ports and events).
- **Multi-file/library**: `import "path.fil";`, resolved relative to `--library` directories; Verilog IP is used
  via `extern` signatures. Filament's own simulation harness (`fud` + cocotb, driven by JSON data and the top's
  timing interface) isn't needed by Makerchip, which simulates the generated Verilog.

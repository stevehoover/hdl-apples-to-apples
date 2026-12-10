# DFHDL

[DFHDL](https://dfianthdl.github.io) (DFiant HDL; [repo](https://github.com/DFiantHDL/DFHDL); LGPL-3.0) is an HDL
embedded in Scala 3, as a library plus a compiler plugin. It has three design domains with one syntax: dataflow
(`DFDesign`: timing-agnostic token streams whose state is a value's previous token, `.prev`), register-transfer
(`RTDesign`: Chisel-like, registers declared with `VAR.REG`/`OUT.REG` and written via `.din`, implicit clock/reset)
and event-driven (`EDDesign`: Verilog/VHDL-like processes). It compiles DF to RT to ED, then to Verilog/SystemVerilog
or VHDL. Bit-accurate, strongly typed (width/sign mismatches are Scala compile errors), with structs, enums,
vectors, opaque types and interfaces. Developed by Oron Port (originally at the Technion); pre-1.0 (0.23.3 here)
and fast-moving.

## Install

`install.sh` installs only [scala-cli](https://scala-cli.virtuslab.org) (shared with Chisel/SpinalHDL, see
[chisel](../chisel/README.md)). The first build fetches what the source's `//> using` directives name: Scala 3.8.4
and DFHDL 0.23.3 (~60 MB more in `tools/coursier`), plus the JDK 17 that `build.sh` asks for (shared, ~320 MB in
`tools/coursier-arc`). First build ~20 s; later builds need no network.

Gotchas:

- Coordinates: `//> using dep io.github.dfianthdl::dfhdl::0.23.3` (the second `::` is scala-cli's
  platform-suffix form, as DFHDL's docs give it) and `//> using plugin io.github.dfianthdl:::dfhdl-plugin:0.23.3`.
  The plugin is published per full Scala version (`dfhdl-plugin_3.8.4`), so `using scala` must be one it was built
  for (check Maven Central).
- Scala 3.8 needs JDK 17 or newer; `--jvm 17` works (and avoids a broken `$JAVA_HOME`, see Chisel's README).
- The online docs track the `main` branch and are ahead of the release in places: `@flattenMode.transparent`
  (documented under `dfhdl.hw`) is `@hw.annotation.flattenMode.transparent` in 0.23.3, and `@top` needs
  `@hw.annotation.top`.

## Use

```bash
cd work && scala-cli run --jvm 17 --server=false --workspace . designs/ring/dfhdl -- commit
# writes work/sandbox/Ring/hdl/{Ring.sv,dfhdl_defs.svh}
```

- **Every top design is a command-line program.** The plugin injects a `main` into any concrete design class whose
  parameters all have defaults (an implicit `@top`), with modes `elaborate`, `compile`, `commit` (the default for a
  design with ports), `lint`, `simulate`, `build`, `program`, and design parameters as options (`--N 8`). `commit`
  writes to `sandbox/<Top>/hdl/` under the current directory (plus a step cache in `sandbox/<Top>/cache/`); the
  folder is set only in source (`given options.CompilerOptions.CommitFolder`), not on the command line, so
  `build.sh` runs in `<out>/work` and moves the files.
- scala-cli found two main classes for the ring (`Ring` and a synthetic `Ring$$anon$56`), so each source names its
  top with `//> using mainClass`, which `build.sh` relies on.
- A design generic over a type (`class Ring[T <: DFType](val payload: T, ...)`) gets no `main`; the
  [@generic](../../designs/ring/dfhdl@generic/Ring.scala) variant's top is a concrete subclass,
  `class RingDut extends Ring(Bits(16))`.
- **Output** is readable SystemVerilog, one file per design, each `` `include``ing a generated `dfhdl_defs.svh`
  (macros), which `build.sh` puts in `gen/include/`. Scala names are kept (`valid_0`… for per-iteration `val`s),
  ports are `clk`, `rst` plus the declared ports, vectors are packed arrays with element 0 in the LSBs (so a `Bits(16) X 4`
  port connects to a flat `[63:0]` one), and `Int <> CONST` parameters survive as SV `parameter`s. Reading a parameter into
  Scala (`N.toScalaInt`, needed for the ring's index arithmetic) specializes the design: the output keeps
  `parameter int N = 4` but adds a generate-time `$fatal` unless `N == 4`. No source locators in the output.
- The default reset is synchronous, active high, named `rst` (configurable per design with `@timing.reset(...)` or
  globally with a `given`), matching the spec.
- The `<design>_dut` modules (no adapters) are annotated subclasses of the design, so the design itself keeps its
  defaults: `@hw.annotation.top @hw.annotation.setName("ring_dut") @timing.reset(portName = "reset") class RingDut
  extends Ring()`, named as the `//> using mainClass`. Gotcha: without the explicit `@hw.annotation.top`, running
  the subclass's `main` silently emitted the parent (`Ring`, port `rst`), ignoring the subclass's annotations. The
  class's Scaladoc comment is copied into the output as a `/* */` comment.
- A drop-in module with given ports (`designs/jpeg-input/dfhdl/`): `@hw.annotation.setName("jpeg_input")` on the
  class names the module (and its `sandbox/<name>/hdl/` folder; the cache stays under the class name);
  `@timing.clock(portName = "clk_i", inclusionPolicy = _.alwaysattop)` and `@timing.reset(portName = "rst_i", ...)`
  name the clock and reset (`alwaysattop`, lowercase in 0.23.3 where the docs say `AlwaysAtTop`, keeps them in a
  design with no registers); ports are named after their vals (`val a, b = Bit <> IN` declares two). No adapter.
  Gotchas: SV keywords aren't escaped (a val named `byte` emits `logic [7:0] byte`, invalid; `end` became `end_0`);
  `Bits.as(Bits(8) X 4)` puts the most significant byte at element 0 (emitted as `{<<8{...}}`); an `if` expression
  ending `else 1` has a type that a later `&&` rejects ("Unsupported argument types for this operation", at the
  use), fixed by ascribing `: Bit <> VAL`; and each file starts with `` `default_nettype none`` and never restores
  it, so host files compiled after it that rely on implicit nets would fail.
- **Registers without `init` are held during reset.** All of a domain's registers go in one `always_ff` whose body
  is `if (rst) <reset the initialized ones> else <update all>`, so the payload registers (which need no reset) got
  an enable: 72 `edfxtp` flops in sky130 (+41% area, 3422 vs 2435 µm²; the flow's flop count then reported 4, as it
  counts only `df*` cells). The fix: put those registers in a related domain without the reset,
  `@timing.related(this, includeReset = false)` (`@hw.annotation.flattenMode.transparent` keeps their names), and
  write them from a region of it (`new noReset.RTRegion: ring_data(i).din := data`). Declaring them in the domain
  isn't enough: a register's process follows where it's *assigned*. With that, the netlist is identical to
  SystemVerilog's.
- Several modules from one source (`designs/jpeg-idct/dfhdl/`, two specializations of one design with `<> CONST`
  parameters): subclasses annotated `@hw.annotation.top(genMain = false) @hw.annotation.setName(...)` (without
  `top`, `.compile` rejects a design as a top-level one; without `genMain = false`, each gets its own `main`), and a
  `@main def Main()` that runs `JpegIdctX().compile.commit` for each, named by `//> using mainClass Main`.
  `build.sh` moves each top's files (each folder has its own `dfhdl_defs.svh`). `Int <> CONST` parameters stay SV
  parameters (`SInt(inWidth) <> IN` gives `[inWidth - 1:0]` ports, `>> outShift` a shift by one), but a
  `Boolean <> CONST` in an `if` is resolved while elaborating, leaving the parameter with a `$fatal` unless it has its
  value. A `def` with a DFHDL parameter must return `<> DFRET` (a module per call) even for a helper that only makes
  assignments; a Scala function value is inlined (here in several `match` branches, correctly), its constants
  emitted as `localparam`s named after it (`mul_00`, ...). `x.reg(n, init = 0)` is an n-cycle reset delay line;
  without a reset, `.reg` needs `init = ?` (no `init` is a compile error). The datapath (all but the sequencing)
  is written in a region of a domain without the reset (see below), its registers declared in the region (so an
  empty `new RTDomain {}` suffices).
- `if`/`match` on hardware values are expressions (`val data = if (up) ring_data(up) else in_data(i)`); a design-body
  `for` over a Scala range is an elaboration-time (generate) loop.
- `.din` reads can't be bound to a `val` (an elaboration error), and members created anonymously (e.g. a bare
  `new noReset.RTRegion:` statement in a loop) fail with a naming error ("use `setName`"): give them a `val`.
- **Dataflow domain** ([@dataflow](../../designs/ring/dfhdl@dataflow/Ring.scala)): the ring is the RT one with
  `ring_valid.prev` in place of the registers' outputs and plain `VAR`s in place of `VAR.REG`; it's cycle-exact
  because 0.23's DF-to-RT lowering (`ToRT`) just turns each `.prev`/`.pipe` into a register, one token per cycle (its
  source notes valid/ready/stall handling as TODO). So DF's timing-agnostic semantics (bubbles as stalls, compiler
  pipelining) aren't implemented yet, and a cycle-exact spec is the RT domain's job anyway. `.prev` of an
  uninitialized value is an error unless initialized with a bubble (`init all(?)`); with `Int <> CONST`
  parameters, creating those bubble vectors crashed the compiler (`None.get` in `DFVector.lengthUNSAFE`), so the
  variant uses plain Scala `Int` parameters. It keeps the held-in-reset payload registers (238 cells vs 167).
- **Speed**: `--server=false` builds take ~11-20 s on this (shared, noisy) machine, mostly the Scala 3 compiler
  with the DFHDL plugin; running the compiled program (elaborate, compile, commit) takes ~2 s. With scala-cli's
  Bloop server, an edited source rebuilds in ~8 s.
- Clock gating: none; enables are conditional assignments (`if (en) r.din := x`) and domains configure only
  clock edge and reset, so there's no `@low-power` variant.
- Gotchas from the RISC-V pipeline (`designs/riscv/dfhdl/`), in 0.23.3:
  - **Compiler crash** (`IllegalArgumentException: Received two different patches for the same member`, in
    `ExplicitNamedVars`) when a branch of an `if`/`match` expression is *directly* a value that is itself defined by
    an `if`/`match` expression (`case _ => imm`, `if (jump) link else alu`). `.sel` (`jump.sel(link, alu)`) works.
  - A `def` taking DFHDL values must return `<> DFRET`, and then **each call is a module instance** (`sext_0`,
    `sext_1`, ...). A Scala function value (`val sext = (b: Bits[Int] <> VAL) => ...`) is inlined instead, but called
    in two branches of one `match` it **miscompiles**: both branches assign from an undeclared `sext` (not `sext_0`,
    `sext_1`), invalid SV. Called outside conditionals it's fine (`read_0`, `read_1`).
  - A struct register initialized with bubbles (`init Stage(0, ?, ?)`, to reset only `valid`) gets **no reset at
    all** (if nothing else uses the reset, it becomes an initial value instead, with a bare `?` for an enum field:
    invalid SV). So the stages' valid bits are separate `Bit` registers, and the struct payloads are in a no-reset
    domain, as in the ring.
  - An `if` expression as a *named* argument (`Decoded(rd = if (c) x else y)`) fails with "Found unexpected DFHDL
    boolean to Scala boolean conversion"; `c.sel(x, y)` works (positional `if` arguments compile).
  - `Encoded.Manual(7)` cases take Scala `Int`s (`case Load extends Opcode(0x03)`); `d"7'h03"` is rejected.
- From the RISC-V change study (`designs/riscv-change/dfhdl/`), in 0.23.3:
  - **A struct field can't be sized by an `Int <> CONST` parameter.** A field `UInt[W.type]` with `val W: Int <> CONST
    = clog2(N)` compiles, but elaboration crashes (`None.get` in `DFType.widthUNSAFE`, from `StateAnalysis`) once a
    field is read; and `UInt.until(N)` of a `CONST` is typed `UInt[Int]`, which a `UInt[CLog2[N.type]]` field
    rejects. So `nregs` is a Scala `Int` constructor parameter (no SV `parameter`), with the structs declared in the
    design body and their fields typed `UInt[idxW.type]` for a Scala `val idxW = clog2(nregs)`.
  - Bit patterns with wildcards and `_` separators work as `match` cases (`case b"0110000_?????_..._0010011" =>`),
    emitted as `case (i) inside` (fine for Verilator and yosys-slang): a decode table.
  - The "two different patches" crash above also hits `case Base => alu` in a `match` expression; a `match`
    *statement* assigning a `VAR` (`case Base => result := alu`) works.
  - Slicing a `UInt` gives a `UInt` (`a(15, 0).resize(32)`, no `.uint`).
  - A register vector with dynamic-index writes (`regs(wb.rd).din := ...`) works; with two dynamic reads it's emitted
    as a packed array (`logic [31:0][31:0] regs`). Output is very readable: one `always_comb` for the combinational
    logic, one `always_ff` per domain, structs as `typedef struct packed` and enums as `typedef enum`.
- RT `process` FSMs (`designs/uart/dfhdl/`): steps (`def Idle: Step = ...`), `onEntry` (inlined at each transition
  into the step) and `fallThrough` (enter the step's exit in the same cycle) lower to a clean enum register and
  `case`. In 0.23.3:
  - **Compiler crash** (`NoSuchElementException: key not found: "OW_..."` in `MatchToIf`) for a nested jump
    `if (decide) (if (vote) Idle else NextStep) else ThisStep`; `if (!vote) NextStep else Idle` compiles.
  - The current step isn't readable as a value, so logic outside the process can't test "idle". To stop a counter
    that's updated before the process (`if (tick) ticks.din := ticks + 1`), assign it its own value in the idle
    step (`ticks.din := ticks`): the later assignment wins.
  - A wire (`Bit <> VAR`) that a process sets needs its default assignment (`take := 0`) *before* anything reads
    it, including a child-port connection (`fifo.pop_ready <> take`), or it's rejected as a latch.
  - There's no FIFO (or RAM) component: 0.23.3's `dfhdl.lib` has only a ROM (`lib.mem.RTGenericRom`), constant
    dividers and matrix algebra; a register vector (`T X n <> VAR.REG`) is the memory primitive. The UART's FIFO is its own design, generic over the entry type
    (`class Fifo[T <: DFType](val entry: T, ...)`, instantiated with `new Fifo(RxFrame)`; each instance becomes a
    module, `Fifo_0`, `Fifo_1`, and a struct entry adds a `<Top>_defs.svh` that `build.sh` puts in `gen/include/`).
  - `x == y - 1` warns that the implicit Int conversion "may produce different results than Verilog" (bit-accurate
    vs 32-bit) and suggests an explicit-width literal (`d"16'1"`); the UART keeps the warning.

- Sub-designs with Scala generator parameters (`designs/jpeg-idct2d/dfhdl/`, `designs/jpeg-output/dfhdl/`):
  - Parameters used in port or member types must be `val`s (`class BlockBuffer(val w: Int, ...)`), else "non-private
    value ... refers to private value w in its type signature".
  - Each specialization is its own module, numbered (`BlockBuffer_0`, `_1`, all in `BlockBuffer.sv`); enums and
    structs go to `<top>_defs.svh`. Children take the parent's `@timing` clock and reset names without annotations.
  - An `if` expression whose branches' widths depend on a Scala `Int` is typed `DFType <> VAL` (then "Upper-bound
    argument cannot be constructed" at its use): ascribe it (`val a: UInt[Int] <> VAL = if (c) x else y`).
  - The latch error above isn't specific to processes: a `VAR` wire connected to a child's input before its
    (unconditional) assignment is rejected as a latch. Define it as a `val` before the instantiation instead.
  - Vectors are emitted as unpacked arrays (`logic signed [31:0] t [0:7]`), so with the flow's `memories = true`
    Yosys infers small `$mem`s from register vectors (here the reused 1-D IDCT's), which the RTL `flop_bits` count
    then omits (1,570 vs SV's 2,706 for jpeg-idct2d); synthesis maps them back to flops.
  - Cosmetic: an unnamed intermediate can borrow an unrelated val's name (a concatenation in `OutputBuffer` was
    emitted as `y`, the top's buffer instance's name).
- Designs from several files (`designs/jpeg-decoder/dfhdl/`): scala-cli compiles the directory as one package, so
  the `//> using` directives go in one file (the top's) and top-level names must be unique (two reused designs'
  `Kind` enums clashed; one became `BlockKind`). Every design class without parameters still gets a `main`;
  `//> using mainClass` picks the top's.
  - A shift amount must be exactly `clog2` of the shifted value's width (`Expected argument width 6 but found: 3`):
    `.resize` it.
  - A Scala `Int` can't be assigned to `Bits` ("An integer value cannot be a candidate for a Bits type"):
    `d"8'$symbol".bits`. A constant vector from a Scala collection works directly
    (`val ZIGZAG: UInt[6] X 64 <> CONST = seq.toVector`, emitted as a `localparam` array).
  - Instances named `input` and `output` are emitted as `input_0` and `output_0` (keywords escaped there).

## Makerchip integration notes

- **Dependencies**: a JVM (JDK 17+, ~320 MB), scala-cli (134 MB) and the Scala 3 compiler and DFHDL jars (~60 MB),
  fetched by scala-cli/coursier from Maven Central (network on first use only; pre-fetch for an offline server).
- **Security**: compiling runs arbitrary user Scala (with JVM file/network access): server-side compiles need
  sandboxing (container/gVisor-style). DFHDL's `lint`/`simulate`/`build` modes run external tools, and with
  `--tools-location auto` (the default) fall back to pulling a "DFTools" container image when a tool isn't on PATH;
  a service should use only `commit` (or `--tools-location local`).
- **Latency**: ~15 s cold (JVM + scalac + plugin), ~2 s to re-elaborate an already-compiled design, ~8 s
  incremental with a warm compile server. A persistent Bloop/JVM per user (or session) is needed for interactive
  use.
- **Errors and debug**: Scala type errors carry DFHDL-specific messages (e.g. width mismatches suggest `.resize`)
  with source positions; elaboration errors also give file:line:col. Internal compiler errors are raw JVM stack
  traces. Generated signal names follow Scala `val` names, but there are no source locators in the SV, so
  waveform-to-source mapping would rely on names.
- **Multi-file/library**: a scala-cli project (`project.scala` with the `using` directives and the shared `given`
  options, which must appear in exactly one file) or sbt; libraries are Maven dependencies.
- VHDL output (`-b vhdl`) is also available, should Makerchip ever support it.

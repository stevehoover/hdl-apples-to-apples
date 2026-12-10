# SpinalHDL

[SpinalHDL](https://spinalhdl.github.io/SpinalDoc-RTD/) (LGPL/MIT) is a Scala-embedded HDL, like Chisel but
generating Verilog/VHDL directly from its own elaborator (no external binary). Rich library (`Stream`, `Flow`,
bus interfaces, VexRiscv).

## Install

As [Chisel](../chisel/README.md): `install.sh` installs scala-cli; the first build fetches Scala, SpinalHDL
(`spinalhdl-core`, `spinalhdl-lib`, and the `spinalhdl-idsl-plugin` compiler plugin) and a JDK.

## Use

```bash
scala-cli run --server=false --workspace work designs/ring/spinalhdl -- out/gen   # Main emits gen/Ring.v
```

- Gotcha: the default clock domain has an **asynchronous** reset; the spec's synchronous reset needs
  `SpinalConfig(defaultConfigForClockDomains = ClockDomainConfig(resetKind = SYNC))`.
- Ports: `io_in_0_payload_dest` (bundle paths), `clk`, `reset`. Output is readable Verilog with Scala names.
- The `<design>_dut` modules (no adapters): the ring and UART wrap the natural component (`Stream`/`Flow` `Vec`s, a
  config bundle) in a `Component` with `setDefinitionName("ring_dut")` and its ports as its own vals, connecting
  each field (`in_data.subdivideIn(16 bits)(i)` slices, `Vec(ring.io.out.map(_.valid)).asBits` packs; an enum port
  such as `in(UartParityType())` emits as its encoding's bits). Where the `io` bundle's paths already are the
  spec's port names (the RISC-V core's `imem`/`dmem` buses), `Main` just renames the top:
  `Riscv().setDefinitionName("riscv_dut").noIoPrefix()`, one module. `clk`/`reset` are the default names.
- A drop-in module with given ports (`designs/jpeg-input/spinalhdl/`): `setDefinitionName("jpeg_input")`, ports
  declared as the component's own vals (`val a, b = in(Bool())`: no `io_` prefix, so no `noIoPrefix()`), and
  `ClockDomain.current.renamePulledWires(clock = "clk_i", reset = "rst_i")`, which also creates the ports when no
  register uses them (the shell). No adapter; one `gen/jpeg_input.v`. Gotchas: a `Bundle` field can't be named
  `component` (a `Bundle` member: "found Vec, required Component"); `val Seq(a, b, c) = vec.map(...)` gives `Any`s
  (use `vec.toSeq.map`); and a component `val` holding `SpinalEnum` elements (a `Seq` of them) renames them, e.g.
  `Kind_segments_4_1` for `Kind.DQT` (make it a `def`).
- Several modules from one source (`designs/jpeg-idct/spinalhdl/`, two specializations of one parameterized
  component): `Main` calls `generateVerilog(JpegIdct(...).setDefinitionName("jpeg_idct_x"))` once per module, each
  writing `gen/<definitionName>.v`, fully specialized. Gotchas: a component `val in = ...` shadows the `in(...)` port
  constructor for every later port declaration ("recursive value in needs type"); after `import spinal.lib._`,
  `math.cos` resolves to the `spinal.lib.math` package (use `Math.cos` or `scala.math`). `SInt` `|>>` is an
  arithmetic shift keeping the width (`>>` drops the shifted-out bits from it); `Delay(x, n, init = ...)` is a reset
  shift register; `(a * b).resize(32)` keeps a product's low bits.
- Builds take ~6-10 s from scratch (`scalac` plus elaboration, which prints `[Progress]` timings).
- The `@generic` variant (`designs/ring/spinalhdl@generic/`) is `case class Ring[T <: Data](n: Int, dataType:
  HardType[T])`, like spinal.lib's `Stream[T]`: `Ring(4, Bits(16 bits))` converts the by-name argument to a
  `HardType` implicitly, and `dataType()` makes a fresh instance for each port, field and register. Output is
  identical to the base.
- Clock gating: clock domains are values. `ClockDomain(..., clockEnable = en)` or `ClockEnableArea(en)` give
  clock-enable domains (register enables); `spinal.lib.ClockGating(en)` returns the current domain with its clock
  ANDed with `en`, which glitches (and in simulation can make a spurious edge) when `en` changes while the clock is
  high. The `@low-power` variant (`designs/ring/spinalhdl@low-power/`) instead builds the domain
  (`ClockDomain.current.copy(clock = gclk)`) from a `BlackBox` ICG with `setInlineVerilog` (sky130's cell under
  `` `ifdef SYNTHESIS``). A domain clocked by a black-box output needs `.setSynchronousWith(ClockDomain.current)`,
  or every path between it and the main domain is a `CLOCK CROSSING VIOLATION`.
- Gotcha: with the default `device`, SpinalHDL tags every async-read `Mem` `ram_style = "distributed"` (a Vivado
  workaround), and Yosys's `synth_ice40` (no distributed RAM) then fails with "no valid mapping found for memory".
  `SpinalConfig(device = Device.NONE)` drops the tag.
- Pipeline API (`spinal.lib.misc.pipeline`, used by `designs/riscv/spinalhdl/`): a `StageCtrlPipeline` gives a
  `CtrlLink` per stage with `StageLink` registers between; a `Payload` is registered from the stage that sets it
  into every later stage that reads it, so there are no per-stage bundles. `haltWhen` (holds the stage, back-
  pressures the earlier ones, sends a bubble on), `throwWhen`/`terminateWhen` (flush) and `bypass(payload)`
  (override a payload between a stage's `up` and `down` nodes: forwarding, which later stages then also see) map
  onto a textbook CPU pipeline, cycle-exactly. Gotcha: once a request is made of the first stage (here
  `terminateWhen`), its `up.valid` must be driven (`up.valid := True`), or elaboration fails with
  `NO DRIVER ON (toplevel/pipeline_ctrl_0_up_valid ...)`.
  StageLinks collapse bubbles (a stage takes the one before it when empty, even if halted downstream), so holding
  the whole pipeline (`designs/riscv-change/spinalhdl/`: a memory wait) takes `haltWhen` on every stage.
  `throwWhen` (default `usingReady = false`) makes the upstream StageLink forget its transaction, so it flushes a
  stage that its own `haltWhen` holds in the same cycle.
- A `SpinalEnum` with a fixed encoding: `defaultEncoding = SpinalEnumEncoding("name")(A -> 0x03, ...)`, cast from
  bits with `e.assignFromBits(b)`. Each enum signal also gets a `*_string` debug register (under
  `` `ifndef SYNTHESIS``) in the output, which inflates generated line counts.
- FIFOs (`designs/uart/spinalhdl/`): `StreamFifo`/`stream.queue(n)` default to `latency = 2` (a sync-read RAM plus
  an output stage: `pop.valid` two cycles after a push, and room for `n + 1` entries); `latency = 1` (async read, no
  bypass) gives `push.ready = !full`, `pop.valid = !empty` and exactly `n` entries. It warns that `readAsync` "can
  only be write first", harmless since a FIFO never reads the entry being written.
- `spinal.lib.fsm.StateMachine`: reset enters a hidden `BOOT` state, which moves to the `EntryPoint` state a cycle
  later; `val idle = makeInstantEntry()` makes the reset state the first user state.
  Its `whenIsActive` bodies elaborate after the component body, so their assignments override a statement written
  after the `StateMachine` (e.g. `when(tick && !fsm.isActive(fsm.idle)) { n := n + 1 }`, reset by a state).
- Composed sub-blocks (`designs/jpeg-idct2d/spinalhdl/`, `designs/jpeg-output/spinalhdl/`): each a `case class
  X(params) extends Component` with an `io` `Bundle` (`Stream`/`Flow` of payload bundles), instantiated and
  connected by a Scala function, one call per instance. A synchronous clear of a sub-block's control state (an image
  start) is `new ResetArea(clear, cumulative = true) { val b = X(...) }`: it joins the reset of every register with an
  `init`, leaving `Mem`s and data registers alone. `mem.readSync(addr, enable)` holds its read register while
  `enable` is low. `StreamFifo`'s pointers carry a wrap bit and its `latency = 1` head (`pop.payload`) is readable when
  empty, but its `flush` doesn't stop a push in the same cycle from writing its RAM (gate the push if the flush must
  win).
- Composing several designs' components in one build (`designs/jpeg-decoder/spinalhdl/`): each reused file in its own
  Scala `package` (their same-named `Kind`/`Mode` enums would clash otherwise), with the `//> using` directives in one
  file only. A component `val input`/`output` is emitted as `input_1`/`output_1` (Verilog keywords). An enum literal
  as a `mux` arm is the element's craft, `Kind.CB()`. In a `ResetArea`, `ClockDomain.current.isResetActive` is the
  joined reset (`rst_i || clear`), to gate a no-reset register's write as SV's `if (rst || clear) ... else` does.
- A dynamic bit write `r(i) := b` emits `r[i] <= b` (one enable for the word, as SV's `r[i] <= b`).
- Instruction decode by encoding pattern: `i === M"0110000_00000_-----_001_-----_0010011"` (a `MaskedLiteral`;
  `-` don't-care, `_` ignored). `spinal.lib` has `CountLeadingZeroes`, `CountTrailingZeroes`, `CountOne`;
  `UInt` has `rotateLeft`/`rotateRight(UInt)`.
- Gotcha: `mux` arms need `Data` values; a `Payload` key used directly (`LUI -> IMM`) fails type inference
  ("do not conform to method mux's type parameter bounds"): use `stage(IMM)`.

## Makerchip integration notes

Same as Chisel (runs arbitrary Scala; JVM footprint; latency), minus the firtool binary. Generated Verilog lacks
source locators by default.

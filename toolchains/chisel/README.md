# Chisel

[Chisel](https://www.chisel-lang.org) (CHIPS Alliance; Apache-2.0) is a hardware construction language embedded
in Scala: Scala code runs to elaborate a circuit, which [CIRCT](https://circt.llvm.org)'s `firtool` lowers to
SystemVerilog. Mature, with a large ecosystem (Rocket Chip, Chipyard).

## Install

`install.sh` installs only [scala-cli](https://scala-cli.virtuslab.org) (one 134 MB binary). On first use,
scala-cli fetches what each source's `//> using` directives name: Scala 2.13 and Chisel (into `tools/coursier`,
~290 MB, shared with SpinalHDL), a JDK 17 (into `tools/coursier-arc`, ~320 MB; scala-cli doesn't use the system
JDK by default), and Chisel's `firtool-resolver` downloads a matching `firtool` binary into `~/.cache/llvm-firtool`.
So the first build takes a minute or so; later builds need no network.

The Chisel plugin is published per full Scala version (`chisel-plugin_2.13.18`), so the `using scala` version must
be one it was built for (check Maven Central).

## Use

```bash
scala-cli run --server=false --workspace work designs/ring/chisel -- out/gen   # Main emits gen/Ring.sv
```

- The design's `Main` calls `ChiselStage.emitSystemVerilogFile` with firtool options
  `-disable-all-randomization -strip-debug-info` (without them, output has `RANDOMIZE` init blocks and
  `// @[Ring.scala 25:7]` source locators).
- Gotcha: `import chisel3.util._` brings a `circt` package into scope, so `circt.stage.ChiselStage` fails to
  resolve; use `_root_.circt.stage.ChiselStage`.
- firtool also emits `verification/` layer bind files and `filelist.f`; `build.sh` drops them (they're empty here,
  and they `` `include`` each other by bare name, breaking naive file globbing).
- Ports are flattened bundle paths (`io_in_0_bits_dest`); `clock`/`reset` (synchronous, active high, by default).
- The `<design>_dut` modules wrap the natural `Module` (bundles, `Vec`s, `Decoupled`) in a `RawModule` with
  `desiredName`, `clk`/`reset` IOs and `withClockAndReset(clk, reset)(Module(new Ring(...)))`, connecting each
  field to its port (`VecInit(ring.io.out.map(_.valid)).asUInt` packs a field across stops; a bundle IO such as
  `val imem = IO(new ImemPort)` flattens to `imem_addr`, `imem_data`). The wrapper is a second module in the output.
- A drop-in module with given ports (`designs/jpeg-input/chisel/`): a `RawModule with ImplicitClock with
  ImplicitReset` (overriding `implicitClock`/`implicitReset` with its own `IO`s, e.g. `clk_i` and a `Bool`, hence
  synchronous, `rst_i`) and `override def desiredName = "jpeg_input"`; each `IO` val is a port of its name
  (`val a, b = IO(Input(Bool()))` declares two). No adapter; firtool writes `gen/<desiredName>.sv`, one module.
  Gotcha: `:=` from a wider `UInt` silently truncates (`table := byte`, 8 bits into 2).
- Several modules from one source (`designs/jpeg-idct/chisel/`, two specializations of one parameterized
  `RawModule`): `Main` calls `emitSystemVerilogFile` once per module (each a separate elaboration) into the same
  `--target-dir`, giving `gen/<desiredName>.sv` each; `build.sh` needs nothing more. Each is fully specialized (Scala
  parameters leave no trace in the SV). `SInt` `*` is full width (32 x 13 bits gives 45), so matching a
  Verilog 32-bit product takes `(a * b)(31, 0).asSInt`; `SInt` `/` truncates toward zero, like Verilog's.
- `build.sh` passes `--jvm 17`: otherwise scala-cli uses `$JAVA_HOME` if set, and a stale one (e.g. pointing at
  a `java` binary rather than a JDK directory) fails the build with "Cannot run program .../bin/java/bin/java".
- `--server=false` avoids scala-cli's Bloop compile server, so each build compiles from scratch: ~3-5 s, mostly
  JVM startup and `scalac`. With the server (the default), rebuilds of small changes take ~1 s.
- The `@generic` variant (`designs/ring/chisel@generic/`) is `class Ring[T <: Data](n: Int, gen: T)`, the usual
  Chisel idiom (as in `Queue`/`Decoupled`): `gen` is a Chisel *type* (e.g. `UInt(16.W)`, not hardware; use
  `chiselTypeOf(x)` to get one from a signal), used for ports and registers. A bundle field `val data = gen` needs
  no `cloneType` (the compiler plugin clones parameterized bundles). Output is identical to the base.
- Clock gating: `withClock(gatedClock) { RegNext(x) }` puts registers on any `Clock`, and
  `chisel3.util.circt.ClockGate(clock, en)` is a clock-gate intrinsic, but firtool lowers it to an instance of an
  `EICG_wrapper` module it doesn't define (Rocket Chip's convention: the flow supplies a cell wrapper; firtool's
  `--ckg-name`/`--ckg-input`/... rename it). Chisel can only emit a Verilog definition through a black-box instance
  (a `BlackBoxInlineAnno` on a normal module is rejected), so the `@low-power` variant
  (`designs/ring/chisel@low-power/`) defines its own `ClockGate` as an `ExtModule` with `setInline` (mapping to
  sky130's ICG under `` `ifdef SYNTHESIS``). `BlackBox`/`HasBlackBoxInline` are deprecated since Chisel 7.5 in
  favor of `ExtModule`; firtool warns `unprocessed annotation: 'circt.VerbatimBlackBoxAnno'` but emits the file.
  `RegEnable(x, en)` gives an enable instead.
- Pipeline registers (`designs/riscv/chisel/`): `RegInit` of a `Valid` bundle whose init is a wire set to
  `DontCare` except `valid := false.B` resets only the valid bit (firtool drops resets to invalid values);
  `RegInit(0.U.asTypeOf(...))` would reset the whole payload. `MuxLookup` and `isOneOf` take `ChiselEnum` values;
  `Opcode.safe(bits)` casts a non-literal `UInt` without the non-total-cast warning.
- `Mem(n, t)` with combinational reads becomes a separate generated module (`regs_32x32`, reading
  `R0_en ? Memory[R0_addr] : 32'bx`); a 32-entry RISC-V register file keeps 32 flops for `x0` (never written, reads
  muxed to 0) that a `[1:31]` array avoids.
- firtool puts combinational logic that only feeds registers inside the `always @(posedge clock)` block, as
  `automatic` variables, which makes the generated SV harder to read.
- `chisel3.util.Queue` (`designs/uart/chisel/`): with the defaults (`pipe = flow = false`), `enq.ready` is `!full` and
  `deq.valid` is `!empty`, with a combinational read (a `Mem`), the classic FIFO; `Queue(enq, n)` returns the `deq`
  side. Its fullness is a `maybe_full` flag beside the two pointers (no count or wrap bit). Gotcha: `import MyEnum._` of
  a `ChiselEnum` with a value named `Data` (or `Bits`, ...) makes every use ambiguous with `chisel3._`'s type of that
  name.
- Writing one bit by a dynamic index, `v(i) := b` on a `Reg(Vec(n, Bool()))`, lowers to a `when(i === k)` per
  element, so each flop gets its own enable (n one-flop clock gates in the tool-gated flow; `designs/uart/chisel/`
  measured +10% power); `r := r.bitSet(i, b)` on a `UInt` register keeps one shared enable.
- firtool folds a one-bit register's constant writes into logic: `when(a) { r := false.B }.elsewhen(b) { r := true.B }`
  becomes `r <= ~a & (b | r)`, with no mux, so Yosys infers no enable for it (one flop each; `idle` in
  `designs/jpeg-output/chisel/`).
- Memories (`designs/jpeg-idct2d/chisel/`, `designs/jpeg-output/chisel/`): `SyncReadMem` lowers to a module
  (`<val>_<depth>x<width>`) that registers the read address and enable, not the data: its output is `'x` after a cycle
  without the enable (it can't hold a read), and it reads data written in the same cycle, even declared
  `SyncReadMem(n, t, SyncReadMem.ReadFirst)` (firtool 1.162 lowers it the same). For SystemVerilog's registered, held
  read (`if (en) q <= mem[a]`), use `Mem` (combinational read, also its own module) and `RegEnable(mem(a), en)`.
- `Queue(enq, n, flush = Some(f))` (or `hasFlush = true`) resets its pointers on `f` but still writes its RAM if
  `enq.valid` (a flushed FIFO's head, shown while empty, then differs); gate `enq.valid` with `!f` for a FIFO that
  takes no push during a flush. `deq.bits` is `ram(deq_ptr)` even when empty.
- A sub-block whose flush clears exactly its control state can take it as its reset:
  `withReset(rst_i || flush) { Module(...) }` (no flush port or logic). Several `IO(...)` vals in a `Module` give
  unprefixed port names (`in_valid`, `last`), and an enum-typed port (`IO(Input(Mode()))`) is a plain `[1:0]` port.
- Reusing a host-port component (a `RawModule with ImplicitClock`, e.g. jpeg-idct's `JpegIdct`) inside another
  design: connect its `clk_i`/`rst_i` like any port, and every input, even unused ones (`img_end_i := false.B`),
  or firtool reports it not fully initialized.
- Composing designs' sources in one directory (`designs/jpeg-decoder/chisel/`): scala-cli compiles every `.scala`
  into one default package, so each file's `object Main` goes (one stays), the `//> using` directives need appear
  only once, and same-named top-level types clash (two designs' `ChiselEnum`s named `Kind`: one renamed). A bundle
  named `Bits` clashes with `chisel3.Bits`.
- `withReset(r)` doesn't reach a `Mem`'s writes (memories have no reset): gate them with `!reset.asBool` where the
  reset also stops writes. A `Vec(3, ...)` read at a 2-bit index lowers to a 4-entry array whose index 3 reads
  element 0 (not `'x`).
- A bundle mixing `Input`/`Output` fields (a stream with its back-pressure, a request with its response) connects
  both ways with one `<>`; `Flipped(...)` on the other side.
- Instruction decode by pattern (`designs/riscv-change/chisel/`):
  `inst === BitPat("b0000100_00000_?????_100_?????_0110011")` (`_` is ignored, `?` is don't-care); a `Seq` of `BitPat -> ChiselEnum` pairs fed to `MuxCase` decodes a table.
  `UInt.rotateLeft`/`rotateRight` take a dynamic `UInt` amount. A whole-pipeline hold is one `when(!hold) { ... }`
  around the register updates (registers not assigned keep their value).

## Makerchip integration notes

- Compiling runs arbitrary user Scala (with JVM network/file access): server-side compilation needs sandboxing
  (container/gVisor-style), and ~1 GB of JVM, Scala, Chisel and firtool.
- Latency: several seconds cold; a persistent compile server (Bloop) or warm JVM brings it near 1 s.
- Errors: Scala compile errors point at the `.scala` source; elaboration errors are Scala exceptions with Chisel
  source info. For debug, keep firtool's `@[file line:col]` locators (drop `-strip-debug-info`) to map generated
  SV back to Scala; signal names follow Scala `val` names.
- Multi-file/library: normal Scala/Maven dependencies via `//> using dep`.

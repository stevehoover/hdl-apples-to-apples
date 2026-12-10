# Kanagawa

[Kanagawa](https://github.com/microsoft/kanagawa) ([programming guide](https://github.com/microsoft/kanagawa/tree/v1.4.0/doc),
[PLDI'24 paper](https://dl.acm.org/doi/10.1145/3656420)) is Microsoft's high-level, imperative hardware language
(C++-like syntax: classes, templates, lambdas) with **wavefront threading**: designs are classes whose methods
are executed by hardware threads, and the compiler schedules each basic block into a pipeline, inserts FIFOs on
branches and call sites, and derives valid/ready flow control. Used for Azure accelerators; MIT licensed;
open-sourced in 2025 (here: 1.4.0). The compiler is a Haskell frontend with a C++ backend that emits
SystemVerilog through CIRCT.

## Install

`install.sh` downloads the prebuilt Linux x86-64 release (41 MB; checksum pinned) into `tools/kanagawa`
(compiler, its `.k` library, and `runtime/rtl`, the SystemVerilog runtime that generated code instantiates) and
symlinks `tools/bin/kanagawa`. ~5 s. It deletes `bin/sandcastle` (the GPL docs generator, 152 MB), leaving 53 MB.

- Prerequisites: the binaries are dynamically linked against system `libgmp.so.10`, `libstdc++` and `zlib`
  (present on Ubuntu 24.04). Releases also exist for macOS arm64 and Windows, plus nightlies.
- The binary finds `libkanagawa-backend.so` via `RUNPATH $ORIGIN`, which works through the symlink.

## Use

```bash
kanagawa --backend=sv --base-library=$K/library/base.k --import-dir=$K/library -o out/ ring.k
```

- **No default library path**: without `--base-library`/`--import-dir` the compiler doesn't find the base library
  and fails with an unhelpful parse error on the first `template` (`unexpected "struct p"`).
- **`-o` is a filename prefix**, not a directory: `-o out/Foo` writes `out/FooFoo.sv`, and a missing directory
  gives `Failed to open output file (is it in use by another process?)`. `build.sh` uses `-o work/`.
- **Memory**: the default `-j` (all cores) peaks at 1.6 GB RSS even for the ring; `-j1` uses 210 MB, just as fast.
  ~2 s per build, nearly all of it frontend (the time is the same with no backend).
- **Output** per exported class: `<Class>.sv` (the core module, one module per basic block, one per register,
  "debug view" modules that `$display` method calls under `KANAGAWA_PRINT_DEBUG_VIEW`, and a `<Class>_EsiWrapper`),
  `<Class>_types.sv` (a package of typedefs), `RtlMap.json` and a path-length report. Every line carries a
  `// ring.k:26:9` comment locating it in the source. Names are kept (`_ring_element_3_value_data`); `[[name]]`
  sets module names.
- **Runtime library**: generated modules instantiate `Kanagawa*` modules (reset control, FIFOs, ...) from
  `runtime/rtl` plus a HAL (`hal/intel`, `hal/xilinx` or `hal/mock`). `build.sh` adds the ones the design uses,
  transitively, as `gen/kanagawa_rt.sv` (the ring needs reset control, the HAL's registers and the simulation
  string table: 612 lines, more than the design's own 413). It uses the vendor-neutral mock HAL, which refuses to
  compile unless `SIMULATION` is defined, and has an `initial` assertion without `translate_off`, which yosys-slang
  keeps and OpenSTA can't read; `build.sh` drops the guard and hides those blocks from synthesis.
- **Target device**: `--target-device=<name>` (default `mock`) loads the `hardware.*` modules from `device/<name>/` in
  each import directory. Every library device (the mock one and FPGAs) sizes FIFOs for FPGA RAMs (at least 32 entries,
  rounded up to a power of 2); for standard cells, an implementation can define its own device,
  `<impl>/device/<name>/hardware/config.k`, which `build.sh` selects (with the mock device's other `hardware.*`
  modules). It must define every constant `compiler.config` reads (it can't import the mock's `hardware.config`, the
  same module name), so it copies the mock's. `num_available = 0` in `memory_resources`, documented as "no limit",
  crashes the compiler (internal error in `MapMemoriesAndFifosToRams`).
- **Codegen bug** (1.4.0, also on `main`): a design with exactly one reset consumer declares `logic
  reg_rst_delayed;` but indexes it `reg_rst_delayed[0]` (a Verilator error); `build.sh` patches the declaration.
- **Port protocol** of an exported method `m`: inputs `m_valid_in` and `m_<arg>_in`, output `m_rdy_out`
  (backpressure, derived from internal FIFO occupancy); the result comes from a FIFO (`m_rden_in`, `m_empty_out`,
  `m_result_out`). `[[no_backpressure]]` drops `rdy`; `[[latency(0)]]` makes the method combinational (no `rdy`,
  no FIFO: `m_result_out` in the same cycle). Callbacks (function-typed private members) become outputs. Every
  module also has `rst_and_startup_done_out` and `stall_rate_*` ports (random stall injection, `--stall`). Ports
  have anonymous packed-struct types; Kanagawa reverses field order, so a struct's first field is in the LSBs, and
  array element `i` is at `[i*w +: w]`.
- **Reset**: `rst` is synchronous, active high, but after it deasserts the design stays in reset for a startup
  sequence (`KanagawaResetControl`: `HOLD_CYCLES` plus the reset pipeline's delay; 18 + 3 cycles for the ring),
  then raises `rst_and_startup_done_out`; callers must wait for it. `HOLD_CYCLES` is 2 × (longest basic-block
  pipeline + RAM bypass slots), so at least 12; `--reset-cycles` and friends only add to it. Member initializers
  are the reset values; they cover every bit (unnamed fields get `{}`), so resetting only an `optional`'s valid
  bit would mean splitting the member.
- Within a thread, reading a member after writing it sees the new value (sequential, last-write-wins semantics;
  only the final write reaches the register), so the ring snapshots `_ring` before its loop. Moving a write earlier
  silently changes what later reads see (a jpeg-input `_index++` moved into the state `switch` shifted every captured
  field by one); snapshot members in `const`s first.
- Types: integer arithmetic widens (`uint8 + uint8` is `uint9`); assignments narrow integers silently
  (`--Wconversion` warns, for initializers only); other mismatches are errors.
- **Clock gating** is documented (`effective-kanagawa`, "Power") as automatic, for ASICs: `--clock-gating=1` gates
  idle pipeline stages, `=2` also registers unneeded because of control flow, above `--clock-gating-threshold`
  bits, with a report. But 1.4.0 rejects any level above 0 ("Invalid -- clock gating level must be equal to 0":
  not yet implemented in the CIRCT backend), and without it pipeline data registers are free-running (a stage
  enable bit travels alongside the data), so there's no `@low-power` variant.

### The ring: matching a cycle-exact spec

The spec (one register per hop, a combinational same-stop exit, `in_ready = !up_valid`) is RTL-level timing, and
Kanagawa's execution model doesn't naturally express it:

- An ordinary exported method registers its arguments and returns through a FIFO (≥ 2 cycles), and its `rdy` is
  FIFO occupancy, not a function of the design's state. So no same-cycle exit, and no `in_ready = !up_valid`.
- A free-running process (a `[[reset]]` function looping forever, reading inputs through callbacks) runs one
  iteration per 3 cycles (the loop's back edge is a FIFO) and only starts ~27 cycles after reset. `atomic do`
  (one iteration per cycle) can't call callbacks ("Unsupported operation inside of atomic do-while loop").
- What works: a `[[latency(0)]]` exported method `tick` computes one cycle of the ring combinationally, with the
  ring registers as class members, written when the calling thread passes. The ring advances only when `tick` is
  called, so the adapter calls it every cycle (`tick_valid_in = 1`). `in_ready` and `out` are plain return
  values, so this uses neither the compiler's scheduling nor its flow control: it's RTL in Kanagawa syntax.
- **Component vs. module**: a `[[latency(0)]]` method can't call another class's non-`inline` method
  ("[[no_backpressure]] cannot be used with control flow"), and `[[latency(0)]]` callbacks are allowed only in an
  exported or extern class ("[[latency()]] attribute specified on callback ... of a non-{export/extern} class"). So
  each design's reusable class has an `inline` cycle method and plain callbacks, and a small exported class (the
  module tier) wraps it in a `[[latency(0)]]` method, flattening its arguments and result to the spec's ports
  (`RingDut`, `RiscvDut`, `UartDut`, `JpegInputModule`).
- **Reset**: the startup sequence makes Kanagawa's own `rst` unusable for the spec's reset (the testbench offers
  packets one cycle after a 4-cycle reset; with `rst` connected, those packets are dropped, and the test fails).
  So `tick` takes the spec's reset as an argument (which also resets only the valid bits), and the adapter ties
  `rst` low, relying on the runtime's reset pipeline powering up asserted (its flops have `INIT_VAL` 1, and the
  hold counter starts at 0 in Verilator). Fine in simulation and on FPGAs; not a real reset scheme for an ASIC.
- Cost: because state is written only by a passing thread, every ring flop gets an enable (`sky130 edfxtp`,
  gated by the internal reset), and the internal reset flop fanning out to all 76 enables is the critical path
  (2.45 ns vs. 1.47 for SystemVerilog); 9 more flops are the reset sequencer. Area is +54% vs. SystemVerilog.
  (`bin/compare` reports 9 flops: its count misses enable flops.)

### The riscv pipeline

The same approach: `[[latency(0)]] void tick(bool reset)` computes one cycle, the pipeline registers are
`optional<struct>` members and the register file a `uint32[32]` member (no initializer, so not reset). The
memories are `[[latency(0)]]` callbacks, which work inside a `[[latency(0)]]` method and map almost 1:1 onto the
spec's ports (`imem_addr_out`, `imem_result_in`; `dmem_addr_out`, `dmem_wstrb_out`, `dmem_wdata_out`,
`dmem_result_in`, plus an unused `<name>_valid_out`). Sequential semantics give the write-through register file
for free (WB writes `_regs` before ID reads it). The compiler's own pipelining doesn't fit: besides the ring's
findings (a loop's back edge costs cycles; `atomic do` can't call callbacks), it doesn't synthesize forwarding,
stalls or speculative fetch between threads. The library's RISC-V core (`processor.risc_v`) is a different
microarchitecture (branch target buffer; on one hart a 4-cycle mispredict and 2-cycle loads, with more harts
interleaved to hide hazards), with the memories inside. Its `processor.risc_v.isa` (format structs, an `Instr`
union, `decode_format`) would replace much of the design's decoder; the implementation writes its own, for
comparability. Results: +14% sky130 area and a shorter critical path (15.8 vs. 19.7 ns) than SystemVerilog;
6363 generated lines (the runtime included).

- **Miscompile** (1.4.0): in a template, `return cast<int<N>>(x);` into a wider return type *zero*-extends
  (`{20'h0, x}`); through a typed local (`const int<N> y = ...; return y;`), an explicit `cast<int32>(...)`, or
  outside a template, it sign-extends.
- Integer widening applies inside templates' arguments: `make_optional(c, a + b)` is `optional<uint33>`, which
  doesn't convert to `optional<uint32>` ("Invalid conversion"); write `make_optional<uint32>(...)`.
- (riscv-change) A size parameter is a class template parameter (`template <auto NREGS = 32> class Riscv`), and the
  pipeline-register structs and the free functions over them become templates too (`index_t<NREGS> rd`); calls
  deduce `NREGS` from a `Decoded<NREGS>` argument, so only a function deducing nothing (`decode<NREGS>(...)`) names it.
- A call's result can't be member-accessed (`highest_one(a).value` is a parse error, "unexpected '.'"); bind it to a
  `const` first. `data.bits` has `rotl`/`rotr`, `highest_one`/`lowest_one`, `pop_count` and `reverse_bytes` (Zbb's).
- A callback returning `optional<T>` is a natural ready/data response (step 5's `dmem_ready`): its port is
  `{data, valid}` (`is_valid` in the LSB).

### The uart

The same `[[latency(0)]]` method again (`cycle`): the UART's per-tick timing (divisor 1 is a tick every cycle),
`tx_ready` = FIFO not full, and a 3-cycle reset rule out threads for the same reasons as the ring. Inside it, the
sequential style fits: `Transmitter` and `Receiver` classes own their state (no initializers: the reset argument
resets only control state) and FIFO, with `if`/`switch` on a phase `enum`, and reading a member after writing it
gives the receiver's "increment the sample count, then test it" directly.

- **No library FIFO**: `data.fifo` (`FIFO`, `fifo_nb`) store entries in a `memory`, and a `[[latency(0)]]` (or
  `[[latency(1)]]`) method can't access a memory ("[[schedule()]] constraints are impossible to satisfy", "Cannot
  schedule basic block"); `FIFO`'s enqueue/dequeue are also non-inline methods, which it can't call, and neither
  has a clear (flush). The design's FIFO is a small class template over a register array. (`data.vector`, a register
  value type, could serve as a shifting queue, `front`/`erase(v, 0)`/`push_back`; untried.)
- `|=` and `+=` exist, `>>=` and `<<=` don't (a parse error pointing at the statement's start).
- `cast` between different widths is for integers only: `cast<uint9>(b)` of a `bool` fails ("Can't implicitly
  convert value of type bool to uint9"); `cast<uint1>(b) << i` works, since shifts widen (`uint1 << uint4` is
  `uint16`), as does `(1 << n) - 1` for a mask.

### The uart@sequential

`designs/uart/kanagawa@sequential`: transmitter, receiver and delivery threads (`[[async]]` loops started by a
`[[reset]]` function) that `wait` for tick counts, `data.fifo` FIFOs, a `transmit` method and a `received` callback.
RTL remains in a `[[latency(0)]]` method the adapter calls every cycle, the only way to read a wire every cycle or
drive one continuously. RTL simulation passes; gate-level simulation can't:

- **Threads need Kanagawa's reset and startup, which the spec leaves no room for.** Everything the compiler schedules
  (FIFOs between basic blocks, thread semaphores, the `[[reset]]` trigger) is initialized by `rst` and a startup
  sequence (`KanagawaResetControl`, 18 + 3 cycles here), during which nothing runs, not even the `[[latency(0)]]`
  method's writes; the testbench starts a frame on rxd a cycle after its 3-cycle reset, so with `rst` connected that
  frame is lost. With `rst` tied low (as for the base) and a soft reset, the design relies on the runtime's power-up
  values (`INIT_VAL`: the reset pipeline powers up asserted, so the startup runs at power-up), which RTL simulation and
  FPGAs have; synthesis for an ASIC drops them, so in the netlist the startup never runs, FIFO flags start as zeros
  and the threads never start. `--reset-cycles` trims the 3, but the hold is at least 12 cycles (2 × the longest
  basic-block pipeline), and it lives in the runtime's SystemVerilog, not the `.k` library, so there's no Kanagawa-level
  override like PipelineC's `one_hot.h` (turning initial values into a reset on the spec's reset): only editing the
  compiler's runtime would do. So only the base's style (a `[[latency(0)]]` method, no compiler-scheduled state) passes
  gate-level simulation under this spec.
- A `[[reset]]` function that never returns keeps `rst_and_startup_done_out` low (and exported methods not ready)
  forever; start long-running threads from it by calling `[[async]]` functions. A `[[reset]]` function can't call a
  callback ("must not call external functions"), but an `[[async]]` function it starts can.
- **Thread limits and the target device size the hardware.** By default a function admits 512 threads, so a loop got
  512-entry reorder buffers and FIFOs (and a ~500-cycle initialization stall); `[[max_threads(1)]]` on each
  single-thread loop fixes it. FIFOs between basic blocks hold each live variable and are at least the device's
  `min_fifo_depth` deep: 32 (an FPGA LUT RAM's depth) on the mock and every library device, which made 8,500 flops
  (314,000 µm², 27× the base). The implementation's own device (`device/asic`, see Use) drops the minimum: FIFOs as deep
  as the schedule needs (mostly 1 entry): 1,463 flops, 45,000 µm² (3.9× the base). Each `wait` or loop boundary still costs flops for its live
  locals: keep few (read members, such as the configuration, where used). `--stallable-pipelines` ("reduces FIFO
  depth") is rejected by the CIRCT backend.
- Back-to-back frames: the transmitter waits for whichever comes first, a byte (`_tx_fifo.count() != 0`) or the end of
  the last stop bit, and starts a byte that came first at that end, with no idle. Waiting for the end, then taking the
  byte and starting at the next tick left 4 ticks idle per frame (the loop's latency), for ~150 fewer flops.
- A thread reacts several cycles late (each loop back edge and basic block costs cycles): waiting for absolute tick
  counts keeps bit timing exact, but the receiver timestamps edges in the per-cycle method. An `if` around the whole
  frame made a rejected glitch's path back to the start ~22 cycles; an inner `do`/`while` for the glitch check, 4.
- `wait` runs its condition in an `atomic do`, which can't read memories: wait on `fifo_nb::empty()`, then `front()`
  and `pop()`. `fifo_nb::check_and_reserve()` (in an `atomic` block) tests for room without blocking, for dropping a
  frame on overrun.
- An `[[async]]` callback is a queue to the host (`<name>_<arg>_out`, `<name>_empty_out`, `<name>_rden_in`); reading
  it while empty underflows it (it then reads as never empty), so the adapter pops only when not empty.
- `println` becomes a `$write` in simulation; adding `$time` to the generated `$write`s is a quick way to see when
  threads act.

### The jpeg-input (a drop-in module)

`designs/jpeg-input/kanagawa` replaces a Verilog module under its name and exact ports. The same `[[latency(0)]]`
`cycle` method computes each clock cycle, now from the original's inputs (its arguments, `cycle_<arg>_in`) to its
outputs (a returned struct, `cycle_result_out`, an anonymous SV packed struct, first field in the LSBs), with the
original's synchronous `rst_i` as an argument. `inport_accept_o` depends on the downstream accepts in the same cycle,
which only a `[[latency(0)]]` method gives.

- **Names**: `[[name("...")]]` applies to exported and extern classes (the module name) but not to methods or
  parameters (a parse error, "unexpected '['"), the ports are always `<method>_<arg>_in`/`_result_out`, the clock
  and reset `clk` and `rst`, and every module has the `rst_and_startup_done_out` and `stall_rate_*` ports; so an
  exact Verilog interface needs a hand-written wrapper (`adapter.sv`). `build.sh` needs nothing new: the wrapper
  takes the module's name, and the exported class is `[[name]]`d otherwise.
- **Frontend bug** (1.4.0): comparing a local enum variable in a template call's arguments,
  `make_optional<uint8>(step == Step::Scan, b)` (with `const auto step = _step;`, or `const Step step`), fails
  with "Invalid conversion from `unresolved` to `bool`"; comparing the member (`_step == ...`), or binding the
  condition to a `const bool` first, works.
- Indexing a cast directly, `cast<bool[4]>(strb)[i]`, is a parse error; bind the cast to a `const` first. Casting an
  integer to an array (`cast<uint8[4]>(data)`) splits it LSB-first.
- `_frame = {.mode = Mode::Unsupported};` resets a struct member: fields a designated initializer doesn't name are
  `{}` (zero).

### The jpeg-idct (two modules from one template)

`designs/jpeg-idct/kanagawa`: a class template, `Idct<Coef, OutShift, OutIndex>` (a type, a value and a function
parameter), holds the inline `cycle` method, and a template wrapper is exported twice (`[[name("jpeg_idct_x_kanagawa")]]
export IdctModule<int16, 11, row_major>;`). One compile of the file emits a module (and `_types.sv`) per export, with
no module names shared, so `build.sh` needs nothing new.

- **A product of two variables can't be in a `[[latency(0)]]` method** ("[[schedule()]] constraints are impossible to
  satisfy", "Cannot schedule basic block"): `*` maps to the device's DSP intrinsics (`imul27`, 2-cycle latency on the
  mock device), while a product by a named constant becomes shifts and adds. A device without DSPs
  (`integer_mul_src_width = 0`, as for standard cells) crashes the compiler (internal error, `ir.cpp:6471`), and a
  `const` array's element is no constant here (`C[i]` in a `static for` still needs a DSP). So the IDCT multiplies
  each coefficient by its cosine, a constant, as it arrives, where the original registers both and multiplies later.
- **Compiler crash** (1.4.0): a generic function as a function template argument, e.g. the library's `id` (`inline
  auto id(auto x)`), fails with `Prelude.undefined` (in `Mangle.hs`); a concrete `uint6 row_major(uint6)` works. (And
  `import data.function` is warned "redundant", though without it `id` is out of scope.)
- Widening arithmetic isn't Verilog's: `(x * 181) / 256` and `(a + b) >> n` of `int32`s divide or shift the exact
  (wider) value, where 32-bit Verilog wraps first; to match it, narrow first (`cast<int32>(...)`, or pass it as an
  `int32` argument). The testbench's large coefficients reach both.
- Arrays don't widen (`int16[4]` to `int32[4]`: "Invalid conversion"), though their elements do. `switch` has no
  fall-through or case lists. Signed `/` by a power of 2 truncates toward zero, like Verilog's.

### The jpeg-idct2d and jpeg-output (composed sub-blocks)

Each sub-block is a class (or class template) with an inline `cycle` method, its inputs the arguments and its outputs
a returned struct (a template struct, `BufferOut<T>`, or the library's `optional<T>` for a FIFO's head); the top's
`cycle` calls them in dataflow order, passing one's result to the next. That composes correctly because every
sub-block's outputs are its registers' values (each returns them before writing its members); a combinational path
through a sub-block would need its method split in two (outputs, then update). Instantiation is a member declaration
and a call, with no connecting-signal declarations, so stitching costs about half of SystemVerilog's.

- **Memories are register arrays** (a `[[latency(0)]]` method can't access `memory`). Each element becomes its own
  register module instance plus an input and an output on the basic block, ~35 generated lines per element (36,000
  lines, 3.4 MB, for each design), though it still compiles in ~4 s. Yosys infers flops, no `$mem`; their count
  matches SystemVerilog's memories mapped to flops. Sequential semantics make a read after a write in the same call
  see the new data (write-through); a synchronous RAM reads the old, so read before writing.
- Struct and enum arguments become packed ports: `BlockId inport_id` (`{uint16 x; uint14 y; Kind kind;}`) takes the
  host's 32-bit id directly, first field in the LSBs.
- A `static for` inside a `static if` leaks its loop variable: a later `static for` with the same name warns that it
  shadows it (`--Wshadow`).
- A file declaring `module name { exports }` in the design's directory is importable (`import name`; `build.sh`
  passes the directory as `--import-dir` and compiles only files that export).

### The jpeg-decoder (stages composed both ways)

`designs/jpeg-decoder/kanagawa`: the reused stages and the new ones, one class each, composed as in jpeg-idct2d.

- **Ready signals flow back**: a stage's input accept (the bit buffer's, the dequantizer's block space, the IDCT's,
  the output stage's) is needed by the stage before it, which is called first. Each is an inline accessor method
  (reading the stage's registers) that the caller calls *before* the stage's `cycle`: called after, it would see the
  registers' next values (sequential semantics), silently. Likewise for a sub-block whose output decides one of its
  inputs (jpeg_mcu_id's end of image decides when a block starts).
- **Compile-time tables**: a function's result is never a compile-time constant (`const auto n = f();` can't bound a
  `static for`: "Could not deduce variable type"), nor is a `const` array's element, but an expression of constants
  is: a byte of a packed integer constant, `(BITS >> (8 * i)) & 0xFF`, bounds a `static for`. The rest of a table can
  be ordinary logic over constants (running counters, compares), which the compiler folds to constants. But writing
  an array at a computed index, even a constant-folded one, is very slow to compile (each Huffman table's ~160 such
  writes into a 256-entry array took ~6 s and ~1 GB, the decoder 85 s and 3.8 GB at `-j1`); OR-ing into a packed
  vector (`uint2048`) at a shifted position instead took the decoder to 20 s.
- `reinterpret_cast` converts between a struct and an integer of its width (`BlockId` and `uint32`); `cast<Mode>(u)`
  converts an integer to an enum.
- The frontend bug with enum comparisons in call arguments (jpeg-input, above) also hits `obj.cycle(..., state ==
  State::EndBlock)` with a local copy of a member enum: bind it to a `const bool` first.

## Makerchip integration notes

- **Dependencies**: a 53 MB self-contained install (14 MB compiler, 34 MB backend `.so`, 1.7 MB library, 0.7 MB
  SystemVerilog runtime); system `libgmp`, `libstdc++`, `zlib`. Simulating the output needs the runtime's
  SystemVerilog (and a HAL) on the Verilator file list; this repo's `build.sh` shows how to select the needed
  modules.
- **Latency**: ~2 s per compile even for tiny designs (frontend-bound; there's no persistent server mode).
  Use `-j1` on a shared server: the default parallelism costs ~1.6 GB of memory per compile.
- **Security**: compiling runs no user code beyond pure compile-time evaluation (templates, `static if`/`for`);
  file access is limited to imported `.k` modules on the import path. Resource limits suffice.
- **Errors and debug**: parse errors have line/column and a caret; type errors give only the file and line, with
  mangled type names (`@data@optional::optional<|@packet<|@4@16|>|>`). Generated SystemVerilog has a
  `// file.k:line:col` comment per statement and `RtlMap.json`, which could map waveforms back to source; the
  debug-view modules log each method call and return in simulation. Signals are per basic block and pipeline
  stage (`p0_stage1_enable`), so waveforms show threads moving through stages rather than the source's variables.
- **Multi-file/libraries**: modules (`module a.b {exports}` / `import a.b`) resolved via `--import-dir`; a rich
  standard library (containers, FIFOs, caches, floating point, a RISC-V core).
- **Interop**: exported classes become modules with the protocol above, so Makerchip would need protocol-aware
  wrappers (or `[[latency(0)]]`/`[[no_backpressure]]` methods for plain valid-only ports) and must honor
  `rst_and_startup_done_out`. `extern` classes import SystemVerilog modules with the same port conventions.

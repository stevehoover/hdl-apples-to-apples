# Silice

[Silice](https://github.com/sylefeb/Silice)
([documentation](https://github.com/sylefeb/Silice/blob/master/learn-silice/Documentation.md)) is a standalone HDL
with C-like syntax that compiles to Verilog, by Sylvain Lefebvre (Inria); the compiler is C++ (ANTLR parser) under
GPLv3, while the glue it emits into the Verilog and the example projects are MIT. Designs are **units**
(instantiated, always running in parallel) containing either an `always` block (one cycle, RTL-like) or an
**algorithm**: sequential code (`while`, `if`, subroutines, `++:` step operator) that the compiler turns into an FSM
following explicit, documented cycle rules, callable from other algorithms with generated start/finish handshakes
(`inst <- (args)`, `(outs) <- inst`). **Pipelines** are language-level: `->` separates stages, variables assigned in
a stage trickle down to later stages automatically, `^=`/`v=`/`vv=` control cross-stage visibility, and `stall`
inserts bubbles. Variables are flip-flops with sequential (C-like) semantics within a cycle; the compiler culls the
ones that don't need to be registers. Elaboration-time generation is a **Lua preprocessor** (`$$` lines, `$expr$`
splices), rerun at each instantiation with its parameters (`unit_name inst<N=4>`) and port widths
(`auto`/`sameas`/`widthof`). Mature for a mostly one-author project (developed since 2019, with many FPGA demos and
RISC-V cores and an FPGA-board-oriented build flow), but there are no releases or tags.

## Install

`install.sh` (no sudo) clones Silice at a pinned commit (shallow, plus the one needed submodule,
`src/libs/LibSL-small`), builds it with CMake, installs into `tools/silice` (`bin/silice`, frameworks under
`share/silice`) and deletes the source tree. ~70 s on 12 cores (5.5 CPU-minutes), ~100 MB of source and build tree
during the build; 13 MB installed.

Prerequisites: CMake ≥ 3.10, g++ ≥ 8 (C++17), git, and **`javac`**: the build regenerates the ANTLR parser from the
grammar with the bundled `antlr-4.7.2-complete.jar`, so a JDK is needed at build time (not at run time).

Gotchas:

- **No releases or tags**; pin a commit. `silice --version` reports `1.0.11` plus the git hash. The only prebuilt
  option is [`yowasp-silice`](https://pypi.org/project/yowasp-silice/) (WebAssembly, run from Python; last
  published March 2025). `install.sh` builds natively instead, for current code and native compile speed.
- The upstream script (`compile_silice_linux.sh`) runs `sudo make install` into `/usr/local`, and
  `get_started_linux.sh` also installs FPGA toolchains via apt. Neither is needed:
  `cmake -DCMAKE_INSTALL_PREFIX=...` works.
- The install prefix is compiled into the binary (`SILICE_DEFAULT_PATH`, used to find `frameworks/`), so the
  install isn't relocatable unless `--frameworks_dir` is passed (as `build.sh` does).
- Skip the other submodules (fat_io_lib, tinygpus, pybind11): they're for example projects and Python bindings.
- The build prints ~70 warnings from the bundled ANTLR 4.7.2 C++ runtime; they're harmless.

## Use

```bash
fw=tools/silice/share/silice/frameworks
silice --frameworks_dir $fw -f $fw/boards/bare/bare.v --export ring -o ring.v ring.si
```

`build.sh` compiles each `<src>/<top>.si`, exporting unit `<top>` with the empty `bare` framework (the one Silice
uses for exporting to Verilog), in a copy under `work/`, and copies the result to `gen/<top>.sv`. If the directory
has a `<name>.framework.v`, that is the host framework instead, and Silice compiles the `.si`'s unit `main` into it
with `--top <name>` (to `gen/<name>.sv`).

- **Drop-in modules** (jpeg-input): exporting can't name the module or its ports, but a host framework can, as
  board frameworks do: `$$pin.inport_data_i = 32 ...` declares the pins (names and widths: repeated from `main`'s
  port list), and `module %TOP_NAME% (%TOP_SIGNATURE% input clk_i, input rst_i); %WIRE_DECL% M_main main
  (.clock(clk_i), .reset(rst_i), %MAIN_GLUE% .in_run(1'b1), .out_done(), .out_clock()); endmodule` gets the ports
  of `main` that match pins, under their names (in alphabetical order), with directions from `main`. The clock and
  reset names are written in the framework (`$x$` splices aren't expanded there), and `$$pin` lines work in the
  `.si` too (the Lua state is shared). The output is the framework's module plus `M_main` (and `M_<unit>` for
  any sub-units), so two Silice drop-ins in one host would clash on `M_main`. Undeclared pins are silently left out of
  `%TOP_SIGNATURE%` (only the CL0006 warning says so). `pad` is a keyword.
- **Several modules from one source** (jpeg-idct's `jpeg_idct_x` and `jpeg_idct_y`): one framework per module
  (`<name>.framework.v`), each setting the module's parameters as `$$` variables (framework Lua runs before the
  `.si`'s, which reads them in `main`'s port widths and passes them on as instantiation parameters). `build.sh`
  compiles the `.si` once per framework and, when there are several, prefixes each output's own modules with
  `<name>_` (`jpeg_idct_x_M_main`, `jpeg_idct_x_M_jpeg_idct_M_main_idct`), so the outputs don't clash; each module
  is then the framework's module, `M_main` and the unit specialized for its instance.
- **The testbench's module** (`<design>_dut`) is made the same way: `<design>_dut.framework.v` (the module, with
  `clk` and `reset`) and, in the `.si`, `$$pin` lines plus a `unit main` with the spec's ports that instantiates the
  component with autobinding (`ring r(<:auto:>);`). The `$$pin` lines go in the `.si` when they use its `$$`
  constants (`pin.in_data = N*W` in the framework is "incorrect assignment to pin"). A registered `output` bound
  to an instance's (the uart's `txd`) stays a wire in `main`.

- **Speed**: ~0.05 s for the ring.
- **Output**: one Verilog file (SystemVerilog, in fact: it uses size casts like `2'(...)`), 455 lines for the ring.
  Each unit `u` becomes `module M_u` (per-instance specializations become `M_ring_stop_M_ring_stop_0` … , one module
  per instance when instantiation parameters or `auto` ports differ). Ports are prefixed `in_`/`out_`, and every
  module gets `clock`, `reset`, `out_clock` and, at the top, `in_run`/`out_done` (algorithm start/finish, unused by
  an always-block unit; the framework ties `in_run` high). Registers are `_d_x`/`_q_x` pairs updated in an
  `always @*` and an `always @(posedge clock)`; combinational outputs are `_t_x`; local expression variables become
  `` `define`` macros (`` `_c___block_1_valid``). Readable with effort; synthesis results are identical to the
  SystemVerilog baseline.
- Silice writes ~10 log files next to its input and output (`*.fsm.log`, `*.vio.log`, and `*.lpp`: the source after
  Lua preprocessing, per unit, useful for debugging `$$` code).
- Exporting a unit prints a `[deprecated] pin 'in_valid' is not declared in framework` warning per port and a
  "CL0006" change-log report: harmless with the bare framework. `--no-pin-check` doesn't silence it.
- **Clock gating** (`@low-power`): there's no gate primitive, but an instance can be bound to any `uint1` as its
  clock (`pkt_reg pkt<@gclk>(...)`), so the variant imports a Verilog clock gate (`import('clk_gate.v')`: sky130's
  ICG under `` `ifdef SYNTHESIS``, a latch model otherwise; Silice copies imported modules into its output) and
  clocks each stop's packet register with it. A parent output bound to an instance's output must be `output`, not
  `output!` ("using a mix of output! and output"); binding `clock` to the imported 1-bit port warns "bindings have
  inconsistent bit-widths" (harmless). Pipelines in algorithms do derive enables from validity: a stage's
  trickled variables load only while the stage is active, so bubbles don't load (but the ring isn't a pipeline).

Language gotchas hit writing the ring:

- **Sequential semantics within a cycle**: reading a variable after assigning it in the same always block gives
  the new value. Writing each stop's ring register in a `$$for` loop over stops in one always block therefore
  breaks: with one `uint4 ring_valid` vector, Silice reports "variable assignment leads to a combinational cycle"
  (it tracks whole variables, not bits); with a variable per stop it compiles and is *silently wrong* (stop i+1 sees
  stop i's next value; 19 flops instead of 76; simulation fails). The idiomatic fix, used here, is a unit per stop
  whose **registered `output`** is the hop's register (`always_before`/`always_after` would also work, but variables
  written in `always_after` can't have reset initializers).
- **`output` vs `output!`**: a plain `output` is registered (the parent sees it next cycle); `output!` is
  combinational. `in_ready`, `out_valid` and `out_data` must be `output!`.
- **Initializers decide reset**: `uint1 v = 0` resets (synchronously, `_q <= reset ? 0 : _d`), `uint1 v(0)` is only a
  power-up value (no reset), and `= uninitialized` neither, so only the valid bits are reset, as the spec allows.
- Expression trackers (`uint1 v <: expr;`) are now only allowed in unit bodies and preambles; inside always blocks
  use an initializing declaration (`uint1 v = expr;`), or get an error with a long migration note.
- **`auto` ports** (the `@generic` variant): the variables bound to them must be declared *before* the instance;
  with the declarations interleaved with Lua-generated instances (stop 0 binds stop 3's output), elaboration fails
  with the cryptic "cannot find value of 'UP_DATA_INIT' during instantiation of unit ''". An `auto` port bound to a
  slice (`in_data[32,16]`) takes the width of the whole variable, then errors ("selected width is smaller"), so use
  `sameas` for the other ports. `auto` local variables parse but fail ("cannot find value of '__BLOCK_1_S_SIGNED'");
  `sameas(x)` locals work. Exported units can't have `auto` ports, so the generic ring needs a concrete wrapper unit (`main`).
- **Widths**: assignments truncate silently (the linter's assignment-width warning is compiled out); binding width
  mismatches warn. Unsized constants are 32 bits.
- Per-stop replication is text generation: `$$for` loops with `$i$` spliced into names (`stop_$i$`, `valid_$i$`).
  Bindings connect instance ports to the parent's variables, so each hop needs a named variable in the parent (the
  compiler turns these into plain wires).
- Neither algorithms nor pipelines fit the ring: an algorithm adds an FSM and run/done handshake, and pipelines are
  linear (the ring is one stage with feedback around it). Cycle-exact logic like this is written with always blocks,
  as Silice's own optimization guidelines recommend for single-cycle logic.

Writing the riscv pipeline (`designs/riscv/silice/rv32i.si`):

- **Pipelines in always blocks** are how Silice's own pipelined CPUs (ice-v swirl and conveyor, in the Silice repo
  but not this install) are written, and the riscv follows them: one `always` block whose body is
  `IF -> ID -> EX -> MEM -> WB`. All stages are active every cycle; `stall` (and automatic bubbles) exist only in
  algorithm pipelines, whose FSM start-up and step rules make pinned cycle counts awkward. So the load-use stall is
  explicit: a stage holds by re-assigning its own outputs (in stage 0, `instr = hazard ? instr : imem_data` reads the
  value stage 1 holds), and bubbles and squashes are a `valid` variable that each stage ANDs. Signals for earlier
  stages in the same cycle (stall, redirect, bypasses) are `^=` assignments to unit-level variables; Silice orders
  the stages' logic itself ("pipeline stage 0 has to be after stage(s) 1 2 2" in its log).
- **`riscv` and `stall` are keywords** (Silice's built-in RISC-V soft-core blocks; the pipeline stall), so a unit
  named `riscv` gives "expecting something else" and a variable `stall` "surprised to find this here".
- **Stage scoping**: with braced stages (`{ ... } -> { ... }`) a variable declared in one stage isn't visible in the
  next ("variable 'rd' was never declared"), so swirl declares every trickling variable at unit level. The newer
  brace-less form (`... -> ...`, which Silice's change log now recommends) lets stage-local declarations trickle
  down, except (a bug) declarations after a `switch` in the stage: they're invisible in later stages; declare them
  before the switch.
- Verilog's signedness rules leak through: `alt ? __signed(a) >>> n : a >> n` is a logical shift (the unsigned arm
  makes the `?:` unsigned), as in SystemVerilog. Use an `if`.
- A table (`uint32 xregs[32] = uninitialized`) is flip-flops with combinational reads, the register file here (a
  `bram` would add a cycle of read latency).

Writing jpeg-idct (`designs/jpeg-idct/silice/jpeg_idct.si`):

- An `auto` input takes the binding's sign too: bound to `int16`, `int32 d = x;` sign-extends (`32'(x)`).
  Instantiation parameters (`jpeg_idct idct<SHIFT=11, TRANSPOSE=0>`) splice (`>>> $SHIFT$`) and select code
  (`$$if TRANSPOSE == 1 then`).
- There's no `/` operator (a syntax error), so the original's `x * 181 / 256` (rounding toward zero) is a
  `circuitry` adding 255 to negative products before `>>> 8`. A circuitry with a local, instantiated twice in a
  block, warns that the local "shadows a prior declaration" (harmless).
- Sequential semantics again: a pipeline whose stages share state registers (the butterflies) is written in one
  always block from the last stage to the first, so each stage reads its inputs before the stage feeding them writes
  them (and a register pair swapped in one step, `t0 = t0 + t3; t3 = t0 - t3`, needs a temporary).
- A `case` takes one value (`case 3, 4:` is a syntax error, and cases don't fall through), so indexes sharing a body
  either repeat it or take the `default`, with explicit empty cases for the rest.

Writing the uart (`designs/uart/silice/uart.si`):

- **Always blocks, not algorithms**: everything happens on baud ticks, which come every cycle at divisor 1, and the
  next bit or frame must start in the tick's cycle. An algorithm's control flow costs cycles of its own (entering a
  `while`, a `goto`, returning to an enclosing loop), and `++:` counts cycles, not ticks of a runtime divisor; an
  algorithm meeting the timing would be one single-cycle `while (1)` body, i.e. an always block. Silice's own UART
  (`projects/common/uart.si`) is likewise written in always blocks.
- An instance whose combinational output feeds its own input through the parent (the FIFO's `empty` deciding
  `pop`) is rejected as a combinational cycle "through instantiated unit". Declaring the outputs `output(!)`
  (documented only in that error message) skips the check.
- A width-generic unit: `input auto din`, `output(!) sameas(din) dout` and a table `uint$widthof('din')$ x[8]`.
- A variable bound to an instance input is a register like any other: a pulse (`pop`, `push`) needs a default
  assignment each cycle (`rx_push = 0;` at the top of the always block).
- With sequential semantics, a two-flop synchronizer is written last in the always block (`line = rxd1; rxd1 =
  rxd;`), so the logic above it reads the flops' current values.

Writing the uart's `@sequential` variant (`designs/uart/silice@sequential/uart.si`), in algorithms:

- A unit holds one algorithm, so two concurrent sequences (transmit, receive) are two units, each with
  `algorithm <autorun> { ... }` after its declarations and always assignments (`pop := 0;` makes a pulse).
- An algorithm can't count ticks itself without losing those that fall in its control-flow cycles (entering a loop,
  calling and returning from a subroutine), so its waits compare against a free-running tick count kept in the
  parent's always block (`while (~tick | ticks != at) {}`); then the overheads only shift the frame's start (back to
  back frames are 2 ticks apart at divisor 2, against none in the base).
- Arithmetic in conditions follows Verilog widths: with `uint4 at`, `ticks == at + 9` compares in 32 bits (Silice
  emits `at+9` unsized), so it never matches once `at + 9` passes 15. Store the sum in a `uint4` first.
- Subroutine locals with initializers are reinitialized at each call; a subroutine needs explicit `reads` for the
  unit's inputs it uses.

Writing jpeg-idct2d and jpeg-output (several units composed, memories):

- **`build.sh` compiles every top-level `.si`**, so a unit shared by `$include('common/idct_1d.si')` lives in a
  subdirectory (`$include` paths are relative to the including file).
- **Binding and tracker timing**: an instance input bound with `<:`, and an expression tracker `x <: expr`, see the
  bound variables' values *after* the parent's always block (Verilog `_d_x`), i.e. as updated this cycle; `x <:: expr`
  reads them as of the cycle's start (`_q_x`). A tracker over registers the always block updates (a `pop` from the
  output register's state) needs `<::`. A variable assigned at the top of the always block every cycle, before
  any update it reads, and bound with `<:`, is a plain wire.
- A parent output bound to an instance's output must be of the same kind: an `output!` to an `output!` ("using a mix
  of output! and output"). Partial autobinding works: `inst(a <: x, <:auto:>)` binds the rest by name.
- Unbound instance inputs are silently constant 0. Declarations need an initializer (`= uninitialized` for wires
  between instances). `always` is a keyword; an instance's name can't be reused for a variable.
- **`simple_dualport_bram`** (`addr0`/`rdata0` read, `addr1`/`wenable1`/`wdata1` write; ports set in the always
  block are wires to it) has a registered read every cycle and no read enable, so its read register can't hold.
  Its type can't be `sameas`: use `int$widthof('in_data_i')$`.
- A **table** (`uint64 written[4] = {pad(0)}`, reset like a scalar) is tracked as a whole: reading any element after
  writing one in the same always block is "a combinational cycle"; read into locals first. With `memories = true`
  the flow's Yosys infers tables (`_q_x[N]`, e.g. jpeg-idct's operand registers `a[5]`) as memories, which the RTL
  flop count leaves out until they're mapped. For bit flags, a flat vector avoids both: part-select writes at
  run-time indexes work (`v[{blk, idx}, 1] = 1;`, `v[{blk, 6d0}, 64] = 0;`) and stay flops, like SV's packed arrays.
- There's no standard FIFO (nor in the example projects' `common/`): FIFOs are hand-built (a table and pointers).
- `bitfield id_t { uint2 kind, uint14 y, uint16 x }` (first field most significant), read as `id_t(v).kind`.
  Multi-line Lua (`$$function value(k) ... $$end`, returning source text spliced as `$value(3)$`) works.

Writing jpeg-decoder (seven stages composed, `designs/jpeg-decoder/silice/`):

- **Cycle check through instances is conservative**: Silice assumes every `output!` of an instance depends on every
  input, so stages handshaking both ways (valid one way, accept or pop the other) are "a combinational cycle through
  instantiated unit" even when the outputs are registers' values. Declare such outputs `output(!)` (no check).
- `input` and `output` are keywords (not instance names). There's no `else if`: nest `else { if ... }`.
- A local initialized from an expression can't be reassigned (`v = v + x` is "a combinational cycle"): declare a
  second local.
- Sequential semantics bit twice here (a register read after its update in the same block, silently wrong). To
  audit, grep the generated Verilog for `_d_x` on right-hand sides: each is a read of an updated value.
- `$$` Lua variables are global across `$include`d files (a later file sees and can overwrite an earlier one's
  constants). A table that is initialized and never written is emitted as constant wires: a ROM
  (`uint6 zigzag[64] = {$table.concat(zigzag, ', ')$};`).

Changing the riscv core (`designs/riscv-change/silice/`):

- An instantiation parameter's default is Lua in the unit: `$$if not NREGS then NREGS = 32 end`.
- **A pipeline in an always block can't hold**: `stall` is rejected there, every trickling register loads every
  cycle, and wrapping the pipeline in `if (~hold) { ... }` doesn't hold it either (its registers still shift). To hold
  the whole pipeline, each stage re-assigns what it passes on from the next stage's values, published back with `^=`
  (`if (hold) { rd = mem_rd; }`; the ice-v swirl's idiom), which gives each register a hold path.
- `if (c) { x = e; }` on a variable first assigned in that stage doesn't hold `x`: its value otherwise is the
  stage's (uninitialized) input, so Silice loads `e` every cycle. `x vv= e` makes a register that later stages read
  the next cycle, which holds when not assigned.
- Locals can be re-assigned conditionally from other variables (`if (hold) { op = ex_op; }`), but not from
  themselves (`cpop = cpop + a[i,1]` in a `$$for` is "a combinational cycle"): build the expression in Lua instead
  (`$table.concat(bits, ' + ')$`).
- **Lua's `pairs()` order varies from run to run** (Lua 5.3 seeds its string hashes), and so does Silice's output
  for code generated by iterating a keyed table. Iterate lists with `ipairs()`.

## Makerchip integration notes

- **Dependencies**: one native binary (4.4 MB, links only libstdc++) plus the ~1 MB `frameworks/` directory
  (framework Verilog, BRAM templates, `memory_ports.si`). Building needs CMake, a C++17 compiler and a JDK; a server
  would build the pinned commit once. The YoWASP WebAssembly build (above) could compile in the browser.
- **Latency**: ~0.05 s per compile, no warm-up; no network.
- **Security**: compiling **runs arbitrary user code**: the Lua preprocessor has the full standard library
  (`$$os.execute("...")` runs a shell command at compile time, and `io` reads/writes files), so server-side compiles
  need sandboxing (or a patched Lua environment).
- **Errors and debug**: errors give file, line and a caret excerpt of the offending source; lines map back through
  the Lua preprocessor, so errors in `$$for`-generated code point at the template line. Messages range from clear
  ("variable 'out_vald' was never declared") to cryptic (the `auto` errors above), and the output is very verbose
  (framework settings, per-unit progress, change-log reports) to filter. There are no source maps, but generated
  names derive systematically from Silice names (`_q_dn_valid`, `_w_stop_0_dn_valid`, `in_`/`out_` prefixes) and
  instance hierarchy is preserved, so waveform signals could be demangled back to source names.
- **Framework model**: Silice appends a "framework" (Verilog glue that instantiates `main` and declares board pins)
  to the output. Makerchip could export units with the bare framework as here, or supply its own framework for a
  `main` unit, declaring its ports as framework pins (which CL0006 checks for).
- **Multi-file/libraries**: `$include('file.si')` (preprocessor-level), Verilog `import('x.v')` (instantiable
  modules) and `append('x.v')` (copied verbatim); no package system.

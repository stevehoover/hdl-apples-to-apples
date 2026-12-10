# PipelineC

[PipelineC](https://github.com/JulianKemmerer/PipelineC) (Julian Kemmerer; GPL-3.0) is a C-like HDL whose
compiler (pure Python, parsing with a vendored pycparser) writes VHDL. Its distinguishing feature is HLS-like
automatic pipelining: a pure function (no `static` locals or globals) in a `#pragma MAIN_MHZ` domain is pipelined
by the compiler, which iterates synthesis/timing runs (Vivado, Quartus, Yosys+nextpnr, built-in PyRTL or sky130
models, ...) until the function meets the clock target. Stateful, cycle-exact logic is written "clock by clock":
a `MAIN` function's body runs once per clock cycle with C sequential semantics, `static` locals are registers,
and locals are wires. Actively developed by one author, used for real FPGA projects (see its showcase). As of this
pin the repo is renamed *PypelineC*: a new Python front end, **Pypeline** (`@MAIN`, `Reg[T]`, factory-function
generics, native simulation), is where new features go, and the C front end used here is called "legacy".

## Install

`install.sh` shallow-fetches the pinned commit (there are no releases or packages) into `tools/pipelinec`
(111 MB; ~3 s) and links `tools/bin/pipelinec` to `src/pipelinec`. Nothing else to install: no pip packages
(pycparser is vendored), and it runs on the system `python3` (>= 3.8; 3.12 here). It needs a C preprocessor
(`cpp`, from the C toolchain the testbench already needs) and, for Verilog, GHDL from the
[OSS CAD Suite](../oss-cad-suite/README.md). Most of the checkout is examples and docs (52 MB); the compiler needs
`src/`, `include/` and `cache/` (committed operator-delay caches, ~38 MB together).

## Use

```bash
pipelinec ring.c --comb --no_synth --out_dir work                        # VHDL; work/vhdl_files.txt lists it
ghdl --synth --std=08 -frelaxed --out=verilog $(cat work/vhdl_files.txt) -e top > top.v
```

- Without a `#pragma PART` (and synthesis tool), there is no timing feedback, so no automatic pipelining:
  `--comb --no_synth` just writes the VHDL. The ring couldn't use pipelining anyway: its per-hop registers are the
  spec, and functions with state (`static`) are never auto-pipelined, only pure functions called from them.
- Gotcha: PipelineC's own `--verilog` does the same GHDL conversion, but takes ~30 s instead of ~0.2 s: its script
  runs `ghdl -i`/`ghdl -m` first, compiling every VHDL file with GHDL's code generator, including the generated
  `c_structs_pkg.pkg.vhd`, which is ~66k lines (conversion functions for every type and width) even for the ring.
  `build.sh` calls `ghdl --synth` directly.
- Gotcha: C identifiers pass into VHDL unchanged, so a VHDL reserved word as a name (the ring first had `in` and
  `out`) compiles in PipelineC but fails in GHDL, with errors in the generated package, far from the source.
  VHDL is also case-insensitive: the UART's enum constant `RX_DATA` and variable `rx_data` clashed ("cannot match
  function "rx_state_t_to_slv" with actuals").
- Gotcha: GHDL names the nets of VHDL record fields `\sig[field]`, escaped identifiers that OpenSTA's Verilog
  reader rejects ("Error: stoi": it parses `[field]` as a bit index), so `build.sh` renames them `\sig.field`.
- Ports: each `MAIN` becomes an instance in entity `top` (`--top` renames it) whose ports are `<main>_<arg>` and
  `<main>_return_output`, plus one clock per frequency, named for it (`clk_100p0`). A struct argument's or
  return value's fields become separate ports, nested ones too (`\uart_cfg.divisor`,
  `\uart_return_output.rx.data.data`); arrays, including arrays of structs, become vectors (a record's first field
  in the LSBs, element 0 in the MSBs). The documented alternative for flat, named ports is `DECL_INPUT`/`DECL_OUTPUT`
  globals, at the cost of packing code in the design.
- Exact Verilog ports, with no adapter: in the ring, RISC-V and UART, the component is a plain function with
  struct/stream arguments and return value, called each cycle by a `void` `MAIN` named `<design>_dut` whose ports
  are `DECL_INPUT`/`DECL_OUTPUT` globals (packing with `uint1_array4_le` etc.); globals declared after the component
  don't collide with its same-named locals (the UART's `static txd`). jpeg-input's `MAIN` reads and writes its port
  globals directly (the component is the module). `DECL_INPUT`/`DECL_OUTPUT` globals are ports
  named as declared (`uintN_t` is `[N-1:0]`); a clock gets its own name by `DECL_INPUT(uint1_t, clk_i)` plus
  `CLK_MHZ(clk_i, 100.0)` matching the `MAIN_MHZ` (the documented override of `clk_100p0`); `--top` names the top
  entity (`build.sh` reads extra pipelinec arguments from the implementation's `pipelinec.args`). A `MAIN` with no
  arguments and a `void` return adds no ports, and inputs reach outputs combinationally. Gotchas: every
  `DECL_OUTPUT` must be written ("Looks like variable x is never written?"); with C sequential semantics, outputs
  of registers must be assigned before the body updates them. Beside `module <top>`, the Verilog has a module per
  operator (`bin_op_minus_int9_t_int9_t_0clk_..._Barch`; 48 for jpeg-input), whose names would clash with a second
  PipelineC module's in the same build (`--module_prefix` avoids it).
- **Several modules** (jpeg-idct's `jpeg_idct_x` and `jpeg_idct_y`): `DECL_INPUT`/`DECL_OUTPUT` ports are global
  names, so one build holds one module with a given port name. An implementation with several `.c` files gets
  each built on its own by `build.sh`, as top `<file stem>` with its other entities prefixed `<file stem>_`
  (`--top`, `--module_prefix`); a shared header holds the logic, as a macro declaring a function per
  specialization (C has no generics, and a function's `static` locals are its registers, so it can't simply be
  called with different constants).
- No reset in the C front end: `static` registers get initial values (`reg [...] x = 0` in the Verilog: FPGA
  power-on values) and reset is ordinary logic (`valid & !reset`).
- PipelineC accepts a little non-C: arrays are passed and assigned by value (`ring_regs = next;`), and for-loop
  bounds must be constants (loops are unrolled). The ring snapshots next state in `next[]`, since with C
  sequential semantics a stop writing `ring_regs[i]` in the loop would be read by stop `i+1` in the same cycle.
  The same semantics would give the RISC-V register file its write-through for free (WB writing `regs[wb.rd]`
  before ID reads `regs[dec.rs1]`), but synthesis pays: the reads then share each register's write mux, and yosys
  infers a flop enable only from a hold path in the next-state mux, so the register file was 992 plain flops, and
  tool-gated power 8.1 mW against 4.4 with the write after the reads and an explicit bypass, as SystemVerilog's.
  Also, `regs[0]`, never written (the write excludes x0) but indexed by a variable, keeps its 32 flops: yosys can't
  tell its write enable is never set. Assigning it a constant (`regs[0] = 0;`) removes them.
- C subset gaps: no `switch` ("C ast node cannot be parsed to logic"), so decoders are `if`/`else` chains; enums
  become VHDL enum types, and comparing an enum constant with an integer (`x == OP`, `uint7_t x`) crashes the
  compiler (`UnboundLocalError`), so opcodes are `#define`s (as in PipelineC's own `include/risc-v/risc-v.h`).
  C99 designated initializers work, with run-time values (`wb_t w = {.valid = v, .result = r};`; unnamed fields
  are undefined).
- Compile-time parameters are preprocessor macros (`#ifndef NREGS` / `#define NREGS 32`), but the legacy CLI has
  no `-D` (its `cpp` call takes no user arguments), so a design defines a non-default value in its source, ahead of
  the core. A width derived from one can't name a type (`uintN_t` must be literal; `CLOG2()` is an expression), so
  `#if` picks it. Gotcha: a `typedef uint4_t reg_t;` is a distinct type, and assigning a `uint4_t` value to it fails
  ("drives LHS ... with different types? reg_t != uint5_t / Implement nasty casty?"): alias with `#define`.
- Bit slices and concatenation are builtins named by width: `x(31, 25)` (or `uint32_31_25(x)`), `uint7_uint5(a, b)`
  (concatenation, `a` in the MSBs), `uint8_4(b)` (replication). Gotcha: the `x(hi, lo)` form works only on a plain
  name (local or parameter): on a struct field, `mem.result(1, 0)` stops the parser with a Python exception,
  "('Bad func name?', 'riscv.c:201:56', ...)"; copy the field to a local, or use `uint32_1_0(mem.result)`.
- Library types come from macros: `DECL_STREAM_TYPE(T)` declares `stream(T)`, `{T data; uint1_t valid;}`
  (`stream.h` already declares `stream(uint32_t)`; declaring a type twice is a C redefinition error). The
  `@generic` variant follows the same style: `DECL_RING(name, n, dest_t, data_t)` is a multi-line macro. Inside
  it, use `/* */` comments: a `//` comment swallows the line-continuation backslash.
- Library FIFOs: `fifo.h`'s `FIFO_FWFT(name, T, DEPTH)` wraps raw VHDL with a registered output stage, so an
  entry is visible two cycles after it's written and the FIFO holds DEPTH+1 entries, and its C wrapper has no
  reset; the UART needs neither, so it declares its own FIFO with a `SKID_BUF`-style macro.
- `#pragma FEEDBACK x` lets a local be read before it's assigned (a combinational wire, e.g. a FIFO's pop, decided
  from the FIFO's outputs further down the body).
- Output: every operator is its own VHDL entity (`BIN_OP_EQ_uint2_t_uint32_t_0CLK_...`, `MUX_...`), so the
  Verilog is 891 lines of small modules. Names embed the C source position (`FOR_ring_c_l27_c3_..._ITER_0_MUX_
  ring_c_l29_c29_...`: file, line, column, loop iteration). The RISC-V core is 9.4k lines (0.9 MB) of Verilog,
  which Verilator takes ~50 s to build, against ~11 s for the SystemVerilog one.
- Width semantics are C-like and silent: `uint2_t a = x;` with `uint16_t x` truncates (`resize`), signed values
  are extended into unsigned ones, and `+` widens its result (as in Verilog).
- Build: ~3-4 s, nearly all Python parsing/elaboration (~1 s when rerun on an unchanged input in the same output
  directory, which caches the parse).
  The RISC-V core takes ~40-45 s: PipelineC builds each distinct operator (`BIN_OP_SR_int32_t_uint5_t`,
  `BIN_OP_LT_int32_t_int32_t`, the register file's 32-way `uint32_mux32`, ...) by elaborating its own C model of
  it, a few seconds apiece (the `... found:` lines of its log). The UART takes ~20 s (array reads and writes of
  its FIFOs' entry types, `uint9_mux8`, `VAR_REF_ASSIGN_rx_frame_t_...`).
- **Clock enables** (`@low-power`): a function called under `if (c)` is clock-enabled by `c`: the callee's entity
  gets a `CLOCK_ENABLE` port and its register process updates only when it's set (checked with a static
  accumulator). That's a clock-enable domain per call site, as enables (PipelineC has no clock gating), and it
  doesn't fit registers read every cycle, like the ring's (a call both reads and writes its state), so the variant
  writes `if (fwd) next[i].data = pkt.data;`, a feedback mux that synthesis turns into an enable (results identical
  to `systemverilog@low-power`).
- **Derived FSMs** (`__clk()` style; the UART's `@sequential` variant): `#include "f_FSM.h"` generates `f_FSM()`,
  a one-hot state machine with a start/return handshake, run by calling it each cycle from a MAIN (with
  `input_valid = 1` it restarts when `f` returns). Within a cycle, states run in program order: code runs on until a
  `__clk()` or a jump back (a loop's next iteration), each of which ends the cycle; inlined calls to helpers with
  `__clk()` cost no extra cycles here. Arguments are latched at the start, so a running thread sees per-cycle
  signals only through global wires (as in `include/uart/uart_fsm_style.c`); a global written by an FSM holds its
  value between writes, so a pulse needs an explicit clear after the next `__clk()`, and a level its value written
  at the thread's start.
- Gotcha: derived FSMs have **no reset** (nor does anything in the C front end): they start from their one-hot
  state registers' initial values, which ASIC flip-flops don't have, so in the gate-level netlist an FSM starts
  with no state active and never runs (gate sim fails). `build.sh` puts an implementation's headers ahead of the
  library on the include path, so `designs/uart/pipelinec@sequential/one_hot.h` overrides `ONE_HOT_REG_DECL`
  (`#include_next`, then redefine) to reload the initial state on the design's reset. The threads' own waits must
  watch for reset too, to abandon a frame.
- Gotchas: `return;` in a `void` FSM function generates invalid C (`return_output_FSM = ;`, a pycparser error in
  the generated header); `__io()` is not defined; `1 << n` (a `uint1_t` constant shifted) fails in generated
  operator code ("BIN_OP_SL_uint1_t_uint4_t.c ... before: resized_shift_amount"): shift a wider constant.
- **Composition** (the JPEG subtrees): every call of a stateful function is an instance with its own registers
  (`cx_buffer(...)` called twice is two buffers), so sub-blocks are functions taking their inputs and returning a
  struct of outputs; a parameterized one is a macro declaring a function per specialization (as `ram.h` and
  `stream.h` do). With C's sequential semantics, a sub-block computes its outputs from its registers before
  updating them, so blocks without combinational input-to-output paths are simply called in data-flow order.
  Signals flowing against that order (jpeg-decoder's accepts, bits consumed, lookup results) are locals marked
  `#pragma FEEDBACK x`: read before the call that assigns them, they're wires carrying the value assigned later in
  the cycle. The same order hazard inside a block: a register read after its update in the body sees the new value
  (the decoder's first bug: a state machine testing a counter updated above it).
- **Compile-time tables** (jpeg-decoder's Huffman tables and zig-zag order): PipelineC folds every operator whose
  inputs are constants, through scalar locals (not array elements or struct fields), and a `for` or `while`
  condition need only be constant when evaluated, so loops over scalar constants compute a table at compile time
  (wide literals, e.g. a `uint128_t` of 16 byte counts, give per-iteration constants by shifting). Gotcha: that
  evaluation ignores C's widths (a constant assigned or cast to `uint8_t` keeps its full value; VHDL's `to_unsigned`
  truncates only later), so a loop relying on wraparound runs away (a Python error, "Exceeds the limit (4300 digits)
  for integer string conversion"): mask explicitly (`& 0xFF`). A local array filled at constant indexes, then
  indexed at run time, is a ROM. The decoder's four Huffman tables take ~25 s of its ~5-minute build.
- **Verilator miscompile** (jpeg-decoder): with the 2-D IDCT feeding jpeg-output's buffers, a 2-D plain array
  (`ram[blocks][64]`) lost writes in Verilator 5.055 (devel) at its default optimizations, though each block passed
  alone, and with the other's SystemVerilog: correct with `-O0`, `-fno-dfg` or `-fno-gate`, and probing the failing
  comparator hid it. A flat array (`ram[64 << B]`, its address concatenated) avoids it. Suspect the simulator when
  blocks that pass alone fail composed (bisect with hybrids: PipelineC blocks as separate builds in the SV design).
- **Memories**: a `static` array's built-in RAM, `<array>_RAM_DP_RF_0`/`_1(read address(es), write address(es),
  data, write enable)` (an address per dimension), and `include/ram.h`'s RAM macros become GHDL memories, but GHDL's
  Verilog writes the memory with a blocking assignment in one `always` block and loads the read register in another
  (whenever the read has an enable, including the RAM's own clock enable), so in Verilator a read of the address
  written in the same cycle returns the new value, where the VHDL (and synthesis) returns the old. jpeg-idct2d's
  banks never collide (a block is written only when it isn't being read), so they use `_RAM_DP_RF_0` and their own
  read registers; jpeg-output's RAMs are read every cycle at any address, so they're plain arrays (read before the
  write, in C order), which PipelineC builds as registers with an array-wide mux per access: a 4-minute build and
  75k lines of Verilog (and a 6.8 GB `sim.vcd` from the flow's simulation; jpeg-idct2d's, 2 GB).
  The built-in RAMs (`_RF_0`/`_1`/`_2`: read latency) take no read enable, so a registered read that holds is
  `_RF_0` plus a register loaded under the enable (jpeg-idct2d); `ram.h`'s `_1` RAMs have read enables (raw VHDL,
  one flat address).
- Gotchas: the parse cache (`<out_dir>/<file>.c.parsed`) is reused whenever it exists, even if the source or a
  header changed (it's keyed by file name only), so a rebuild in the same output directory must delete it (the flow
  clears `work/`); `x[i] |= y` is unsupported on an array element ("TODO: Unsupported assignment |="); `int32_t +
  int32_t` is `int33_t`, and narrowing a signed value is VHDL's `resize`, which keeps the sign bit (not C's
  wraparound), but it still drops the extra bit (`(int32_t)(a + b) >> 11` has 21 significant bits, not 22); `1 << B`
  as an array size works but warns ("Unclear output type for integer promoted bitshift left").

## Makerchip integration notes

- Runtime: Python 3 plus the compiler's `src/`, `include/` and `cache/` (~38 MB), `cpp`, and GHDL for Verilog
  (Makerchip would need GHDL anyway for VHDL). Network not needed.
- Compiling runs no user code: C is only preprocessed and parsed. But `cpp` will `#include` any file the server
  can read (and echo parts of it in errors), so confine file access. (The Pypeline front end, by contrast, runs
  arbitrary user Python.)
- Latency: ~3-4 s per compile cold for the ring (~45 s for the RISC-V core; see Build), ~1 s for an unchanged
  design with a kept output directory, plus ~0.2 s (ring) to ~1.3 s (RISC-V) for GHDL. Automatic pipelining is a different regime: repeated synthesis and timing runs (minutes), so it suits a
  batch job, with `--comb` for interactive work.
- Errors: syntax errors are terse ("pycparser says you messed up: ring.c:5:3: before: return"); semantic errors
  are Python tracebacks ending in a message with `file:line:col` ("It looks like variable zz is not defined?").
  Errors inside a macro (e.g. `DECL_RING`) point at the invocation line with a column into the expanded text.
  Some mistakes pass PipelineC and only fail in GHDL (reserved words, above).
- Source mapping: signal names carry C line/column, and survive GHDL into the Verilog, so waveform signals could
  be mapped back to C expressions; but they're long and per-operator (`..._return_output`, `_left`, `_right`),
  so a waveform view would want to filter or rename them. PipelineC also writes `diagram.html` (design diagram).
- Multi-file: C `#include`, resolved relative to the source and the compiler's `include/` (its libraries: streams,
  handshakes, FIFOs, RAMs, AXI, CDC); one top `.c` file per build.

# Pyrope

[Pyrope](https://masc-ucsc.github.io/docs/pyrope/) (Jose Renau, UC Santa Cruz) is a standalone HDL with modern
syntax (`mod`/`fn`, `const`/`mut`/`reg`, comptime evaluation, type inference, tuples) whose compiler is
[LiveHD](https://github.com/masc-ucsc/livehd) (BSD-3), a research infrastructure for fast incremental synthesis
and simulation. Pyrope was in the DAC 2020 session; its syntax has changed substantially since (the session's
`::{ }`/`$`/`%` code no longer applies). Research-grade and fast-moving: LiveHD has no releases, and its CLI
(`lhd`) is new.

## Install

No prebuilt binaries or images, so `install.sh` builds `lhd` from source at a pinned commit with Bazel:

- Bazel via `bazelisk` (in `tools/bin`; Bazel's version comes from LiveHD's `.bazelversion`, downloaded into
  `~/.cache/bazelisk`). LiveHD needs C++23 (`<print>`, GCC >= 14), so GCC 15 comes from conda-forge via
  micromamba (`tools/pyrope-env`, ~1 GB). No sudo.
- The build compiles LLVM, ABC, Yosys, cvc5 and more from source: ~13,000 Bazel actions, ~40-60 min on 12 cores
  and ~10 GB of Bazel output, which `install.sh` deletes after copying out the 250 MB `lhd` binary
  (`tools/livehd`). Reinstalling means rebuilding.
- Gotchas:
  - Bazel's output root must be outside any Git work tree (`~/.cache/a2a-livehd-bazel`, not `tools/`): cvc5's
    bundled CryptoMiniSat build looks for the nearest enclosing `.git` and fails on a repo with no commits.
  - `--define livehd_abc=false` (meant to skip ABC) fails at this commit: `lhd/lhd_kernel_synth.cpp` includes
    `pass/abc/abc_salt.hpp` unconditionally. The default configuration builds.
  - An interrupted build resumes from Bazel's cache (rerun `bin/install pyrope`).

## Use

```bash
lhd compile ring.prp --emit verilog:ring.v --workdir work
```

- Diagnostics and the run summary are JSON lines (machine-readable, with source spans). Without `--top`, every
  `mod` of the file is emitted (`build.sh` relies on that); `--top ring` warns "using 'ring.ring'" (entities are
  namespaced by file), harmlessly.
- The testbench's module wraps the component in the same file: `pub mod ring_dut(clk:Clock, reset:Reset, ...)`.
  Declaring `Clock`/`Reset` ports ends implicit forwarding to clocked children ("has no clock to forward
  (needs_clock bug)"), so the call passes them by name: `(in_ready, out_valid, out_data) = ring(clock=clk,
  reset=reset, in_valid, in_dest, in_data)` (outputs destructure by position). A child output's latency (`@[1]`)
  must be declared again on the wrapper's.
- ~0.03 s for the ring (a native binary; LiveHD also caches incrementally in the work directory).
- Output: flat ports (`[N]Unsigned(bits=W)` becomes `[N*W-1:0]`, element 0 in the LSBs), `clock`/`reset`
  (synchronous, active high), and netlist-style internals (`mux_60`, `and_88`, `__array_view_dout_0`).
- Semantics gotcha: reading a register **array** (`reg r:[N]T`, which is a memory) *after* writing it in the same
  cycle gives the new value, because memories default to `ordering="program"` (`"old"` reads the committed value,
  `"fwd"` always the new one), so the ring first copies last cycle's values (`const old_valid = ring_valid`).
  Without that, each stop sees the previous stop's update and the ring collapses into combinational chaining (the
  testbench catches it). Scalar and tuple `reg`s don't do this: a read anywhere gives the current value, and
  writes land at the cycle boundary (the riscv relies on that, and on `ordering="fwd"` for its write-through
  register file).
- Memories (`reg regs:[32]U32`) become instances of LiveHD's `cgen_memory_<R>rd_<W>wr` wrappers, which the output
  `` `include``s rather than defines; `build.sh` copies them from the LiveHD checkout's `ware/rtl/` into
  `gen/include/`. On iCE40, Yosys maps the riscv's register file to 4 `SB_RAM40_4K` (the transparent read plus
  the ID→EX register become a synchronous read port), so it uses 1,602 LUTs against 3,145-3,540 for the
  SystemVerilog, Silice and Spade versions, which write the write-through mux out by hand.
- Tuple literals don't pun field names: `id = (valid=true, pc, instr=imem_data)` is "tuple assignment to `id` does
  not provide field `pc`" (write `pc=pc`), although call arguments do pun.
- `x#sext[..]` (open range) fails with "`.[bits]` of the value is nil" on a typed `comb` input, or on a packed tuple
  of slices (`(i#[7..<12], i#[25..<32])#sext[..]`) of an untyped alias; explicit ranges (`#sext[0..<12]`) work.
- A `comb` called inside a `match` arm becomes an instance with a `__valid` input (the arm's condition). `match` on
  a one-hot `enum` held in a register warns "Hotmux control exclusivity ... could not be proven — kept as a runtime
  check" (the register could hold any bits).
- `lhd sim` segfaulted on a 15-line `test` block at this commit (compiling the same module to Verilog works).
- Bug: a `type` alias as an array **port**'s element type (`a:[4]D` with `type D = U2`) fails with
  "unresolved reference '%..._i0' — it has no driver"; the same alias on a `reg` works. The ring writes port
  types out in full.
- `reg x = nil` declares a register without reset.
- **`@generic`**: `mod ring<T>(..., in_data:[N]T) -> (..., out_data:[N]T@[0])` with `reg ring_data:[N]T = nil`,
  called as `ring<Unsigned(bits=16)>(...)` by `ring_dut`; same netlist as the base. Findings at this commit:
  - T must be bound at the call: inference from the `[N]T` port fails ("generic `T` ... is unbound").
  - Untyped `mod` inputs (documented as per-call-site templates) can't type the ring's feedback register: an
    untyped `reg ring_data = nil` gives "unresolved reference ... no driver", and `reg ring_data:[N] = nil` says
    "element type ... could not be inferred ...; otherwise declare it `[N]T`".
  - A tuple payload (`T = (data:U16, tag:U3)`) fails with "whole-tuple operation on `ring_data` cannot be
    scalarized" (the mux of whole tuples read from a tuple-typed register array); the same ring written for the
    tuple type without generics fails the same way, so it's a tuple limitation, not a generics one.
  - Call arguments pun by name: `ring<...>(in_valid, in_dest, in_data)` works because the variables match the
    parameter names; `ring<...>(in_valid, in_dest, p)` is an error ("argument `in_data` must be named").
- **Clock gating** (`@low-power`): `const g = Clock(clock_pin=clk, enable=en)` is the language's clock gate (the
  only derived clock), used as `reg r:T:[clock_pin=g]` or passed to a child's `Clock` input. Separate clocks need
  separate registers (not an array), and arrays of `wire`s aren't supported, so the variant has a `stop` module per
  stop holding the ring register it reads, clocked when the upstream stop forwards. A module with two clock
  variables must pin every register (`clock_pin=clock` on the valid bit). (A stateful child called under a runtime
  `if` also gets a gated clock, derived from the condition, but its outputs are only seen in cycles it's called.)
  lhd emits each gate inline (a latch on `!clk` and an AND), which Yosys maps to `dlxtn_1` + `and2_0`: functional,
  but not an ICG cell, and the latch's half-cycle timing reports a 6.27 ns critical path. lhd has no option to emit
  a gate module (its own `lhd synth` maps them to the Liberty's ICG), so `build.sh` replaces the inline gates with
  a design-supplied `clock_gate` module (`clock_gate.v`: sky130's `dlclkp_1` under `SYNTHESIS`). With it: 4 ICGs,
  2521.2 µm², 0.427 mW, 1.43 ns (base 2434.8 µm², 0.488 mW, 1.47 ns), the same as Bluespec's `@low-power`.

Writing the uart (`designs/uart/pyrope/uart.prp`):

- `tick` is reserved (the `test` cycle loop), also in design code: "'tick' is reserved, so it cannot be a variable
  name".
- A FIFO `mod` instance whose input depends on its own outputs (`pop` from `empty`) works through a `wire`; no
  false combinational loop is reported.
- A `reg` output written every cycle (`reg rx_overrun:Bool@[1] = false`) must be declared `@[1]` ("lands at
  cycle(s) (1,1) but (0,0) is declared"); one written conditionally (`reg txd:Bool@[0] = true`) is `@[0]`.
- An enum entry and a variable differing only in case (`Parity`, `parity`) warn (`name-case-collision`).
- `lhd pyrope fmt` sorts a `mod`'s ports alphabetically and expands one-line `if`s; the code here isn't formatted
  with it.
- Flow artifact (tool-gated power): LiveHD's memory wrapper declares its array `(* ram_style = "block" *)`, which
  makes Yosys infer a memory despite `--no-implicit-memories`; `memory_dff` folds each FIFO's `rd` pointer into the
  read port and `memory_map` re-extracts it as a second 3-bit address register **without** its enable, clocked
  every cycle (+6 flops). The same netlist with the attribute removed: 0.266 mW tool-gated instead of 0.281 (SV
  0.252). The rest of the gap is diffuse next-state/enable logic of lhd's netlist-style output.
- `enum` is one-hot by default (`reg tx_state:Tx` is 5 flops; SV's is 3). `enum Tx:U3 = (...)` numbers it
  sequentially, but measured worse tool-gated (0.293 mW vs 0.281), so the uart keeps the default.

Writing the jpeg-input drop-in module (`designs/jpeg-input/pyrope/jpeg_input.prp`):

- The exact Verilog interface comes natively: `pub mod jpeg_input(clk_i:Clock, rst_i:Reset, ...)` in
  `jpeg_input.prp` emits `module jpeg_input` with the ports' names, in order (clocks and resets bind by type, so
  `clk_i`/`rst_i` replace the minted `clock`/`reset`; synchronous, active high); `[4]U8` and `[4]Bool` ports are
  flat `[31:0]`/`[3:0]`. No adapter, one file, no extra modules (combs are inlined).
- A tuple `reg`'s reset value must be a tuple literal: `reg h:Header = cleared` with a `comptime const` (or a
  comptime `comb` result) is "initializer is not a compile-time constant". `reg h:Header = nil` plus
  `if rst_i or ... { h = cleared }` works.
- Passing a tuple-typed value to a `comb` input (`comb f(h:Header)`, `f(h=header)`) fails with "unknown argument
  `h`"; pass the fields. `Unsigned(t.mode)` of an enum-typed tuple field is "cast-not-typed"; `t.mode#[..]` works.
- A runtime index into an input array (`inport_data_i[lane]`) emits `assert ... $error("array index out of
  range")` in `always_comb` blocks, even when the index type covers the array.

Writing jpeg-idct (two drop-in modules from one generic `mod`, `designs/jpeg-idct/pyrope/jpeg_idct.prp`):

- `mod idct<D, SHIFT, TRANSPOSED>` (a type and two constants) mints one Verilog module per binding
  (`idct__Bool_Bool_U3_S0_SHIFT_11_TRANSPOSED_false_h18ec8624`), each called by a thin `pub mod`. Generic arguments
  must be named when one is a type ("a positional type generic argument ... is ambiguous"), and D isn't inferred
  from a `[4]D` port. A call's outputs destructure by name, not position: `(outport_valid_o=out_valid, ...) =
  idct<...>(...)`.
- The reg-array read-after-write rule bites pipelines: with `m = p` written before the code reading `m`, that code
  sees `p`, a cycle early. Writing the stages last to first fixes it.
- `wrap` can't narrow into an array entry (`wrap p[i] = a[i] * c[i]`); `p[i] = (a[i] * c[i])#sext[0..<32]` does.
  `U1(x)` of a reg-array element fails ("has no scalar operand"); a concat into an output through an `if`
  expression needs the `if` as statements ("a concat's destination must declare ... width"). `reg (a:S32 = 0, ...)`
  isn't syntax: one `reg` per line. Signed `/` is Verilog's (rounding toward zero).

Writing jpeg-idct2d and jpeg-output (generic sub-block `mod`s called from the `pub mod` top):

- A reused generic `mod` can't live in its own file: `build.sh` compiles each `.prp` alone, and a file with only a
  generic `mod` fails ("no synthesizable modules to emit"). jpeg-idct2d copies the 1-D IDCT into its one file.
- A call returns a named tuple: `const blocks = block_buffer<...>(...)`, then `blocks.out_valid` feeds the next
  call. No connecting signals need to be declared.
- A `comb` call's result can't be a concat lane ("concat lane ... has no declared bit width"). Bind it to a typed
  `const` first, or use arithmetic (`blk * 16 + offset(idx=i)`).
- Small register arrays used as plain registers (`reg rd_data:[4]D`) also read in program order: give them
  `ordering="old"`. Indexing one element by element in a loop elsewhere made lhd emit it as a
  `cgen_memory_4rd_4wr_nofwd` instance, which Yosys infers as flops without enables. Reading it whole first
  (`const data = rd_data`, then `data[k]`) gives inline flops with enables.
- Nested `comb`s and `for` loops over runtime state may become separate Verilog modules with unprefixed names
  (`chroma_pos`, `__loop0`).
- `const kind:Kind = id#[30..<32]` turns bits into an enum (`enum Kind:U2`), and an enum can type a top-level port
  (`img_mode_i:Mode`, 2 bits).
- No standard FIFO (or other library block): `std` holds only builtins (`std.clog2`, `std.readmemh`,
  `std.testplusarg`, `std.valueplusarg`), so FIFOs are hand-built around a register array (the memory primitive).
  A 2-D register array (`reg mem:[4][64]D`) becomes one memory with a read port per read (`cgen_memory_4rd_1wr`,
  256 words), not four.

Writing the jpeg-decoder (`designs/jpeg-decoder/pyrope/jpeg_core.prp`, the reused designs and the new stages in
one file):

- Enums are file-wide, so two reused designs' `enum State`s collide in one file; an `enum` can be declared inside a
  `mod` body instead. Names differing only in case across the file (`Kind.Y` and a field `y`) warn.
- Compile-time tables: a `mut t:[] = nil` grown with `++=` in a `comb` (or at file scope) evaluates (`cputs` shows
  it) but fails to lower once hardware uses it ("memory ... element type or size could not be inferred"). Plain
  comptime integers fold anywhere, so the Huffman tables keep their symbols in one integer, a byte each, and the
  lookup `comb` loops over the codes at compile time. A `comb` returning a typed array (`-> (order:[64]U6)`)
  filled at constant indexes works as a `comptime const` ROM. (`t ++= (a=1, b=2)` splices the fields; append an
  entry as `t ++= [(a=1, b=2)]`.)
- A register array indexed by a `U2` must have 4 entries ("index may reach 3"); an entry never written is dropped
  by synthesis. Read whole (`const preds = dc_pred`, then `preds[kind]`) and written at constant indexes, it's
  plain flops rather than a memory wrapper.
- A body `reg` written every cycle and read directly by an output lands `@[1]` ("lands at cycle(s) (1,1)"); `@[]`
  opts the output out of the check (the DQT's and DHT's registered valids).
- A sub-`mod` declaring `clk_i:Clock, rst_i:Reset` (as the drop-in designs do) is called with them punned,
  `jpeg_dqt(clk_i, rst_i, ...)`, and can read its reset (e.g. to keep a RAM write out of reset). A call's outputs
  destructure straight into the caller's outputs and wires, renaming where needed: `(output_accept=inport_accept_o,
  outport_valid_o, ...) = jpeg_output(...)`; `const (img_start_i=img_start_o, ...) = input` names fields so later
  calls pun them.
- A `wire` closes each backward handshake between sibling calls (`wire bits_pop:U6 = nil`, driven after the
  consumer's call); no false combinational loops.

Changing the riscv (`designs/riscv-change/pyrope/riscv.prp`):

- A size parameter is a constant generic with a default, `pub mod riscv<NREGS=32>(...)`, bound at the call
  (`riscv<NREGS=16>(clock=clk, ...)`). Without `--top`, lhd emits the default binding (`module riscv`) as well as the
  bound one (`riscv__U32_U32_NREGS_16_h...`). A body-local `type Reg = Unsigned(bits=std.clog2(NREGS))` types the
  register numbers; the file-scope pipeline tuples take it as a type generic (`type Ex<R> = (..., rd:R)`, used as
  `Ex<Reg>`), and a `comb forward<R>(r:R, ...)` infers `R` from its typed arguments.
- Binary literals need a sign: `0b0100000` is an error ("use `0ub0100000`"); write `0ub...`.
- A concat as a `match` arm's value is "concat-untyped-dest" even when the `match` is assigned to a typed output:
  bind it to a typed `const` first (`const rev8:U32 = (...)#[..]`).
- `for i in 0..<32` over a runtime value, with `mut` accumulators (`if a#[i] == 1 { clz = 31 - i }`), unrolls into a
  priority chain (clz, ctz, cpop), as a fluent user would write it; it roughly tripled the generated Verilog (lines).
- A field assigned after a whole-tuple `reg` assignment overrides it (`mem = (..., target=mem.target)` then
  `if jump { mem.target = ... }`), which gives a field its own hold path.

## Makerchip integration notes

- **Footprint**: one 250 MB native binary, but building it is a ~1 hour, ~10 GB affair; a hosted service would
  build once into an image. It would need tracking a moving target (no releases). Designs with memories also need
  LiveHD's `ware/rtl/cgen_memory_*.v` (the generated Verilog `include`s them).
- **Latency**: excellent (tens of ms), and LiveHD is designed around incremental compilation.
- **Security**: a standalone compiler; Pyrope's comptime evaluation is internal (no host-language code), so
  sandboxing needs are modest.
- **Errors and mapping**: JSON diagnostics with byte/line/column spans are ideal for an IDE. Generated Verilog
  names are mostly operator-derived, so waveforms don't map to source names well.
- `lhd` also does synthesis, simulation of Pyrope `test` blocks, and logic equivalence (`lhd lec`), which could
  serve a Makerchip flow directly.

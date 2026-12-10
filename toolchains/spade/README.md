# Spade

[Spade](https://spade-lang.org) ([book](https://docs.spade-lang.org), [repo](https://gitlab.com/spade-lang/spade))
is a standalone HDL (not embedded in a host language) with Rust-like syntax and semantics. It has an expression-based
language; algebraic data types (`enum`, `Option<T>` as the standard valid/data pair, `match`); type inference;
generics; lambdas and array combinators (`map`, `zip`, `fold`, …); explicit registers (`reg(clk) x reset(...) = ...`);
first-class pipelines with retiming-aware stage references (`pipeline(N)`, `stage`/`reg;`); and `inv` ports for
backward-flowing signals. Developed at Linköping University; the compiler is in Rust, dual-licensed EUPL-1.2/MIT/Apache.
It's pre-1.0 and evolves quickly (breaking changes are flagged in the CHANGELOG), so pin versions. Its build tool
**swim** manages the compiler version, libraries, simulation (cocotb/Verilator), and the yosys/nextpnr FPGA flow.

## Install

`install.sh` (no sudo):

1. **Rust** via rustup into `tools/rustup` and `tools/cargo` (`RUSTUP_HOME`/`CARGO_HOME` from `bin/env`), plus the
   `wasm32-unknown-unknown` target.
2. **swim**: `cargo install --git https://gitlab.com/spade-lang/swim --rev <pin>` (~1 min).
3. **Spade compiler**: cloned to `tools/spade` at a pinned tag (`v0.20.0`, matching swim 0.20) and built with
   `cargo build --release --package spade-lang` (~1.5 min on 12 cores), plus the Surfer plugin (below, ~1 min).

Disk: ~1 GB for `tools/spade` (mostly `target/`), ~1.6 GB `tools/rustup`, ~0.4 GB `tools/cargo`. There are no
prebuilt binaries for the compiler; swim tries to download prebuilt artifacts from GitLab CI for the compiler's git
hash and falls back to building from source (release tags had none available).

Gotchas:

- **swim builds the compiler per project.** By default swim clones the compiler named in `swim.toml` into the
  project's `build/` directory and builds it there (minutes, ~1 GB, per project). `build.sh` instead passes
  `swim --override-compiler tools/spade` (a git checkout swim builds with cargo, which is then a no-op). The
  designs' `swim.toml` still pins the same tag, so the project also builds standalone with plain `swim build`.
- **swim builds a Surfer plugin on every build**, compiling `spade-surfer-plugin` to WebAssembly. Without the wasm32
  Rust target this fails (only a warning) after ~4 s, on *every* `swim build`. `install.sh` adds the target and
  pre-builds the plugin in `tools/spade`, so builds find it up to date.
- The Spade tag and swim versions must roughly match (both are released together; swim's `main` tracks the
  compiler's `main`).

## Use

`build.sh` copies the implementation directory (a swim project: `swim.toml`, `src/*.spade`) into `out/work` and runs
`swim --override-compiler tools/spade build`, which writes `build/spade.sv`.

- **Speed**: the compiler itself takes ~0.1 s for the ring; a fresh `swim build` takes ~1.4 s, almost all of it
  swim's setup (querying GitLab for prebuilt artifacts, no-op cargo builds, copying the compiler). Builds therefore
  make network requests, though they succeed without them.
- **Output**: one `spade.sv` with every unit of the project *and the standard library* (1,868 lines for the ring,
  ~1,700 of them unused stdlib modules such as `std::cdc::sync2`, which synthesis drops). Module names are
  namespaced and escaped (`\ring::ring `) unless the unit is `#[no_mangle]`. Ports get `_i` suffixes; the return
  value is a single `output__` port. Every expression gets a `_e_NNNN` wire with a `(* src = "file:line,col" *)`
  attribute pointing back to the Spade source, so the output is traceable but not meant for reading. Each module
  includes a `` `COCOTB_CODE`` macro hook (VCD dumping under plusargs), defined at the top of the file.
- **Data layout** (for Verilog instantiating a Spade unit's ports directly): composite types are flattened to bit
  vectors. Arrays put element `i` at `[i*w +: w]` (element 0 in the LSBs); structs and tuples put the first field in
  the MSBs; `Option<T>` is `{valid, T}`, with an `x` payload for `None`.
- `#[no_mangle(all)]` (unmangled ports too) is rejected for units with a return value ("Output types are always
  mangled"); the error suggests rewriting the output as an `inv` input and `set`ting it. Spade's error messages are
  excellent in general: Rust-style, with source spans and suggested fixes.
- **Drop-in modules** (jpeg-input): `#[no_mangle(all)] entity jpeg_input(clk_i: clock, rst_i: bool, ..., x_o: inv
  uint<8>)` with `set x_o = ...` gives the exact Verilog interface (names, widths, directions) with no adapter;
  `reg(clk_i) r reset(rst_i: v)` is a synchronous active-high reset. Typed ports keep their flat width:
  `[uint<8>; 4]` for a 32-bit bus puts byte 0 in the LSBs. Helper `fn`s and stdlib operators still become
  separate modules with escaped, namespaced names (`\jpeg_input::segment`, `\core::ops::...`) in the same
  `spade.sv`. A `decl`ared name must be defined by `let`/`reg` (not `set`).
- **The testbench's module** (`<design>_dut`) is likewise a `#[no_mangle(all)]` entity with `inv` outputs, wrapping
  the component (`inst ring(...)`), so no design needs an adapter. `reset` is a keyword: the port is `r#reset`
  (Verilog `reset`). A struct with `inv` fields (the riscv's memory buses) takes the module's `inv` ports directly
  (`InstrBus$(addr: imem_addr, data: imem_data)`). `Option` outputs split with `is_some()`/`unwrap_or_undef()`.
- **Synthesis**: `match` on enums lowers to `priority casez` with an `'x` default. Yosys implements that as an AND-OR
  `$pmux` and can't tell that the arms (`tag == 1`, `tag == 0`) are complementary, so the `x` payloads of `None`
  become AND gating of the data with the valid bit. For the ring this costs 151 extra cells (data gated into the ring
  registers; `out_data`'s `unwrap_or_undef()` in `ring_dut` leaves Yosys a don't-care), +17% sky130 area and a longer
  critical path (2.49 vs 1.47 ns) vs. SystemVerilog. The flop count is the same (`reset(rst: [None; 4])` resets only
  the tag bits). Rewriting the first `match` as `if up.is_some()` barely helps; the cost comes from extracting the
  payload with `Some(p) => …`. iCE40 LUT counts are unaffected.
- **`@valid-bit`** tests that: with `(bool, Packet)` tuples instead of `Option<Packet>`, a reset `[bool; 4]` valid
  register and a reset-less `[Packet; 4]` register, the netlist matches SystemVerilog exactly (167 cells, 2434.84 µm²,
  1.47 ns; base: 318, 2837.7, 2.49). So the cost is `Option`'s `x` payloads, not the language. The valid-bit code is
  about as long as the base (core 261 vs 234 tokens), mostly the tuple destructuring and the split register.
- **`@generic`**: `struct Packet<T>`, `fn stop<T>` and `entity ring<T>` declare the type parameter (signatures are
  never inferred), and `ring_dut` instantiates it with `inst ring(clk, rst, inputs)`, inferring `T = uint<16>` from
  its own port types. Same netlist as the base.
- **Two modules from one generic** (jpeg-idct): `entity idct<#uint W, #uint SHIFT, #bool TRANSPOSE>` is
  monomorphized per instantiation (`\jpeg_idct::idct[1685]`, `[1686]`: two specialized modules, no Verilog
  parameters), each wrapped by a `#[no_mangle(all)]` entity; every `fn` and lambda (`map(fn |x| sext(x))`) is a
  module of its own too (`\jpeg_idct::impl#44::call[1752]`). A `#uint` generic is a value (`let shift: int<32> =
  SHIFT;`), a `#bool` one selects with `gen if`. A named turbofish must list every parameter, `_` for inferred
  ones (`inst idct::$<W: _, SHIFT: 11, TRANSPOSE: false>(...)`, else "Missing argument: W"). A `let`-bound lambda
  can't be called as `f(x)` ("Expected f to be a unit"). `/` takes only power-of-two literals and is Verilog's
  signed `/` (rounding toward zero); literals take width suffixes (`181i9`).
- `match` has no or-patterns (`3 | 4 => ...` is "Unexpected `|`, expected `=>`"): bind the shared value with a `let`
  and give each its own arm.
- No for-generate: per-stop logic is a pure `fn` applied with array combinators (`zip`/`map`/`unzip`); rotation uses
  `shift_front(last())`. Forward references need `decl` (`decl next;` before the `reg` that uses it).
- **Clock gating** (`@low-power`): no gated-clock construct (`bool.as_clock()` is `unsafe` reinterpretation), but an
  opt-in compiler pass, `enum_clock_gating` (`#[optimize(...)]` on a unit, or `optimizations = [...]` in
  `swim.toml`; only in the 0.9.0 changelog), splits each register of a two-variant enum type with an empty first
  variant (`Option<T>`) into a tag register and a payload register that holds unless the tag is set: an enable
  derived from validity. It skips other types (and registers with `initial`), so the ring's `[Option<Packet>; 4]`
  needs `split_compound_regs` first: `#[optimize(split_compound_regs, enum_clock_gating)]` is the variant's only
  change. The split passes the whole array's reset value to each element (harmless here: all elements reset to
  `None`). No clock gates are emitted; tool-gated it's 2906.5 µm², 0.355 mW (base 2837.7 µm², 0.512 mW), and
  untouched 3557.2 µm², 0.581 mW (hold muxes, plus a reset on the payload register).

Writing the riscv pipeline (`designs/riscv/spade/src/main.spade`, a `pipeline(4)` with `reg;` stage markers, in the
style of Spade's author's [spade-v](https://gitlab.com/TheZoq2/spade-v) core):

- **Stage references are positional wires**: `stage(ex).redirect` (or `stage(+1).x`) read in an earlier stage is the
  value computed *now* in that stage, i.e. for an older instruction, which is exactly forwarding and hazard
  detection; `stage(-1).x` likewise gives the younger item's value. A name referenced this way must be defined once
  in the pipeline ("write was already defined" if a later stage re-`let`s it); plain shadowing is fine otherwise.
- **Dynamic pipelines** (`reg[cond];`) give the load-use stall: when `cond` is false that boundary's registers *and
  every earlier one* hold, the stage after it gets a bubble (`stage.valid` false), and `stage.ready` (false) holds
  the PC. There's no flush/squash, and `stage.valid` has no reset, so squashes and reset use the design's own
  `valid` flag. Cost: the enable drives every register of the held boundaries, including the ~200 bits of the
  ID→EX register whose contents are a bubble anyway (the SystemVerilog loads them and clears `valid`); this
  high-fanout net dominates the unbuffered flow's critical path (47.2 ns vs 19.1 ns for SystemVerilog). Putting
  the condition on the IF→ID boundary instead and making the bubble with the design's own `valid` (which
  contradicts Spade's model: ID's held instruction is then `!stage.valid`) measured 26.7 ns and 72,239 µm²
  (vs 75,559). A stage reference directly in the condition (`reg[!stage(id).stall];`) panics the compiler
  (`substitution.rs`: index out of bounds); bind it with a `let` first.
- Arguments containing `inv` fields (the memory buses) must be `wire` arguments; they aren't registered between
  stages, so `set dmem.addr = ...` in MEM drives the port in that cycle. A pipeline may have no return value.
- `std::mem::clocked_memory` (the register file) needs `let wire regs: Memory<uint<32>, 32> = ...` when the size
  can't be inferred. Passing the `Memory` to a user `entity` (to wrap `read_memory`) generates Verilog that
  Verilator rejects ("Illegal input port connection ... not an array"); call `read_memory` where the memory is.
- `reg` is a keyword (a `fn reg` is a parse error). `~0x1f` on an unsized literal is "type not fully known"; write
  the mask (`0xffff_ffe0`). `concat` chains need a type annotation before methods (`let b: uint<13> = ... ;
  b.as_int()`).

Changing the riscv core (`designs/riscv-change/spade/src/main.spade`):

- **Size parameters**: unit generics take defaults (`pipeline(4) riscv<#uint NREGS = 32>`), set with a named
  turbofish (`inst(4) riscv::$<NREGS: 16>(...)`). A width derived from one is a type expression,
  `uint<{uint::bits_for(NREGS - 1)}>` (`uint_bits_to_fit` is deprecated). `clocked_memory`'s `AddrWidth` isn't tied
  to its `NumElements`, so pin the index width once (here an annotation on decode's result, `Insn<{...}>`); generic
  helpers and type aliases (`type Write<#uint R> = Option<(uint<R>, uint<32>)>`) then infer it.
- **Dynamic pipeline semantics** (`spade-hir-lowering/src/pipelines.rs`): a stage's valid is
  `!(downstream_enable && !cond) && (enable ? prev_valid : valid)`, so a stall's bubble is suppressed while a later
  `reg[cond]` holds: a whole-pipeline hold (data-memory wait states) is one `reg[!wait];` at the last boundary,
  and takes precedence over the stall for free. But a stall holds the IF/ID register, so a stall from an
  instruction being squashed would resurrect it the next cycle: gate the stall with the stage's own valid.
- `stage(mem).x` for an `x` computed in EX is its pipeline-register copy (a flip-flop), so moving a decision a
  stage later is a change of stage reference.
- Stdlib array methods without `pub` (`chunks`, `reversed`, `flatten`, `map`, `fold`) are callable; with
  `uint::as_bits` and `[bool; N]::as_uint` they give byte-wise ops (`bytes.reversed().flatten().as_uint()`), and
  `[x; 8]` repeats a runtime value. Folds over 32 bits (`clz`/`ctz`/`cpop`) doubled the generated Verilog's size.

Writing the uart (`designs/uart/spade/src/main.spade`):

- `std::mem::fifo` is a dual-clock FIFO: its pointers cross through Gray-code two-flop synchronizers (a write
  reaches the read side cycles later) and it is full at `NumElements - 1` entries, so a single-clock FIFO with the
  spec's same-cycle behavior is a small entity on `clocked_memory`/`read_memory`. `std::cdc::sync2` has no reset
  (the spec's synchronizer resets to 1): two `reg`s instead.
- `std::mem` has no synchronous-read memory with a read enable. `read_memory` is combinational, and `dp_bram`
  registers it without an enable (two clocks, `ReadPort`/`WritePort` structs). A same-clock RAM with an enabled
  synchronous read is `reg(clk) q = if en { inst read_memory(m, addr) } else { q };` (the JPEG designs' buffers).
- Enums with payloads (`Receiving{bit, sample, votes, data, parity_error}`) and `match` with literal fields in
  patterns (arms tried in order) express a state machine directly (the receiver), but the other variants carry an
  `x` payload (`Rx::Idle` is `{1'd0, 20'bX}`), so the payload doesn't hold through them as SystemVerilog's
  registers do in idle. The transmitter is a plain enum plus registers, as SystemVerilog's.
  `uart_dut` maps the `parity` port to `enum Parity { Off, Even, Odd }` with a `match`.

Writing the JPEG decoder (`designs/jpeg-decoder/spade/src/`, nine files):

- **Files**: `mod x;` in `main.spade` for each `src/x.spade`, whose items are `lib::x::item` (`pub`). A module
  named like an item imported beside it clashes (`mod dqt; use lib::dqt::dqt;`: "Multiple items with the same
  name"), so the files have other names (`quant.spade`).
- **Composition**: an entity with `inv` outputs is connected with `let (v, v_out) = port();` pairs (pass `v_out`;
  `port().1` for an unused one). Backward signals into entities that return their outputs are `decl`ared ahead and
  bound by the instance's destructuring (`decl bits_pop; ... let (bits_pop, coeffs) = inst mcu_proc(...);`).
  `reset(cond: v)` takes any condition (`reset(rst || img_start || end_block: 0)`, as SV's `if (rst || ...)`).
- **No compile-time evaluation** but of literals and operators (`$comptime` was removed), so computed tables are
  logic over constant arrays that Verilator and Yosys fold. That logic can be huge: `fold` and `unfold` recurse
  through `self[1..]`/`concat`, copying the rest of the array at every step (wires quadratic in its length; `map`
  splits in halves, N log N), every lambda call is a module instance with its captures as ports, and every
  expression is a named wire that Yosys keeps. The decoder's Huffman tables, with a fold over the 17 code lengths
  per code, made 22.5M wire bits: 13 min of `synth` for them alone, and 5.5 min of Verilator C++ build for the
  decoder. One fold over the symbols with a small state (a walk through the codes) made 3.2M: 2 min of `synth`
  (about as many cells), 2 min of C++ build.
- Type inference: a lambda nested in a lambda that captures the outer one's parameter fails ("Type of expression
  is not fully known", a `_` in the `Lambda<...>` type): move the inner `map` into a `fn`. `l.1` on a lambda
  parameter needs its type ("Type of tuple indexee must be known"): destructure it in the parameter pattern. In
  `fold(0, fn |n, b| if b { n +. 1 } else { n })` the literal's type stays unknown: `1u5`. `!` isn't bitwise on
  `uint` (`~` is).

## Makerchip integration notes

- **Dependencies**: Spade needs only the `spade` compiler binary (a native Rust executable, ~11 MB) plus its stdlib
  (bundled in the compiler tree). Building it needs a Rust toolchain (~2.6 GB including target dirs); a server
  deployment should build the pinned compiler once (or ship a binary) and invoke it directly or via `swim
  --override-compiler`. swim isn't strictly needed: it computes the compiler's command line (stdlib/namespace
  arguments, see `SWIM_LOG=debug swim build`) and is the documented way to run it.
- **Latency**: ~0.1 s compile; avoid swim's per-build setup (network artifact checks, cargo no-op checks, Surfer
  plugin) in a service by using a persistent project dir or calling `spade` directly.
- **Security**: compiling doesn't run user code (no host-language generator), so the compile itself needs no
  sandboxing beyond resource limits. swim's `preprocessing` commands in `swim.toml` do run arbitrary shell
  commands, so don't accept user-supplied `swim.toml`.
- **Errors and debug**: diagnostics are Rust-style with precise source spans and suggested fixes. Generated wires
  carry `src` attributes mapping to Spade line/column, which could drive
  waveform-to-source navigation. Spade ships a language server (`swim lsp`) and a Surfer waveform plugin that
  decodes Spade types (enums, structs) in waveforms; Makerchip's waveform viewer would need a similar type-aware
  decoder (the compiler can dump named items with their Verilog names, and swim writes type information to
  `build/`, e.g. `items.ron`).
- **Multi-file/libraries**: swim projects have `src/*.spade` (namespaced by file) and git/path library dependencies
  in `swim.toml`.
- **Interop**: instantiating Verilog requires `extern` unit declarations in Spade; Verilog instantiating Spade needs
  `#[no_mangle]` and knowledge of the bit layout above (or `#[no_mangle(all)]` with `inv` outputs).

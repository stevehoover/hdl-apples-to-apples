# Veryl

[Veryl](https://veryl-lang.org) (MIT/Apache-2.0) is a modern HDL with SystemVerilog semantics and a cleaner,
Rust-influenced syntax: typed `clock`/`reset` ports with project-wide polarity/synchronicity, `let`/`var`,
`always_ff` with implicit clock/reset and `if_reset`, generics, a formatter, linter and language server.
Young but active (frequent releases).

## Install

`install.sh` downloads the release zip: a single 80 MB static binary.

## Use

A project directory with `Veryl.toml` (`[build] clock_type`, `reset_type = "sync_high"`, `sources`, `target`):

```bash
veryl build   # src/*.veryl -> target/*.sv (+ .sv.map source maps)
```

- `veryl build` also builds Veryl's standard library (into the project's `dependencies/`, cached in
  `$XDG_CACHE_HOME/veryl`); `build.sh` builds in a copy under `work/` and takes only `target/*.sv`.
- Module names are prefixed with the project name (`ring_Ring`), unless `[build] omit_project_prefix = true`
  (set in every implementation here, so modules come out as named: `ring_dut`, `jpeg_input`). `clock`/`reset`
  ports take any name (`clk_i`, `rst_i`; `reset` is a keyword, so a port named `reset` is the raw identifier
  `r#reset`), their polarity and synchronicity from `Veryl.toml`; ports come out as
  `input var logic [N-1:0]`, which Verilog-2001 hosts instantiate unchanged.
- Output is clean, readable SV close to the source (the formatter's column alignment carries over), with a
  source map per file.
- Less-than and greater-than are `<:` and `>:` (`<`/`>` delimit generic arguments); `<=` and `>=` are as usual.
- `if c ? x : y`, `case` and `switch` expressions become SV `?:` chains, so SV's expression typing applies: in
  `if alt ? $signed(a) >>> n : a >> n` the unsigned branch makes the whole expression unsigned and `>>>` logical.
  Cast the signed branch, with parentheses (`as` binds tighter than `>>>`): `($signed(a) >>> n) as 32`.
- Arrays are 0-based (`[N]`; no `[lo:hi]` ranges), so the riscv register file declares x0's entry too, and synthesis
  keeps its never-written flops (32 more than with SV's `[1:31]`).
- Standard-library modules (`$std::fifo`) are emitted under `dependencies/`, not `target/`, so a design using them
  sets a bundle target (`target = {type = "bundle", path = "target/<name>.sv"}`), which also bundles the std
  modules it uses (`__std_fifo`, ...). `$std::fifo` registers its flags and head by default
  (`FLAG_FF_OUT`, `DATA_FF_OUT`); `false` for both reads them combinationally from its counter and memory, like a
  hand-written FIFO. Either way the timing is the plain FIFO's (no same-cycle bypass). It takes a struct `TYPE`.
  It keeps a word counter beside its read/write pointers (uart: 2 flops and a clock gate per FIFO more than SV's
  wrap-bit pointers, ~+1% tool-gated power).
- `veryl check` (not `veryl build`) warns `missing_reset_statement` for every variable assigned in an `always_ff`
  with `if_reset` but not reset there (datapath registers): reset them, or move them to an `always_ff` without
  `if_reset` (riscv; uart: an FSM's state in one block, its frame registers in another, repeating the transition
  conditions they share). Resetting them costs more than flops: in uart, a reset `rx_d` written by bit index got a
  clock gate per bit (~8% of tool-gated power). `if_reset` can't be combined with other conditions
  (`if_reset || tick` is a syntax error), so a register cleared by reset and by another event repeats its clear
  (`if_reset {...} else if ev {...same...}`). `#[allow(missing_reset_statement)]` before an `always_ff` silences
  the warning instead, keeping an unreset write in its reset block's `else`.
- `$std::fifo` writes its memory on a push during `i_clear` (a hand-written FIFO's flush usually blocks it), which
  shows when its head is read while empty: gate the push (jpeg-output). And a pop that empties it leaves both
  pointers on the popped slot, so its head when empty is the last value popped, not (as in a pointer-pair FIFO)
  the slot after it. `$std::ram` is a register-array RAM with an optional registered read (`BUFFER_OUT`, read
  enable `i_meb`), but a plain array already infers the same memory.
- An unpacked array written element by element in a `for` loop (`for k in 0..4 { d[k] = m[k][a]; }`) becomes a
  `$mem` in yosys-slang (mapped back to flops, but not as plain registers); an assignment pattern
  (`d = '{m[0][a], ...};`) keeps it registers, as SV's whole-array assignment does.
- Instance ports: `name,` connects a same-named signal, `o: _` leaves an output open, and an input takes any
  expression (`in_last_i: x_valid && x_idx == 63`). `veryl fmt` puts each parameter of an instance on its own line.
- `case` arms take ranges (`8'hd0..=8'hd7`) and lists; `x[i step 8]` is SV's `x[i*8 +: 8]`; concatenations are
  assignable (`{a, b} = 0`). `veryl fmt` joins a multi-line concatenation into one line.
- Value parameters (`#(param W: u32 = 16)`) come out as SV parameters, so one parameterized module and thin
  wrappers is natural (`designs/jpeg-idct`). Generics (`module m::<W: u32, F: u32>`, instantiated `m::<16, 0>`)
  instead monomorphize: each use emits a module `__m__16__0` with the values substituted into the text. `bit` is a
  reserved keyword, not a generic bound (`F: bit` is a syntax error; use `u32`).
- `signed logic<W> [4]` (unpacked) ports, unpacked slices (`a[0:1] = '{x, y};`) and assignment patterns as port
  actuals (`inst u: m (d: '{a, b, c, d})`) pass through to SV unchanged.
- Constant functions pass through to SV for elaboration (loops, packed struct arrays: jpeg-decoder's Huffman tables),
  but Veryl's checker also evaluates consts sized from them, with the module's default parameter values: defaults
  that give a zero size fail (`zero_size`), so give parameters nonzero defaults. `for` takes no type
  (`for i in 0..N`, an `int`); an unused loop variable fails `veryl check` unless named `_j`.
- `x[lo+:W]` passes through (riscv-change: register indices `instr[15+:RW]`, with `const RW: u32 = $clog2(NREGS)`).
  `veryl fmt` lays out an `if ? :` expression with a nested multi-line `case` branch across five lines (name the
  `case` with a `let` instead), and joins a statement broken across lines whenever it fits.
- ~0.2 s per build.

## Makerchip integration notes

The easiest candidate for native support: one static binary, fast, no code execution, and source maps
(`.sv.map`) for mapping errors and waveform signals back to `.veryl` lines. Veryl also ships a language server
(`veryl-ls`) and a VS Code extension.

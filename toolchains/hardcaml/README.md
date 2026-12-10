# Hardcaml

[Hardcaml](https://github.com/janestreet/hardcaml) ([docs](https://github.com/janestreet/hardcaml/tree/master/docs))
is Jane Street's HDL embedded in OCaml (MIT license). It's a structural/dataflow netlist-building library, not
HLS: OCaml code builds a graph of `Signal.t`s (combinational operators like `|:` and `==:.`, `mux2`, and `reg`
with a `Reg_spec` giving its clock and clear). `ppx_hardcaml` derives the plumbing for port "interfaces" (records
of signals) with `[@@deriving hardcaml]`. Hardcaml is mature and used in production at Jane Street (FPGAs), with
an ecosystem of libraries: `hardcaml_waveterm` (ASCII waveforms in expect tests), `hardcaml_verify`,
`hardcaml_step_testbench`, and an OCaml cycle simulator (`Cyclesim`) for testing designs without a Verilog tool.

## Install

`install.sh` downloads the static `opam` binary (2.6.1) into `tools/bin`, initializes `OPAMROOT=tools/opam`
(set by `bin/env`), creates a switch `hardcaml` with OCaml 5.3.0 (built from source), and installs
`hardcaml`/`ppx_hardcaml` v0.17.1 and `dune` (82 packages, mostly Jane Street's `core`/`ppx_jane` stack).

- About 5.5 min on 12 cores (most of it compiling OCaml and `core`), 1.7 GB in `tools/opam`.
- System prerequisites: a C toolchain, `make`, `patch`, `unzip`, `bzip2`, and libgmp headers (for `zarith`).
  `OPAMNODEPEXTS=1` stops opam from trying to install system packages (no sudo here); `--disable-sandboxing`
  avoids the dependency on bubblewrap (present here, but often not in containers).
- hardcaml v0.17.x requires OCaml >= 5.3.0. Jane Street releases all their packages in lockstep (v0.17), so pin
  `hardcaml` and `ppx_hardcaml` to the same version.
- `OPAMYES=1 OPAMCONFIRMLEVEL=unsafe-yes` keeps opam non-interactive.

## Use

A design is a small dune project: `dune-project`, a `dune` file declaring an executable with
`(preprocess (pps ppx_jane ppx_hardcaml))`, and the `.ml`, whose `main` elaborates the circuit with
`Circuit.With_interface (I) (O)` and prints Verilog with `Rtl.print Verilog` (or VHDL; `Rtl.output` writes
files). `build.sh` copies the project to `<out>/work`, `dune build`s it there (in the `hardcaml` switch, via
`opam env`), and runs the executable named in the `dune` file, saving its output. A clean build of the ring is
~1.7 s.

The `@generic` variant (`designs/ring/hardcaml@generic/`) is a functor, `Make (Config : sig val n : int end)
(Payload : Interface.S)`, defining `Packet`, `I`, `O` and `create` in its body; `ppx_hardcaml` derives a nested
interface field (`data : 'a Payload.t`), so `Packet.Of_signal.mux2`/`reg` carry any payload. A plain vector
payload must be wrapped as a one-field interface (`{ data : 'a [@bits 16] }`), whose field names would become the
component's ports (`in_data0`, via `[@rtlprefix]`). Output is identical to the base.

Output and quirks:

- Ports are flattened: array fields get an index suffix (`in_valid0`), and nested interfaces' fields lose their
  parent's name (`in_pkt : 'a Packet.t array` gives `dest0`, `data0`), unless `[@rtlprefix "in_"]` is added.
  Port order in the module header is not declaration order. The ring's component keeps its array interface, and
  the module tier is a second interface pair with the spec's flat ports and a function that converts with
  `split_lsb`/`concat_lsb` (and feeds `clk`/`reset` to the component's `clock`/`clear`).
- Exact port names (a drop-in module, jpeg-input): `[@@deriving hardcaml ~rtlsuffix:"_o" ~rtlmangle:true]` adds
  a suffix to every field's port and prefixes a nested interface's fields with the field's name and `_`
  (`dqt_cfg : 'a Stream.t` gives `dqt_cfg_valid_o`); the module is named by `Circuit.create_exn ~name`. Unused
  inputs keep their ports.
- An array field's index comes after the suffix (`inport_data : 'a array [@length 4]` with `~rtlsuffix:"_i"` gives
  `inport_data_i0`), so exact names like `inport_data0_i` need one field each.
- Several modules from one generator (jpeg-idct's two IDCTs from one functor): `Rtl.print` each circuit in turn;
  `build.sh` saves them in one file. A functor's argument can size interface fields (`[@bits Config.input_width]`).
- A multi-file design (jpeg-decoder) is one dune executable: every `.ml` in the directory is a module
  (`Jpeg_input.create`), so reused designs drop their `let () = ... Rtl.print` mains (each would run and print).
  Only the main module gets an empty interface, so the others' unused top-level values don't fail the build.
- Stages connected both ways (a valid forward, an accept or pop back) need a `wire` per backward signal, assigned
  with `<==` once the consumer is built.
- `open Signal` shadows Base's `equal` (and other common names) with Signal's: `List.mem l x ~equal:Int.equal`.
- Operator precedence follows OCaml's first character: `<--.` and `<--` are comparisons, so `v <--. 0 :: rest`
  parses as `v <--. (0 :: rest)`; parenthesize or build the list with `@`.
- `&:`, `|:` (and `<--`, `==:`) all share OCaml's comparison precedence, left-associative: `a ==:. 1 |: b` works,
  but `x <-- a &: b` parses as `(x <-- a) &: b` (a type error); parenthesize the right-hand side.
- Sub-blocks (jpeg-idct2d, jpeg-output) are naturally OCaml functions (labeled arguments in, a record or tuple out)
  or functors' `create`s called with their `I` record (type-directed disambiguation: `Rows.create { clk = ...; }`
  needs no qualification). They elaborate inline into one flat Verilog module; separate modules need `Scope` and
  `hierarchical`, which the designs don't use.
- `ram_rbw ~write_port ~read_port size` is a synchronous-read memory whose read register has an enable
  (`read_enable`), i.e. SV's `if (en) q <= mem[a]` (Yosys folds the register into the memory's read port).
  `memory size ~write_port ~read_address` is the asynchronous-read one (a FIFO's head).
- The dune dev profile turns warnings into errors (an unused value or constant fails the build).
- Internal nets are numbered (`_68`, `reg [15:0] _60`), so the Verilog is hard to read or debug in waveforms.
  Naming a signal needs an explicit `-- "name"` (or `Scope`/hierarchical naming with `Hierarchy`), which is
  extra code the idiomatic minimal design doesn't have.
- `reset` in a `Reg_spec` is *asynchronous*; synchronous reset is `clear`. Registers that don't need a reset get
  a spec without `~clear`, so a design with partially reset state needs two specs.
- Feedback (like the ring's loop between stops) needs `wire`s declared up front and assigned with `<==` (or the
  interface's `Of_signal.wires ()`/`assign`); `reg_fb` covers the simpler self-feedback case.
- Interfaces give typed bundles real operations: `Packet.Of_signal.mux2`, `.reg`, `.wires`, `.assign` work on
  whole packets, which keeps the core short. A local open (`Wb.Of_signal.(wb <== ...)`) shadows `mux2`, `reg` and
  friends with the interface's versions, so write `Wb.Of_signal.assign wb (...)`.
- `With_valid.Wrap.Make (X)` is Hardcaml's option type as an interface (`{ valid; value : 'a X.t }`, with
  `Of_signal.wires`/`reg`/`assign`); its argument must be a named module, as usual for OCaml functors whose
  result mentions the argument's types. Its `Of_signal.reg` takes one spec, so resetting only `valid` (riscv's
  pipeline registers) takes a small helper registering `value` with `X.Of_signal.reg` and a spec without clear.
- There's no division operator: core_jpeg's signed `x / 256` is `sra (x +: mux2 (msb x) (of_int ~width:32 255)
  (zero 32)) 8` (rounding towards 0).
- There's no variable shift operator: `sll`/`srl`/`sra` take an `int`, and `log_shift sll a amount` builds the
  barrel shifter. `mux sel [...]` with fewer than `2^width sel` cases repeats the last.
- `multiport_memory` (any number of write ports and asynchronous read ports, no reset) is the register-file
  primitive; it's emitted as a Verilog array, so an entry never written (riscv's x0) reads as `x` unless masked.
- `Fifo.create ~showahead:true` (first-word fall-through) has registered `q`, `full` and `empty` that reflect the
  state at the start of the cycle (a write isn't readable until the next cycle; `full` ignores a same-cycle read),
  so it meets the uart spec as is. Its capacity is the RAM's plus one (the output register): `~capacity:7` for 8
  entries. The default `ram_attributes` ask for block RAM; pass `Ram_style.distributed` for small FIFOs. It costs
  more flops than a hand-written FIFO (synchronous-read RAM, write-collision bypass and output registers, a fill
  count and nearly-full/empty flags). Its `q` is a register that `clear` zeroes, so it can't reproduce a FIFO whose
  head reads stale storage when empty (core_jpeg's id FIFOs after an image start; jpeg-idct2d fails with it): there,
  hand-build one from `memory` (asynchronous read) and pointers.
- `Always.State_machine` states are a plain variant (`[@@deriving sexp_of, compare, enumerate]`, no payloads), so
  per-state data (counters, shift registers) are separate `Always.Variable.reg`s. Constructors in `sm.switch` and
  `sm.set_next` resolve by type, unqualified. Later assignments in a `compile` block override earlier ones, as in
  a Verilog `always` block.
- A pipeline-wide stall (riscv-change's `dmem_ready`): `Reg_spec.override ~global_enable` on the specs, ANDed with
  each register's own `~enable`; `clear` still takes priority. The specs must then be made after the wires the
  stall reads. (`multiport_memory` write ports ignore specs.)
- A size parameter that sizes interface fields (`[@bits reg_bits]`) needs a functor around those interfaces and
  `create`, and a functor argument has no default: the main applies it (`Make (struct let nregs = 16 end)`).
- `Comb` has `leading_zeros`, `trailing_zeros`, `popcount` (result width `num_bits_to_represent` of the input's),
  `rotl`/`rotr` (with `log_shift` for a variable amount) and `split_msb ~part_width:8` for byte operations.
- Clock gating: none; enables are per-register (`reg spec ~enable x`). `Reg_spec.override ~global_enable` adds an
  enable to every register made from a spec, and `~clock` could take a hand-built gated clock, but there's no gate
  primitive, so there's no `@low-power` variant.
- Writing one bit of a register by a run-time index (uart's RX data) as a `mux2` per bit (or one 1-bit
  `Variable.reg` per bit, each under its own `when_`) gives every bit its own hold path, so Yosys infers an enable,
  and synthesis a clock gate, per bit (+9 gates, +4% gated power in the uart). OR (or mask) a decoded value into
  the whole register under one condition instead, as Yosys lowers SV's `d[i] <= v`:
  `d <-- (d.value |: mux2 v (sel_bottom (binary_to_onehot i) 9) (zero 9))`.

## Makerchip integration notes

- **Runtime**: an opam switch with OCaml, dune and Jane Street's libraries (~1.7 GB, 5+ min to create).
  Prebuilding it into a container image is the practical route; per-user switches are out of the question.
- **Latency**: ~1.5-2 s per compile (dune build + run). Warm dune caches (`DUNE_CACHE`) help for repeated
  compiles of the same libraries; the user's design is always recompiled.
- **Security**: compiling *runs the user's OCaml program* (the generator), which can do anything (file and
  network I/O, process spawning). It must be sandboxed (container/seccomp, no network, time/memory limits).
- **Errors**: OCaml type errors are excellent and point at the source line. Hardware errors (width mismatches,
  unassigned wires) are OCaml *exceptions at elaboration time*, reported as S-expressions with an OCaml backtrace
  that does include the user's source line, e.g.
  `("[==:] got inputs of different widths" ...)`, `Called from ... in file "ring.ml", line 45`.
- **Source mapping**: generated Verilog has no `line` directives and numbered internal nets, so mapping
  waveforms or synthesis results back to source is poor without naming signals explicitly.
- **Multi-file**: designs are dune projects (libraries/executables); Makerchip would need a project template
  (dune files) around single-file user code, which is a natural fit.
- Hardcaml's own simulator (`Cyclesim`) and expect-test waveforms are a Hardcaml-native verification path a
  Makerchip integration could ignore (compile to Verilog and use Makerchip's flow) or expose.

# XLS (DSLX)

[XLS](https://google.github.io/xls/) ([repo](https://github.com/google/xls)) is Google's high-level synthesis
toolchain: designs are written in **DSLX**, a standalone, Rust-like, purely functional language (immutable values,
expressions, parametric types and functions, `for`/`unroll_for!` loops, `match`), as untimed *functions* or as
*procs*: communicating sequential processes with state, connected by FIFO-semantics channels (`send`/`recv`,
conditional and non-blocking variants). The toolchain converts DSLX to its own IR, optimizes it, then **schedules**
it into pipeline stages (to a target `--clock_period_ps` or `--pipeline_stages`, with delay models for e.g. sky130
and ASAP7) and generates Verilog/SystemVerilog, with valid/ready ports per channel. Apache-2.0, C++, built with
Bazel. Actively developed (daily release tags `v0.0.0-<n>-g<hash>`, no versioned releases) and explicitly
"experimental"; the language is mid-migration (see Gotchas). Here: `v0.0.0-11261-g6081a2aec` (2026-11-26).

## Install

`install.sh` downloads the prebuilt Linux x86-64 release tarball (143 MB) into `tools/xls` (no sudo, ~10 s, 390 MB
unpacked). It holds statically linked tools (only libc/libm/libpthread needed): `ir_converter_main`, `opt_main`,
`codegen_main`, the DSLX `interpreter_main` (test runner), `dslx_fmt` (formatter), `dslx_ls` (language server),
`prove_quickcheck_main`, `check_ir_equivalence_main`, `delay_info_main`, etc., and the DSLX standard library
(`xls/dslx/stdlib/*.x`). The tools aren't put on PATH (generic names); `build.sh` calls them by path. A source build
needs Bazel and hours of C++ (LLVM, Z3, OR-tools); the tarball avoids it.

Gotchas:

- Release tags are nightly builds of `main` (several a week); pin the tag. The tarball has no docs or examples;
  fetch those from the repo at the release's commit (the hash in the tag).
- Not every tool is in the tarball: no `eval_proc_main`/block simulator, no `xlscc` (the C++ frontend), no Bazel
  rules; just what's above.

## Use

`build.sh <src_dir> <out_dir>` runs the standard three-step flow (the Bazel rules `xls_dslx_ir`,
`xls_ir_opt_ir` and `xls_ir_verilog` do the same):

```
ir_converter_main --dslx_stdlib_path=tools/xls/xls/dslx/stdlib --dslx_path=<src_dir> --top=ring ring.x > ring.ir
opt_main ring.ir > ring.opt.ir
codegen_main --pipeline_stages=1 --flop_inputs=false --flop_outputs=false --delay_model=unit --reset=reset \
   --module_name=ring --output_verilog_path=gen/ring.sv ring.opt.ir
```

The design's `codegen.flags` supplies the codegen options (one per line), because they're part of the design:
XLS separates *what* a proc computes (DSLX) from *how it's timed* (scheduling options), so the cycle behavior the
spec pins lives in that file, not the source. (In Bazel projects these are the `codegen_args` of the
`xls_ir_verilog` target.) The top is the proc or function named after the design (`ring` in `ring.x`), or for a
drop-in design (`design.toml` `dropin`), after the module it replaces (`jpeg_input`). `codegen.flags` can override
`--module_name` (a repeated flag's last value wins), e.g. so that an adapter takes the top's name. With several
drop-in modules (jpeg-idct), each is a top, converted and generated in turn (`ir_converter_main --top` takes one), from
`<top>.x` or else the `.x` file defining it, and `{top}` in `codegen.flags` stands for the one being built
(`--module_name={top}_xls`).

- **Speed**: ~1 s, almost all of it `ir_converter_main` typechecking the `import std;` (used for `std::clog2`;
  a file without the import converts in 10 ms). Optimization and codegen take ~20 ms.
- **Output**: one SystemVerilog file (Verilog-2001 with `--use_system_verilog=false`): a module per proc
  (`__ring__Ring__2_4_16_next`: package, proc name and parametric values mangled) plus the top's wrapper
  (`--module_name`). Each channel becomes `<name>`, `<name>_vld`, `<name>_rdy` ports; a top proc's channel
  *array* parameter `ins` becomes `_ins__0` ... `_ins__3`; structs and tuples are packed first field in the MSBs.
  The body is flat `assign`s named after DSLX `let` bindings where they survive (`pkt_dest`, `exits__1`,
  `valid__2`) or after IR nodes (`and_799`); 287 lines for the ring. Readable with the source alongside.
- **The ring mapping**: a proc whose state is the ring registers (`regs: Slot[N]`), one input channel per stop
  (received with `recv_if_non_blocking(..., !up.valid, ...)`: XLS drives `rdy` from the predicate, so
  `in_ready = !up_valid` falls out of the channel semantics) and one output channel per stop (`send_if(...,
  exits, data)`, its `vld` being `out_valid`). Scheduled into **one stage with no I/O flops**, each proc activation
  is one cycle, the state update is the one register per hop, and a same-stop packet goes from `_ins__i` to
  `_outs__i` combinationally: cycle-exact with the spec. The adapter ties every output `rdy` high (the spec has
  no output backpressure).
- **Where the channel model doesn't fit** (findings for the timing/flow-control ratings):
  - *Outputs always have ready.* DSLX streaming channels are always valid/ready; there's no valid-only channel.
    With several `send`s in one stage, codegen adds a `*_already_done_reg` flop per output channel (an activation
    can complete some sends while others are backpressured), and every input's `rdy` and the state update are
    gated by all outputs' `rdy`. With `rdy` tied high these flops stay 0, but synthesis can't prove it: **80 flops
    vs. 76**. (Confirmed: a proc with one `send` gets none; packing all outputs into one channel would avoid them
    at the cost of a manual valid bit per stop, which is less idiomatic.)
  - *All state is reset.* Every state element resets to its initial value (`--reset_data_path=false` only affects
    pipeline registers), so the 64 data bits get reset gating the spec doesn't need: 64 `and2` cells. Together,
    **+16% sky130 area** (2830 vs. 2435 µm²) and a longer critical path (1.76 vs. 1.47 ns) than SystemVerilog.
  - *Scheduling can't help the ring.* The ring's next state depends on its current state within one activation,
    and XLS insists on full throughput by default, so state read and write share a stage: `--pipeline_stages=2`
    just adds an empty stage, and a tight `--clock_period_ps=300 --delay_model=sky130` fails with "cannot
    achieve full throughput. Try `--worst_case_throughput=3`": XLS's answer to a too-long loop is fewer activations
    per cycle, not retiming. That's the honest outcome for a design whose spec fixes one register per hop; XLS's
    automatic pipelining pays off on feed-forward datapaths. Default `flop_inputs`/`flop_outputs` (true) would
    add a cycle on each side, breaking the same-cycle exit.
  - `recv_non_blocking` returns the given default (zero) as data when nothing is received, so the input data is
    muxed with 0 (synthesis folds it into the ring/input mux here).
- **The riscv pipeline** (`designs/riscv/xls`) takes the ring's route: one proc whose state is the PC, the pipeline
  registers (structs; bubbles are NOPs) and the register file, scheduled into one stage, each CPU stage a pure
  function. XLS's own scheduling can't produce the pinned microarchitecture: it pipelines one *activation* (here,
  one instruction), and state read in one stage and written in a later one limits throughput; it isn't forwarded
  or speculated. An ISA-level proc (one instruction per activation, PC and registers as state, token-ordered
  memory request/response channels) needs at least 3 stages (see below), fails at full throughput ("cannot
  achieve full throughput. Try `--worst_case_throughput=2`"), and with `--pipeline_stages=5
  --worst_case_throughput=5` passes the riscv-tests in 2.9× the pinned cycles (bench: 18107 vs. 6170; 13581 with
  `--worst_case_throughput=3`). There's no hazard detection, forwarding or branch speculation to opt into.
  - *A token-ordered receive goes in a later stage than the send it follows*, so a request/response pair to a
    combinational memory (`send(tok, req, addr)`, then `recv(tok, resp)`) can't be one stage ("Impossible to
    schedule ... cannot achieve the specified pipeline length"), and a cycle later the memory answers a different
    request (loads broke at `--pipeline_stages=3`). The riscv receives on `join()`: request and response unordered.
  - *All state is reset* (above), including the register file's 1024 bits, and there's no opting out: without
    `--reset`, codegen of a proc with state fails ("INTERNAL: Register ____pc has a reset value but corresponding
    register write operation ... has no reset operand"). The reset takes priority over each state element's load
    enable, and Yosys mapped none of the riscv's 1390 flops to enable flops (SystemVerilog: 1325) and inserted 6
    clock gates (SystemVerilog: 36), so its tool-gated power is 9.6 mW vs. 4.5. It's +8% sky130 area, with a 22%
    longer critical path (23.3 vs. 19.1 ns). (Optimization splits struct state into an element per field and turns
    conditional updates into load enables.)
  - `zero!<S>()` fails for a struct with an enum field unless the enum has a zero-valued member ("Enum type
    'Opcode' does not have a known zero value").
  - `update(read(self.regs), i, v)` can't infer `update`'s parametrics ("Could not infer parametric(s): T, N");
    bind the `read` to a `let` first.
  - Warnings are errors: `let _ = send(...);` is rejected ("can be simplified to `expr;`").
- **The riscv-change study** (`designs/riscv-change/xls`; `build.sh` takes the top's name from `change.toml`'s
  `base`, the directory being `riscv-change`):
  - A parameter is a proc parametric with a default (`proc Riscv<NREGS: u32 = {u32:32}, RW: u32 =
    {std::clog2(NREGS)}>`; `Riscv::new(...)` takes the default), plus the concrete wrapper top. The width reaches
    each struct (`Retired<RW>`) and function (`fn forward<RW: u32>(...)`) as a parametric, inferred at call sites,
    and each typed literal (`u5:0` becomes `uN[RW]:0`).
  - Data-memory wait states are the response channel's handshake: `recv_if(join(), dmem_rdata, access, u32:0)`
    with `dmem_ready` as its `vld`. A blocking receive that isn't valid keeps the activation from completing, so
    no state is written (the whole pipeline holds) and sends don't complete (their `vld` is gated by the inputs'
    validity; the data ports still show the request).
  - A `match` on an enum is exhaustive once it names every member, even if the enum's width has spare values.
    `map(x as u8[4], f) as u32` gives a per-byte operation.
- **The uart** (`designs/uart/xls`): one proc, one stage, as above; the FSMs are pure step functions over state
  structs (the receiver's phases an `enum` and `match`), the FIFOs a generic `struct Fifo<T: type>` in state.
  - *Channel FIFOs have the spec's timing but can't be used.* `#![feature(channel_attributes)]` and
    `#[channel(depth=8, bypass=false, register_push_outputs=true)] chan<T>("q")` give push_ready = !full (without
    `register_push_outputs` it's `!full | pop_ready`) and no same-cycle pass-through; codegen materializes it (with
    depth + 1 slots, all reset) only with `--fifo_module= --materialize_internal_fifos`, else it instantiates an
    external `xls_fifo_wrapper`. But a FIFO is internal (between procs), and the proc forwarding the host's channel
    into it drives that channel's `rdy` from its activation (`vld & push_ready`; `push_ready | !vld` if
    non-blocking), not the FIFO's fullness; and a sender can't test fullness without blocking (to drop on overrun).
  - *No non-blocking send*: a backpressured send stalls the whole activation, so a stream output from a proc that
    must advance every cycle (rx_valid/rx_ready) becomes a pop-request input, `recv_if_non_blocking(pop, !empty)`
    (its `rdy` is rx_valid), plus a data channel. `chan<()>` works (only `vld`/`rdy` ports).
  - `#[channel_flow_control("none")]` on a proc member is accepted and reaches the IR (`flow_control=none`), but
    codegen still emits `vld`/`rdy` ports.
  - `config` is a keyword (a member named `config`: "Expected '(', got ':'"), as are type names like `s1`.
  - `--pipeline_stages=2` schedules, but changes the cycle behavior (the testbench fails).
  - `dslx_fmt` refuses files with a comment (here `// END-CORE`) last in an `impl` block ("would be deleted").
- **The uart@sequential** (`designs/uart/xls@sequential`): procs as XLS intends them, joined by blocking channels with
  channel FIFOs, scheduled for a clock (`--clock_period_ps`), timing-sensitive code confined to small per-cycle procs.
  - An internal channel needs a depth (without one, codegen fails: "Channel ... has no fifo config"), and with
    `#![feature(channel_attributes)]` it must be `#[channel(depth=N)]`, not `chan<T, N>` ("Cannot specify fifo depth
    when new-style channel attributes are enabled"). Codegen materializes even a depth-0 channel with a slot of
    registers. `#[channel(kind=single_value)]` is ignored (the IR channel stays streaming).
  - Passing one channel end to two procs is accepted, and codegen silently wires only one receiver's `rdy`.
  - Sends in the same pipeline stage complete independently (an `*_already_done_reg` each), so a send token-ordered
    after another can complete first: a "freed" credit sent after the entry it frees went out early.
  - Depth-0 channels bypass (combinational `vld`/`rdy` through the FIFO), so handshakes chain across procs: a credit
    loop (gate, FIFO, port, credit channel) was a combinational loop (Verilator UNOPTFLAT) until the FIFO got
    `register_push_outputs=true`. Scheduling times each proc alone: at `--clock_period_ps=4500` every proc is one
    stage, but the flow's critical path is 6.0 ns. At 1500 the transmitter takes two stages; at 1000 the receiver
    can't keep full throughput (`--worst_case_throughput` is global, not per proc).
  - Top-level channels passed straight to spawned procs get no I/O flops (`--flop_inputs`/`--flop_outputs` apply to
    the top proc's own channel operations).
  - `bits` is a keyword (a member named `bits`: "Unexpected token in proc body").
- **A drop-in module** (`designs/jpeg-input/xls`, replacing a Verilog module under its name and exact ports) needs
  a hand-written wrapper (`adapter.sv`): codegen can name the module (`--module_name`) and the reset
  (`--reset=rst_i`, synchronous and active high by default), but not the clock (always `clk`: `CodegenOptions`
  has a `clock_name`, but `codegen_main` has no flag for it); channel ports are prefixed (`_name` for proc-scoped
  channels, `<package>__name` with `--lower_to_proc_scoped_channels=false`, which needs old-style procs); every
  channel gets valid/ready ports; the `--streaming_channel_{data,valid,ready}_suffix` flags apply to all channels
  alike, so they can't give inputs `_valid_i` and outputs `_valid_o`; and a struct is one port. A stateless proc
  (the shell) still gets `clk` and the reset port.
  - *An AXI-Stream handshake isn't always a channel.* The jpeg_input's accept depends on the word being offered
    (a stuffed `00` is taken without the downstream's accept; `last` ends the word early), and a receive's
    predicate can't depend on its own data (there's no peek); and a backpressured send stalls the whole
    activation, where the original keeps detecting markers. So, as for the ring and uart, the module is one
    always-completing stage: one always-valid channel carries a struct of all the inputs and one a struct of all
    the outputs, and the wrapper packs and unpacks them.
- **A cycle-exact proc network** (`designs/jpeg-idct2d/xls`): procs joined by depth-0 channels, each one stage
  without I/O flops, behave as modules joined by wires (a value sent in a cycle is received in it), with limits:
  - Codegen instantiates internal channels' FIFOs as an external `xls_fifo_wrapper` (`--fifo_module`'s default),
    which the user provides; a depth-0 bypass FIFO is wires (its `adapter.sv`). With `--fifo_module=
    --materialize_internal_fifos` instead, even depth 0 gets a slot of registers, reset (W + 3 flops a channel,
    which synthesis can't remove). No-data (`chan<()>`) FIFOs are materialized regardless (`--nodata_fifo_module`
    defaults to empty).
  - A proc's input readiness is its outputs' readiness, so procs in a cycle form a combinational loop of readies:
    the network must be a pipeline (a DAG). Same-cycle feedback, e.g. a controller deciding a buffer's pop from its
    level (`designs/jpeg-output/xls`), needs one proc (sub-blocks as functions over state structs), or a FIFO with
    `register_push_outputs` to break the loop (above), at its cost.
  - A receive's predicate (backpressure) stalls the sender's whole activation, so every register of the upstream
    procs waits on the downstream's readiness: a term in each load enable, and enables on registers that had none
    (347 flop bits in jpeg-idct2d, until its transpose buffer took every value).
  - A proc's channels are fixed, so a parametric variant without some inputs still takes them: its receives get a
    constant-false predicate and the parent passes channels with no sender (`let (_, c) = chan<()>("unused")`,
    accepted; codegen ties such a FIFO's `push_valid` to 1).
  - A top proc's channel array (one channel per receiver, since a channel has one) whose elements go both to
    spawned procs and to the top's own `next` crashes the IR converter ("No channel or array object is mapped
    to: channel_reference") unless the top stores the whole array as a member and indexes it in `next`.
- **A whole design of coupled stages** (`designs/jpeg-decoder/xls`): every pair of neighboring stages is coupled
  both ways in a cycle (accepts, pops, a lookup's request and result), so the proc network above would be a loop of
  readies; the decoder is one proc whose stages are step functions over state structs (as jpeg-output's sub-blocks),
  with functions of the state alone for the outputs a stage needs before its neighbor steps. A proc can't be
  called or embedded as a function, so the reused designs' procs were rewritten as step functions (members to a
  struct, `read`/`write` to fields of the argument and result).
  - **Miscompile** (`opt_main`, its `cond_spec(Bdd)` pass): with `complete: bool[2]` and `wr_blk: u1` in state,
    `let wr = valid && !complete[wr_blk]; ... if wr { update(mem, (bank, wr_blk ++ addr), d) } else { mem }` (a
    two-index update of `mem: u32[32][4]`) came out as `wr = valid && !complete[0]`, so writes to block 1 were
    dropped while block 0 was full. Not with a one-index update or a two-bit `wr_blk`. Worked around by holding
    the flags as bits (`complete: u2`, `complete[wr_blk +: u1]`). Found by simulation; `--passes_bisect_limit` and
    `--ir_dump_path` locate the pass.
  - Module constants are evaluated at typecheck, so tables are built at compile time by ordinary functions with
    `for` loops (`const T = table<{count(BITS)}>(BITS, HUFFVAL)`: a parametric expression needs braces). The
    evaluator rejects an out-of-range `update` ("Update index 12 is out of bounds"), which IR treats as a no-op.
  - A `let` shadowing an imported module's name breaks later references (`idct::Sample`: "Invalid colon
    reference"). In a packed port, an array's element 0 is in the LSBs (a struct's first field is in the MSBs).
- **XLS's memories are external**: `--ram_configurations` rewrites request/response channels into RAM ports for a
  user-provided RAM, but schedules the response at least a stage after the request ("Impossible to schedule ...
  Try `--pipeline_stages=2`"), so a one-stage design keeps its RAMs as proc state arrays, reset like all state.
  That's observable where an original shows a memory's stale contents after a reset: jpeg-output (whose buffers,
  popped empty, show their RAM's last read, and whose id FIFO's head is read when empty) fails its testbench at 12
  of 40 seeds (`+seed`), and passes all 40 with those resets deleted from the generated Verilog.
- **No library FIFO or RAM**: the stdlib is math (`std`, floating and fixed point, `acm_random`), and XLS's FIFOs are
  channels between procs, which can't be flushed or read without popping (no peek). So the JPEG designs' FIFOs
  (flushed at an image start, head read every cycle) are hand-built, as state structs or inline state: library code
  (METRICS.md "Code tiers"); their memories are state arrays, the language's primitive.
- `out` is a keyword (a member named `out`: "Unexpected token in proc body: keyword:out").
- **Two proc syntaxes.** The docs and examples at this release use the new `impl`-style procs (`proc P { members
  }` plus `impl P { fn new(...) -> Self; fn next(self) }`, with `#![feature(explicit_state_access)]` for
  `read(self.s)`/`write(self.s, v)`); older code and many tutorials use `config(...)`/`init {}`/`next(state)`.
  Both work; `dslx_fmt` formats both. The ring uses the new style.
- **Type generics** (`<T: type>`, the `@generic` variant) need `#![feature(generics)]` (the parser otherwise says
  "Generic type keyword 'type' is not permitted in this context"). With old-style procs, spawning with a *struct*
  type argument fails with "type mismatch: Payload vs. Payload" (tuples and bits types work); `impl`-style procs
  handle struct payloads, including from an importing module.
- **Parametric tops**: codegen needs a concrete top, so a parametric proc is instantiated by an empty wrapper proc
  that `spawn`s it (`Ring<u32:4, u32:16>::new(ins, outs).spawn()`). With proc-scoped channels (the IR converter's
  default now; `--lower_to_proc_scoped_channels`) and `--multi_proc` (default), codegen emits both modules. The
  docs' warning that such spawner procs get optimized away (needing a mangled `--top`) predates that.
  Two tops spawning one parametric proc at different values (`designs/jpeg-idct/xls`: `Idct<W, OUT_SHIFT,
  TRANSPOSED>`, a `bool` parametric among them) give one specialized module each, mangled with the values in
  parametric-name order (`__jpeg_idct__Idct__11_0_16_next`), under the top's thin module; built separately, the two
  files share no module names.
- Any `sN`/`uN` is a type keyword, so a field can't be named `s5` ("Expected 'identifier', got 'keyword:s5'"). A
  `let` shadows a function of the same name ("An invocation callee must be a function ... Unexpected callee").
  `map(xs, f<W>)` takes a parametric function's instance. Signed `/` truncates toward zero, as Verilog's does.
  `zero!` fails on a struct with a field of an enum that has no 0 member ("does not have a known zero value").
- `--codegen_version=2` rejects proc-scoped channels; the default (1.5) is required.
- `codegen_main` needs `--delay_model` even with `--pipeline_stages` (no default: "No delay estimator found named
  \"\""); `unit` is enough when the stage count is fixed. It also needs `--pipeline_stages` or `--clock_period_ps`.
- `ir_converter_main` doesn't find the stdlib without `--dslx_stdlib_path` (its default is a Bazel runfiles path).
- Per-stop logic needs `unroll_for!`: the same loop as a plain `for` (with channel operations in its body, or in a
  parametric proc's `next` even without) crashes the IR converter with an internal error ("XLS_RET_CHECK failure
  ... AST node had no associated IR value") rather than a diagnostic. `update(array, i, v)` builds the next state;
  `update(a, (i, j), v)` a multi-dimensional array's.
- **Clock gating** (`@low-power`): XLS emits no clock gates, but codegen derives load enables from validity: a
  pipeline register loads only when its stage completes a valid activation (`p0_x <= p0_stage_done ? x : p0_x`,
  `p0_stage_done` being the inputs' `_vld` and the downstream stage's readiness), which synthesis's clock-gate
  insertion turns into gating of idle stages. Proc state loads on every activation unless written conditionally
  (`if c { write(self.s, v) } else { () }` becomes a predicated `next_value`, a load enable), and an array state
  element is one register with one predicate, so the ring's per-stop packet registers hold their value with a mux
  (`Slot { valid: false, ..regs[i] }`), which synthesis turns into enables. The ring's registers being state, it
  gets nothing from the automatic enables.
  `opt_main` rewrites `if c { update(a, i, v) } else { a }` into `update(a, i, if c { v } else { a[i] })`, so the
  hold path goes through a read mux. Synthesis still finds the per-entry enables (uart's FIFOs) unless the next
  array also feeds other logic (riscv's register file, when ID read the written array, got none); a conditional
  `write(self.regs, update(...))` keeps the condition as the state's predicate.

## Makerchip integration notes

- **Dependencies**: the compile needs `ir_converter_main` (13 MB), `opt_main` (38 MB), `codegen_main` (60 MB) and
  the stdlib `.x` files: ~110 MB of statically linked binaries, no runtime environment. `interpreter_main`
  (111 MB) adds DSLX tests/simulation. Small enough to ship on a server; heavy for the VS Code extension but
  feasible as a one-time download (Linux x64 only; no macOS/Windows/ARM builds).
- **Latency**: ~1 s cold, dominated by typechecking `std.x` when imported (10 ms otherwise); no server mode, but
  the three tools are fast enough per compile.
- **Security**: compiling runs no user code beyond the DSLX constexpr evaluator (`new`/`spawn` configuration,
  parametric expressions), which has no I/O; resource limits suffice. `#[extern_verilog]` FFI templates only
  paste text into the output.
- **Network**: none.
- **Errors and debug**: errors give `file:line:col` spans with a source excerpt and a caret
  (`TypeInferenceError: size mismatch: uN[32] vs. uN[2]`), followed by noise (a protobuf `status_payload`,
  a C++ "Source Location Trace") that a front end should strip. IR nodes carry source positions, and
  `codegen_main --output_verilog_line_map_path` writes a Verilog-line to DSLX-line map, which could drive
  waveform-to-source navigation; many Verilog wires keep their DSLX `let` names.
- **Codegen options are part of the design**: the timing (`--pipeline_stages`, `--clock_period_ps`, I/O flops,
  reset name) isn't in the DSLX source, so a Makerchip integration needs a per-design place for them (as
  `codegen.flags` here) and should show the resulting schedule (`--output_schedule_path`) since it determines
  cycle behavior. The valid/ready port convention per channel is regular enough to map to TL-Verilog `$valid`/
  `$ready` signals automatically.
- **Multi-file/libraries**: `import foo;` (or `import a.b.c;`) resolves `.x` files under `--dslx_path`
  directories; the stdlib (floating point, fixed point, `std`) is bundled. No package manager.
- **Native sim**: DSLX `#[test]` functions and procs run in `interpreter_main` (untimed:
  activations and channel messages, not cycles); the cycle behavior exists only after codegen.

<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, for jpeg-input and jpeg-input-glue, 2026-12-01, verbatim. Token counts in it predate the flow counting build settings files (designs/jpeg-input/SPEC.md "Measures"). Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

## Summary

Both designs are done for both HDLs. Every full `--no-record` run passes Sim and Gate sim, and the clock-gated gate sim too. Nothing was committed and no other HDLs' files were touched.

| | Glue shell: Sim / Gate | Shell total tokens | Module: Sim / Gate | Module core / total tokens |
|---|---|---|---|---|
| **xls** | PASS / PASS | 644 (adapter.sv 375 + .x 269) | PASS / PASS | 1913 / 2668 (adapter 375, .x 2293) |
| **kanagawa** | PASS / PASS | 630 (adapter.sv 441 + .k 189) | PASS / PASS | 1528 / 2232 (adapter 441, .k 1791) |

Module synthesis results:

| | sky130 area | Flops | Crit. path | iCE40 LUTs | Generated lines | Build time |
|---|---|---|---|---|---|---|
| **xls** | 5739 µm² | 121 | 5.76 ns | 343 | 644 | 0.26 s |
| **kanagawa** | 7208 µm² | 130 (the count misses enable flops, as noted before) | 6.45 ns | 460 | 2070, runtime included | 3.9 s |

**Files**
- XLS: `/home/steve/repos/hdl-apples-to-apples/designs/jpeg-input/xls/{jpeg_input.x, adapter.sv, codegen.flags}` and `/home/steve/repos/hdl-apples-to-apples/designs/jpeg-input-glue/xls/` with the same three files.
- Kanagawa: `/home/steve/repos/hdl-apples-to-apples/designs/jpeg-input/kanagawa/{jpeg_input.k, adapter.sv}` and `/home/steve/repos/hdl-apples-to-apples/designs/jpeg-input-glue/kanagawa/` with the same two files.
- Toolchains: `/home/steve/repos/hdl-apples-to-apples/toolchains/xls/build.sh` and `README.md`, and `/home/steve/repos/hdl-apples-to-apples/toolchains/kanagawa/README.md`.

## XLS (DSLX)

**How the interface was produced.** It can't be produced natively, so a counted `adapter.sv` named `jpeg_input` wraps the generated `jpeg_input_xls`.
- **What codegen does give:**
  - the module name, via `--module_name` in `codegen.flags`;
  - the reset, via `--reset=rst_i`, which is synchronous and active high by default;
  - one stage with no I/O flops (`--pipeline_stages=1 --flop_inputs=false --flop_outputs=false`), so outputs follow inputs combinationally.
- **What it can't give:**
  - The clock is always `clk`. `CodegenOptions` has a `clock_name`, but `codegen_main` has no flag for it.
  - Channel ports are prefixed: `_name` for proc-scoped channels, or `<package>__name` with global channels, which also need old-style procs.
  - Every channel gets `_vld`/`_rdy` ports. `#[channel_flow_control("none")]` still emits them (rechecked).
  - The `--streaming_channel_*_suffix` flags apply to all channels alike, so inputs can't be `_valid_i` while outputs are `_valid_o`.
  - A struct becomes a single port.
- **Why the streams aren't XLS channels.** `inport_accept_o` depends on the byte being offered (a stuffed 00 is taken without the downstream accept, and `last` ends a word early). A receive's predicate can't depend on its own data, and DSLX has no peek. Also, a backpressured send stalls the whole activation, while the original keeps updating some state during a stall: `start_q` is cleared on an SOS marker inside DQT data.
- **What I did instead.** As in ring and uart, one proc, one always-completing stage. One always-valid channel carries a struct of all inputs and one carries a struct of all outputs; the adapter packs and unpacks them (first field is the MSB) and ties `vld`/`rdy` high.

**Build integration.**
- `gen/jpeg_input.sv` holds a single module, `jpeg_input_xls`. The host compiles it together with `adapter.sv`.
- I extended `build.sh` generically:
  - For a drop-in design (`design.toml` has `dropin`), the top proc and `.x` file are named after the module being replaced. Before, the name came from the design directory, and `jpeg-input` isn't a valid identifier.
  - `codegen.flags` can now override `--module_name`; a repeated flag's last value wins. I checked that ring still builds.
  - Both changes are noted in the README.
- A stateless proc (the shell) still gets `clk` and reset ports.

**Shell vs module glue.** The only difference is the output construction: the shell sends `zero!<Outputs>()`, the module sends an `Outputs {..}` literal (pure wiring). The `explicit_state_access` feature line is kept in the shell so that the shell equals the module minus its core.

**Easy / hard.**
- Easy: `match` with range and or-patterns for marker classification, struct-update syntax for the frame capture, and all of it passed on the first simulation.
- Hard: the whole interface strategy, because the channel model can't express a data-dependent accept or a partial update while backpressured.
- Quirks I reproduced: the length's high byte is ignored, frame bytes are written every cycle (including gaps), and the field index wraps at 64.

**Observations for the comparison.**
- Every state element is reset, with no choice.
- `codegen.flags` isn't counted by `flow/metrics.py` (not in `LANGS`), although SPEC "Total" says design-specific build settings count. That's a flow question, which I didn't touch.

## Kanagawa

**How the interface was produced.** It can't be produced natively either, so a counted `adapter.sv` named `jpeg_input` wraps `jpeg_input_kanagawa` (the exported class, named with `[[name]]`).
- `[[name]]` only works on exported/extern classes. On methods or parameters it is a parse error.
- Ports are always `<method>_<arg>_in` / `<method>_result_out`, the clock and reset are `clk` and `rst`, and every module adds `rst_and_startup_done_out` and `stall_rate_*` ports.
- The logic is a `[[latency(0)]] Outputs cycle(bool reset, <one argument per input port>)` method that computes one cycle combinationally, in the sequential style. This is the only way to get a same-cycle accept: ordinary methods have FIFO-occupancy ready and results that arrive later.
- Kanagawa's own reset is followed by a startup sequence of about 20 cycles, so the adapter ties `rst` low and passes `rst_i` as the `reset` argument; only control state and the observable state is reset. The adapter also calls `cycle` every cycle and reverses the result struct (first field is the LSB).
- Callbacks were considered for the output streams: a `[[latency(0)]]` callback's result could carry the accept. They don't fit `data`, because `data_accept_i` matters when `data_valid_o` is 0, and `data_last_o` is asserted without valid.

**Build integration.** `gen/` holds three files:
- `jpeg_input_kanagawa.sv`: the core module plus a BasicBlock module, per-register modules, DebugView modules and an `_EsiWrapper`;
- `jpeg_input_kanagawa_types.sv` (packages);
- `kanagawa_rt.sv` (reset control, mock HAL registers, string table).

`build.sh` needed no change.

**Shell vs module glue.** The only difference: the shell's method returns `return {};`, while the module has `const Outputs out = {..wiring..}; return out;`.

**Easy / hard.**
- Easy: the sequential style. Reading `_step` after it has been written gives the next state, which is exactly the original's "SOF ends when next_state == ACTIVE" condition.
- Hard: a frontend bug, and a parse error on indexing a cast directly.

**Toolchain issues (new, in the README).**
- Frontend bug (1.4.0): `make_optional<uint8>(step == Step::Scan, b)`, where `step` is a local enum variable, fails with "Invalid conversion from `unresolved` to `bool`". Comparing the member directly, or binding the condition to a `const bool` first, works.
- `cast<bool[4]>(x)[i]` is a parse error; bind the cast to a `const` first.
- Designated initializers zero any fields they don't name, as documented.

## Cross-HDL observations

- Both HLS languages needed a hand-written wrapper, and it is most of the glue: 58% for XLS, 70% for Kanagawa.
- Both express the module as "one activation or call per cycle", i.e. RTL inside the language. Neither the XLS channel model nor Kanagawa's threads and FIFOs can express an AXI-Stream accept that depends combinationally on downstream accepts and on the offered data.
- Kanagawa additionally can't use its own reset for a module that must respond right after reset.
- No spec or testbench problems found.

## Draft commit message

There's no git history in this repo, so I left no `SQUASH_MSG` draft.

<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-28, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

**Status: done.** Both the base ring and the `@generic` variant match the spec cycle for cycle and pass the testbench (Sim=PASS). Nothing is committed, and every `bin/compare` run used `--no-record`.

**Metrics from bin/compare:**
- `xls: Core lines=16, Core tokens=253, Total lines=36, Total tokens=485, Total chars=971, Build (s)=0.97, Sim=PASS, Generated lines=287, sky130 cells=253, sky130 area (µm²)=2830.2144, Flops=80, iCE40 LUTs=89, Crit. path (ns)=1.757, Power (mW)=0.5122`
- `xls@generic`: the same hardware numbers. Total lines=37, chars=996, Build 0.98 s.

**Files**
- `/home/steve/repos/hdl-apples-to-apples/toolchains/xls/install.sh`: installs the pinned prebuilt release `v0.0.0-11261-g6081a2aec` into `tools/xls`. The download is 143 MB, it unpacks to 390 MB, and it takes about 10 s. No sudo or Bazel needed.
- `/home/steve/repos/hdl-apples-to-apples/toolchains/xls/build.sh`: runs `ir_converter_main`, then `opt_main`, then `codegen_main`. The top is `<design>.x` and the proc in it named `<design>`. Codegen options come from `<src_dir>/codegen.flags`, because in XLS the timing belongs to the design but isn't written in the source (Bazel projects put it in `codegen_args`).
- `/home/steve/repos/hdl-apples-to-apples/toolchains/xls/README.md` and `features.toml`
- `/home/steve/repos/hdl-apples-to-apples/designs/ring/xls/` and `designs/ring/xls@generic/`, each with `ring.x`, `codegen.flags` and `adapter.sv`.

**Design.** It uses the current proc style the XLS docs teach (`impl` blocks with `#![feature(explicit_state_access)]`).
- The proc's state is the ring registers, so its next-state update is the one register per hop.
- Each stop has one input and one output channel:
  - Input uses `recv_if_non_blocking(..., !up.valid, ...)`. XLS drives the channel's ready from that condition, so `in_ready = !up_valid` comes straight from channel semantics.
  - Output uses `send_if(..., exits, data)`.
- The proc is parameterized by N and W, and a small wrapper top `spawn`s it with N=4, W=16.
- `codegen.flags` sets one pipeline stage and turns off input/output flops. Each activation is then one cycle and a same-stop packet exits combinationally. The adapter ties the output readys high.
- `dslx_fmt` leaves the source unchanged.

**Where XLS's channel model doesn't fit the spec** (written up in the README):
- **Outputs always have a ready.** DSLX channels are always valid/ready; there is no valid-only channel. With several sends in one stage, codegen adds an "already done" flop per output channel. With ready tied high they stay 0, but synthesis can't prove it, hence 80 flops instead of 76. I confirmed a proc with a single send gets none.
- **All state is reset**, including the 64 data bits the spec doesn't need reset; `--reset_data_path=false` only affects pipeline registers. That costs 64 extra AND cells. Together with the flops, area is 16% above SystemVerilog (2830 vs 2435 µm²) and the critical path is 1.76 vs 1.47 ns.
- **The scheduler can't help this design.** The ring's next state depends on its current state, so everything has to share one stage. A tighter clock fails with "cannot achieve full throughput. Try `--worst_case_throughput=3`", and two stages just adds an empty stage. The default input/output flops would break the same-cycle exit.

**Other gotchas**
- `ir_converter_main` needs `--dslx_stdlib_path` to find the standard library. `import std` alone takes about 0.9 s to typecheck, which is most of the build time.
- `codegen_main` needs `--delay_model` even when the stage count is fixed.
- Type parameters (`T: type`) need `#![feature(generics)]`. With the older proc syntax, passing a struct as the type argument fails with "type mismatch: Payload vs. Payload"; the new syntax works, including a struct imported from another module.
- A plain `for` containing channel operations crashes the IR converter with an internal error, so `unroll_for!` is required.
- `--codegen_version=2` doesn't support the channel style the converter now produces by default.
- Generated ports are named `_ins__0`, `_ins__0_vld`, `_ins__0_rdy` and so on, with structs packed first field in the most significant bits.
- Errors give file:line:col with a caret but carry protobuf and C++ trace noise. `--output_verilog_line_map_path` maps generated Verilog lines back to DSLX lines.

**Feature levels**
- payload-generic: 1 (explicit `T: type`, but only behind the experimental feature flag)
- timing-abstraction: 3 (automatic scheduling; for the ring it is pinned by codegen options)
- flow-control: 2 (channels; the compiler derives valid/ready)
- declarations: 2 (`let` infers types)
- metaprogramming: 1 (parametrics and compile-time evaluation)
- type-safety: 2
- implicit-clock: 1 (the language has no clock; codegen adds clk/reset)
- native-sim: 2 (the DSLX interpreter, which is untimed, not cycle-level)
- Categories: kind standalone; paradigms hls, dataflow, functional; replication generate.

**Shared changes I'd like you to make**
1. Add an XLS (DSLX) row to the HDL table in README.md, linking `designs/ring/xls/ring.x` and `toolchains/xls/README.md`, and remove "XLS (DSLX)" from "Possible next steps".
2. Possibly add an MAKERCHIP.md note: XLS's timing lives in codegen options rather than the source, so an integration needs a per-design place for those options and should show the schedule.
3. Record results with `bin/compare ring xls` and `bin/compare ring xls@generic`.
4. Add XLS to the repo's draft commit message (`.git/SQUASH_MSG`). I didn't edit it because other agents share it.

`flow/metrics.py` needed no change, since `.x` is already listed.

## Recorded results

`bin/compare ring xls` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | xls | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 251 / None / None / 375 / 865 | 180 / None / None / 323 / 412 |
| sky130 area (µm²) / flops | 2,988 / 80 | 2,495 / 76 |
| Logic depth | 3 | 3 |
| Power / tool-gated power (mW) | 0.5411 / 0.5488 | 0.4998 / 0.4998 |

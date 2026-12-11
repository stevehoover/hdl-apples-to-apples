<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-28, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

## Kanagawa added: Sim=PASS for both the base ring and @generic, but only through RTL-style workarounds

Kanagawa installs from the prebuilt v1.4.0 release with a pinned sha256. To match the spec cycle for cycle I had to set aside the language's scheduling and flow control, and model the spec's reset outside Kanagawa's own reset. Nothing is committed.

**Metrics line** (`bin/compare ring kanagawa --no-record`):
`kanagawa: Core lines=17, Core tokens=183, Total lines=35, Total tokens=269, Total chars=655, Build (s)=1.95, Sim=PASS, Generated lines=1097, sky130 cells=267, sky130 area (µm²)=3738.5856, Flops=9, iCE40 LUTs=96, Crit. path (ns)=2.453, Power (mW)=0.4588`

`kanagawa@generic` also passes with the same hardware numbers (Total tokens=263).

**Files** (all under /home/steve/repos/hdl-apples-to-apples/):
- `toolchains/kanagawa/install.sh`: about 5 s. It deletes the bundled 152 MB docs generator (sandcastle), so the install is 53 MB in `tools/kanagawa`, plus a `tools/bin/kanagawa` symlink.
- `toolchains/kanagawa/build.sh`, `toolchains/kanagawa/README.md`, `toolchains/kanagawa/features.toml`
- `designs/ring/kanagawa/{ring.k, adapter.sv}`
- `designs/ring/kanagawa@generic/{ring.k, adapter.sv}`: `template <auto N, typename T> class Ring`, used as `Ring<4, uint16>`.

**How it matches the spec, and why that's a finding:**
- **Normal methods are too slow.** An ordinary exported method registers its arguments and returns through a FIFO, so results take 2 or more cycles. Its ready signal reflects FIFO occupancy, not the ring's state.
- **Free-running threads are too slow.** A `[[reset]]` loop runs one iteration every 3 cycles and only starts about 27 cycles after reset. The one-iteration-per-cycle form (`atomic do`) can't call callbacks, so it can't do I/O.
- **What works:** a `[[latency(0)]]` exported method `tick` computes one cycle combinationally, with the ring registers as class members. The adapter calls it every cycle. `in_ready` and the outputs are plain return values. This is effectively RTL written in Kanagawa syntax.
- **Reset:** after `rst` deasserts, Kanagawa holds the design in reset for a startup sequence (18+3 = 21 cycles here, floor 12+). The testbench offers packets one cycle after its 4-cycle reset, so connecting `rst` makes the test fail (confirmed). Instead, `tick` takes the spec's reset as an argument, which also clears only the valid bits. The adapter ties Kanagawa's `rst` low and relies on power-up initial values in the runtime's reset logic. That's fine in Verilator and on FPGAs, but it isn't a real ASIC reset; the README says so.
- **Cost:** every ring flop becomes an enable flop (76 `edfxtp`). The internal reset flop driving all 76 enables is the critical path: 2.45 ns vs 1.47 ns for SystemVerilog. Area is about 54% larger, and 9 extra flops are the reset sequencer.

**Other gotchas** (all in the README):
- There is no default library path, so `--base-library` and `--import-dir` are required. Without them the error is an unhelpful parse error.
- `-o` is a filename prefix, not a directory.
- The default parallelism peaks at 1.6 GB of memory even for the ring; `-j1` uses 210 MB and is just as fast. A build takes about 2 s, almost all frontend.
- Generated code needs Kanagawa's SystemVerilog runtime. `build.sh` collects the needed modules transitively into `gen/kanagawa_rt.sv` (612 lines, more than the design's 413).
- That runtime uses the vendor-neutral "mock" primitives, which refuse to compile without `SIMULATION` defined and include an `initial assert` that synthesis keeps and OpenSTA can't parse. `build.sh` strips both.
- Compiler bug in 1.4.0, still on `main`: with exactly one reset consumer it declares `logic reg_rst_delayed;` but indexes it `[0]`, which Verilator rejects. `build.sh` patches the declaration.
- Struct fields are packed in reverse order (first field in the low bits).
- Inside a thread, reading a member after writing it sees the new value, so the ring snapshots `_ring` before its loop. Without the snapshot the testbench fails (verified).
- Type errors give only file and line, with mangled type names.

**Feature levels:**

| Feature | Level | Basis |
|---|---|---|
| payload-generic | 1 | Explicit template type parameter |
| timing-abstraction | 3 | Compiler schedules automatically; the ring had to pin timing with `[[latency(0)]]` |
| flow-control | 2 | Compiler derives valid/ready, but it couldn't express `in_ready = !up_valid` |
| declarations | 1 | Locals use `auto`; state is declared separately with explicit types |
| metaprogramming | 1 | Templates, `static for`/`static if` |
| type-safety | 1 | Integer narrowing on assignment is silent |
| implicit-clock | 1 | No clocks or resets in the source |
| native-sim | 0 | Testbenches can be written in Kanagawa, but they always simulate the generated SystemVerilog; I was torn between 0 and 1 and took the lower |

Categorical: kind = standalone; paradigms = hls, sequential; replication = generate, higher-order.

**Requested shared changes:**
1. In `flow/compare.py`, the flops count matches only `sky130_fd_sc_hd__df*`, so it misses enable flops (`edfxtp`). Kanagawa shows Flops=9 but really has 85. Matching `e?df` would fix it.
2. Add Kanagawa to the README's HDL table: Kanagawa | HLS (wavefront threading), C++-like standalone | `designs/ring/kanagawa/ring.k` | `toolchains/kanagawa/README.md`.
3. Optionally, in `verilog_metrics`, recognize `// file.k:line:col` comments as source mapping; Kanagawa currently shows none.

No `LANGS` edit was needed because `.k` is already listed. I cleaned up the temporary downloads and the @generic build dir; `build/ring/kanagawa` (4 MB of logs) is kept.

## Recorded results

`bin/compare ring kanagawa` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | kanagawa | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 131 / None / None / 225 / 611 | 180 / None / None / 323 / 412 |
| sky130 area (µm²) / flops | 3,835 / 85 | 2,435 / 76 |
| Logic depth | 3 | 3 |
| Power / tool-gated power (mW) | 0.6035 / 0.5862 | 0.49 / 0.49 |

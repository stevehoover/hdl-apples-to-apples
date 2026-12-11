<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-28, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

PipelineC is working: both the base ring and the @generic variant pass simulation (Sim=PASS), and every hardware number matches the SystemVerilog baseline exactly. Nothing is committed. The repo has no commits yet and several agents share it, so I didn't write a SQUASH_MSG draft; that's yours to do.

**Metrics** (`bin/compare ring pipelinec --no-record`):
```
pipelinec: Core lines=12, Core tokens=133, Total lines=32, Total tokens=252, Total chars=697, Build (s)=2.94, Sim=PASS, Generated lines=891, sky130 cells=167, sky130 area (µm²)=2434.8352, Flops=76, iCE40 LUTs=88, Crit. path (ns)=1.47, Power (mW)=0.4883
pipelinec@generic: Core lines=12, Core tokens=157, Total lines=41, Total tokens=371, Total chars=983, Build (s)=2.81, Sim=PASS, (hardware metrics identical)
```

**What I built**
- **Install:** `install.sh` shallow-fetches pinned commit `3354a757` (master, 2026-11-27) into `tools/pipelinec`, about 111 MB in about 3 s, and links `tools/bin/pipelinec`. It's idempotent and runs via `bin/install pipelinec`. It needs no pip packages (pycparser is bundled); just the system `python3` (3.8 or later), `cpp`, and GHDL from the OSS CAD Suite.
- **Build:** `build.sh` runs `pipelinec <file>.c --comb --no_synth` into `work/`, converts to Verilog with `ghdl --synth`, then renames record-field nets with a perl step (see gotchas). Builds take about 3–4 s.
- **Base ring:** one `#pragma MAIN_MHZ ring 100.0` function, written "clock by clock". Registers are a `static stream(packet_t) ring_regs[N]`, the stops are an unrolled `for` loop, and the next state is snapshotted in `next[]`. That's needed because C runs top to bottom within a cycle, so stop i+1 would otherwise read stop i's new value. Reset is manual logic; the C front end has no reset feature. `adapter.sv` maps the flattened struct ports and the `clk_100p0` clock name.
- **@generic:** `ring.h` defines a multi-line `DECL_RING(name, n, dest_t, data_t)` macro, the same style as PipelineC's own `DECL_STREAM_TYPE` and `handshake.h`. `ring.c` instantiates it with `uint16_t`. The type parameter is plain text substitution, so it is not type-checked, and errors point at the line that invokes the macro.
- **README:** explains that automatic pipelining is the core feature but only applies to pure functions (no `static` state) and needs a synthesis tool in the loop for timing feedback. Stateful code like the ring is never pipelined. It also covers the gotchas and Makerchip notes below.

**Key gotchas**
- **Slow built-in conversion:** PipelineC's own `--verilog` takes about 30 s, against about 0.2 s for calling `ghdl --synth` directly. Its script compiles all the VHDL with GHDL's code generator, including a generated package of about 66k lines, even for the ring.
- **VHDL reserved words:** C names pass into VHDL unchanged. I first named the ports `in`/`out`; that compiled in PipelineC, then failed in GHDL with errors in the generated package, far from the source.
- **Timing analysis broke on GHDL's names:** GHDL names record-field nets `\sig[field]`, and OpenSTA rejects them with "Error: stoi", so critical path and power came out empty. `build.sh` renames them to `\sig.field`, which fixed it.
- **Port layout:** struct and array ports become VHDL records, which GHDL flattens with a record's first field in the low bits and an array's element 0 in the high bits.
- **Macros:** a `//` comment inside a multi-line macro swallows the line-continuation backslash, so use `/* */`. `stream.h` already declares `stream(uint32_t)`, so declaring it again is a C redefinition error.
- **Widths:** conversions are C-like and silent; for example, assigning a 16-bit value to a 2-bit variable just truncates.
- **Errors:** syntax errors are terse ("pycparser says you messed up ... before: return"). Semantic errors are Python tracebacks ending in a `file:line:col` message.
- **Source mapping:** generated signal names embed the C line and column, so waveforms could be traced back to the source.
- **Project status:** the upstream repo has been renamed PypelineC. Its new Python front end, Pypeline, gets the new features (generics, native simulation, resets), and the C front end used here is now called "legacy". The README says this.

**Feature levels** (`toolchains/pipelinec/features.toml`): kind is standalone; paradigms are sequential and hls; replication is generate.

| Feature | Level | Why |
|---|---|---|
| payload-generic | 1 | Macro with a type argument; textual, unchecked |
| timing-abstraction | 3 | Automatic pipelining of pure functions to the MAIN_MHZ target, using synthesis timing feedback; the ring's stateful code doesn't use it |
| flow-control | 1 | `stream`/handshake library macros, plus `#pragma FEEDBACK` |
| declarations | 1 | Declared where defined, with explicit `uintN_t` widths |
| metaprogramming | 0 | C preprocessor and constant-bound loops |
| type-safety | 0 | Silent truncation and extension |
| implicit-clock | 1 | Registers use their MAIN's clock implicitly; there is no reset domain |
| native-sim | 0 | `--sim` simulates the generated HDL |

**Requested shared changes**
1. Add PipelineC to the HDL table in `README.md`: `| PipelineC | C-like, auto-pipelining (HLS-like) | [ring.c](designs/ring/pipelinec/ring.c) | [README](toolchains/pipelinec/README.md) |`, and drop it from "More HDLs".
2. Optionally, make `flow/compare.py` robust to escaped identifiers containing `[name]` before handing the netlist to OpenSTA, for example by renaming them in Yosys before `write_verilog`. That would let `build.sh` drop its perl rename.
3. `flow/metrics.py` needs nothing: `.c` and `.h` are already listed.

Files are in /home/steve/repos/hdl-apples-to-apples:
- toolchains/pipelinec/install.sh
- toolchains/pipelinec/build.sh
- toolchains/pipelinec/README.md
- toolchains/pipelinec/features.toml
- designs/ring/pipelinec/ring.c
- designs/ring/pipelinec/adapter.sv
- designs/ring/pipelinec@generic/ring.h
- designs/ring/pipelinec@generic/ring.c
- designs/ring/pipelinec@generic/adapter.sv (a copy of the base adapter)

## Recorded results

`bin/compare ring pipelinec` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | pipelinec | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 148 / None / None / 244 / 513 | 180 / None / None / 323 / 412 |
| sky130 area (µm²) / flops | 2,495 / 76 | 2,435 / 76 |
| Logic depth | 3 | 3 |
| Power / tool-gated power (mW) | 0.4998 / 0.4998 | 0.49 / 0.49 |

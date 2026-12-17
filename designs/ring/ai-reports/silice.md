<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-28, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

**Status: done. Silice installs, builds and passes simulation (Sim=PASS) for both the base ring and an `@generic` variant.** Nothing is committed. I didn't touch `.git/SQUASH_MSG`: one already exists, probably the caller's or another agent's, so it needs a Silice line added by whoever owns it.

**Metrics lines** (`bin/compare ring <impl> --no-record`):
- `silice: Core lines=28, Core tokens=279, Total lines=39, Total tokens=436, Total chars=1134, Build (s)=0.04, Sim=PASS, Generated lines=455, sky130 cells=167, sky130 area (µm²)=2434.8352, Flops=76, iCE40 LUTs=88, Crit. path (ns)=1.47, Power (mW)=0.4883`
- `silice@generic: Core lines=29, Core tokens=286, Total lines=47, Total tokens=497, Total chars=1439, Build (s)=0.04, Sim=PASS, Generated lines=506, sky130 cells=167, sky130 area (µm²)=2434.8352, Flops=76, iCE40 LUTs=88, Crit. path (ns)=1.47, Power (mW)=0.4883`

The synthesis results are identical to the SystemVerilog baseline.

**Files** (all under `/home/steve/repos/hdl-apples-to-apples/`):
- `toolchains/silice/install.sh`: Silice has no releases or tags, so it builds commit `620487d6` from source. It does a shallow clone plus only the `LibSL-small` submodule, then CMake into `tools/silice`, symlinks `tools/bin/silice`, and deletes the source tree. It takes about 70 s, peaks around 100 MB and leaves 13 MB. It needs the system `javac` to regenerate the ANTLR parser. Re-running it exits immediately.
- `toolchains/silice/build.sh`: compiles each `<src>/<top>.si`, exporting the unit named after the file (`--export <top>`) with the empty "bare" framework. It runs in `work/` because Silice writes about 10 log files next to its input and output. Output goes to `gen/<top>.sv` (Silice emits SystemVerilog casts).
- `designs/ring/silice/{ring.si,adapter.sv}`: one unit per stop, each with an `always` block. The stop's registered `output` is the hop register; `output!` ports are combinational. `= 0` gives a synchronous reset on the valid bit only, and `= uninitialized` leaves the other registers unreset. Stops are replicated with a Lua `$$for` loop and `<I=$i$>` instantiation parameters.
- `designs/ring/silice@generic/{ring.si,adapter.sv}`: the stop and ring use `input auto` / `sameas(...)` ports, so the payload width comes from the bindings. A concrete 16-bit `ring` wrapper is needed because a unit with `auto` ports can't be exported.
- `toolchains/silice/README.md` and `toolchains/silice/features.toml`.

**Key gotchas:**
- **Same-cycle reads see new values.** Inside an `always` block, reading a variable after assigning it gives the new value. A single-unit loop over stops therefore either fails with a "combinational cycle" error (one shared vector) or, with one variable per stop, compiles and is silently wrong (19 flops, Sim=FAIL). Using a unit per stop with a registered `output` is the clean fix.
- **`auto` port errors are cryptic.** Variables bound to `auto` ports must be declared before the instance; otherwise you get "cannot find value of 'UP_DATA_INIT' … unit ''". An `auto` port bound to a slice takes the whole variable's width and then errors. `auto` locals parse but fail; `sameas` locals work.
- **Assignment truncation is silent.** The linter's width warning is compiled out; only binding width mismatches warn.
- **Compiling runs arbitrary user code.** The Lua preprocessor has full `os`/`io` (I confirmed `$$os.execute` runs a shell command at compile time), so Makerchip would need to sandbox it.
- **Harmless but noisy output.** Every exported port triggers a "pin not declared in framework" warning plus a CL0006 report, and `--no-pin-check` doesn't silence it. The generated top also has extra `in_run`, `out_done` and `out_clock` ports; the adapter ties `in_run` high.
- **Source mapping.** Errors give file, line and a caret excerpt, and lines map back through the Lua preprocessor. There are no source maps, but generated names follow Silice names systematically. A YoWASP (WebAssembly) package exists, but it was last published March 2025.
- **Algorithms and pipelines aren't used.** The ring is one stage with feedback around it, so the README describes them for the timing-abstraction rating instead.

**Feature levels** (`kind = standalone`, `paradigms = [rtl, sequential]`, `replication = [host-loop]`):

| Feature | Level | Basis |
|---|---|---|
| payload-generic | 2 | `auto`/`sameas` inferred at instantiation; payloads are bit vectors only |
| timing-abstraction | 2 | `->` pipeline stages with automatic trickle-down, `^=`/`v=`/`vv=`, `stall`; algorithms become FSMs by explicit rules, no automatic scheduling |
| flow-control | 2 | compiler-generated algorithm run/done handshakes and pipeline stage validity; plain streams like the ring stay manual |
| declarations | 1 | |
| metaprogramming | 2 | Lua with I/O, text generation |
| type-safety | 1 | |
| implicit-clock | 1 | |
| native-sim | 0 | Verilator/Icarus via Silice's frameworks |

**Requested shared changes:**
1. Add Silice to the HDL table in `README.md`: Kind "Standalone; always blocks, algorithms (FSMs), pipelines", Ring `designs/ring/silice/ring.si`, Toolchain notes `toolchains/silice/README.md`. Also remove Silice from "More HDLs" in "Possible next steps".
2. When results are recorded, run `bin/compare ring silice` and `bin/compare ring silice@generic` (I didn't record, per instructions).
3. Optionally, add the Silice lessons to `MAKERCHIP.md`: compile runs Lua code (needs a sandbox), one 4.4 MB binary with about 0.05 s compiles, and the framework model.

No change to `flow/metrics.py` is needed; `.si` is already in `LANGS`.

## Recorded results

`bin/compare ring silice` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | silice | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 223 / None / None / 479 / 639 | 180 / None / None / 323 / 412 |
| sky130 area (µm²) / flops | 2,495 / 76 | 2,435 / 76 |
| Logic depth | 3 | 3 |
| Power / tool-gated power (mW) | 0.4998 / 0.4998 | 0.49 / 0.49 |

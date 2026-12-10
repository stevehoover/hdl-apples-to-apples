<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-28, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

## DFHDL and Filament are both added, and all four implementations pass simulation (`--no-record`)

Results from `bin/compare ring <impl> --no-record`. Build times come from the shared machine, so they are noisy.

| impl | Core lines | Core tokens | Total lines | Total tokens | Total chars | Build (s) | Sim | Generated lines | sky130 cells | sky130 area (µm²) | Flops | iCE40 LUTs | Crit. path (ns) | Power (mW) |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| dfhdl | 17 | 211 | 29 | 330 | 872 | 11.4 | PASS | 111 | 167 | 2434.8 | 76 | 88 | 1.47 | 0.4883 |
| dfhdl@generic | 17 | 208 | 30 | 338 | 931 | 11.8 | PASS | 108 | 167 | 2434.8 | 76 | 88 | 1.47 | 0.4883 |
| dfhdl@dataflow | 17 | 181 | 28 | 286 | 737 | 12.0 | PASS | 113 | 238 | 3422.0 | 4 (undercounted, see below) | 89 | 1.47 | 0.5523 |
| filament | 23 | 387 | 56 | 824 | 1565 | 0.15 | PASS | 2001 | 167 | 2434.8 | 76 | 88 | 1.47 | 0.4883 |

- **dfhdl**: base ring in the register-transfer domain, DFHDL 0.23.3 on Scala 3.8.4. Its netlist is identical to SystemVerilog's.
- **dfhdl@generic**: payload type as a parameter, `class Ring[T <: DFType](val payload: T, ...)`. I also checked separately that a two-field struct payload compiles with the ring unchanged.
- **dfhdl@dataflow**: an extra variant I added. Its header asks whether the timing-agnostic dataflow domain can express the cycle-exact ring; the answer is yes.
- **filament**: no `@generic` variant, because Filament signals are bit vectors only (no structs or type parameters). The README explains this.

## Key gotchas

**DFHDL**
- **Area trap:** registers without `init` still hold their value during reset, so the 72 payload registers got an enable each (+41% area). The fix is to put them in a domain declared with `@timing.related(this, includeReset = false)` and write them from inside it with `new noReset.RTRegion:`. Declaring them there isn't enough: a register's process follows where it is assigned.
- The online docs are ahead of the 0.23.3 release: `flattenMode` and `top` are under `hw.annotation.*`, not where the docs put them.
- scala-cli found a stray second main class (`Ring$$anon$56`), so each source names its top with `//> using mainClass`, and `build.sh` relies on that.
- A design with a type parameter gets no entry point, so the generic variant adds `@hw.annotation.top class Ring16 extends Ring(Bits(16))`.
- Output goes to `sandbox/<Top>/hdl/` under the current directory, and the folder can't be set on the command line. `build.sh` runs in `work/` and moves `*.sv` to `gen/` and `dfhdl_defs.svh` to `gen/include/`.
- The default reset is already synchronous and active high, so no reset annotation is needed. JDK 17 works.
- In the dataflow domain, the conversion to registers is basic (its source marks valid/ready/stall handling as TODO). With `Int <> CONST` parameters the compiler crashed (`None.get`), so the variant uses plain Scala `Int` parameters.

**Filament**
- It builds from source with cargo in about a minute, about 390 MB, at a pinned `main` commit. The repo has no releases and no `Cargo.lock`, so dependency versions float.
- Calyx comes in as crates, so no separate Calyx install is needed. z3 comes from OSS CAD Suite; I removed the separate z3 download I had started with.
- The tutorial uses outdated syntax; `primitives/` and `tests/` show the current one.
- Bundle ports on the top component make the compiler panic. `main` therefore packs them with `SplitWire`/`ConcatBundle`, which put element 0 in the MSBs, and the adapter reverses the order with `{<<16{...}}`.
- Every gate is a component instance, which is why core tokens are about 2x SystemVerilog's.
- Output includes every primitive module (about 900 unused lines). A `generate ... using "<manifest>.toml"` block in source can run an external tool at compile time, which matters for sandboxing.

**Why the ring doesn't fit Filament's timeline types (the main finding, explained in the README):**
1. Types describe a single invocation, but the ring's state moves from one invocation (cycle) to the next. A ring built from the honestly typed `Delay` register is rejected ("available for ['G+1, 'G+2], required for ['G, 'G+1]").
2. The workaround is `ContPrev`, a trusted Verilog primitive whose type hides the cycle of latency. Every ring signal then sits in `['G, 'G+1]`, so the checker verifies widths but nothing about timing.
3. A packet's latency, `(dest - src) mod N`, depends on run-time data, but Filament latencies are compile-time values.
4. Ring arbitration is decided at run time on valid bits, while Filament's resource checks are static.

## Feature levels

| feature | DFHDL | Filament |
|---|---|---|
| payload-generic | 1 | 0 |
| timing-abstraction | 1 | 1 |
| flow-control | 0 | 2 (static validity only; the ring's valid bits are plain signals) |
| declarations | 2 | 1 |
| metaprogramming | 2 | 1 |
| type-safety | 2 | 2 |
| implicit-clock | 1 | 1 |
| native-sim | 1 | 1 |

- **DFHDL categories:** kind embedded, host Scala; paradigms generator, rtl, dataflow; replication host-loop.
- **Filament categories:** kind standalone; paradigm timeline-typed; replication generate.

## Shared changes I need you to make
1. Add DFHDL and Filament rows to the HDL table in `README.md`, and drop "DFiant, Filament" from "Possible next steps".
2. `flow/compare.py` counts flops with `sky130_fd_sc_hd__df\w+`, which misses enable flops (`edfxtp`). That is why dfhdl@dataflow shows Flops=4; `\w*df\w+` would count them.
3. Optionally, mention in `MAKERCHIP.md` the two security points: DFHDL can fall back to pulling a tools container image, and Filament's `generate` blocks can execute tools.

I didn't edit `flow/metrics.py`; `.scala` and `.fil` were already there. Nothing is committed. `.git/SQUASH_MSG` already existed (presumably yours or another agent's), so I left it alone. A suggested line for it: "Add DFHDL (RT ring plus @generic and @dataflow variants) and Filament (ring, plus a README on why timeline types don't fit the ring)". Scratch files in `/tmp` are cleaned up; the two installs use about 450 MB in `tools/`.

## Files
In /home/steve/repos/hdl-apples-to-apples:
- toolchains/dfhdl/{install.sh, build.sh, README.md, features.toml}
- designs/ring/dfhdl/{Ring.scala, adapter.sv}
- designs/ring/dfhdl@generic/{Ring.scala, adapter.sv}
- designs/ring/dfhdl@dataflow/{Ring.scala, adapter.sv}
- toolchains/filament/{install.sh, build.sh, README.md, features.toml}
- designs/ring/filament/{ring.fil, adapter.sv}

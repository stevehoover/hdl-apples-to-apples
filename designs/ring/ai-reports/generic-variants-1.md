<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-28, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

All four `@generic` variants pass the shared testbench (`bin/compare ring <hdl>@generic --no-record`: Sim=PASS), and none of them changes the hardware: the generated Verilog is byte-identical to the base for Chisel, SpinalHDL and Hardcaml, and differs only in `src` attributes for Amaranth. Core metrics are unchanged too; only the totals grow a little. Each variant reuses the base's `adapter.sv` unchanged, and nothing was committed.

| HDL | @generic mechanism | Core (lines/tokens) | Total lines | Total tokens | Total chars | Build (s) |
|---|---|---|---|---|---|---|
| Chisel | `class Ring[T <: Data](n: Int, gen: T)`, payload in `Routed[T]`; built with `new Ring(4, UInt(16.W))` | 10/149 (= base) | 29 (= base) | 348 → 351 | 787 → 800 | 6.5 vs 3.8 |
| SpinalHDL | `case class Ring[T <: Data](n: Int, dataType: HardType[T])`, the `Stream[T]` idiom; built with `Ring(4, Bits(16 bits))` | 10/145 (= base) | 29 (= base) | 320 → 335 | 779 → 846 | 8.0 vs 3.5 |
| Amaranth | `Ring(payload_shape, n=4)` takes any shape-castable and nests it in a `StructLayout`; built with `Ring(unsigned(16))` | 13/169 (= base) | 33 (= base) | 430 → 434 | 1001 → 1055 | 1.2 vs 0.45 |
| Hardcaml | functor `Make (Config : sig val n : int end) (Payload : Interface.S)`; the 16-bit payload is wrapped as `{ data : 'a [@bits 16] }` | 15/219 (= base) | 49 → 53 | 514 → 581 | 1214 → 1409 | 2.7 vs 1.7 |

Build times come from a shared, busy machine, so don't read much into them.

**Feature levels** (each entry has its mechanism, note and evidence in its toolchain's `features.toml`):
- **Chisel:** payload-generic 1, timing 1 (`Pipe`/`ShiftRegister`), flow-control 1 (`Decoupled`/`Valid`), declarations 2, metaprogramming 2, type-safety 1, implicit-clock 1, native-sim 1 (ChiselSim on Verilator/VCS). Paradigms generator+rtl, replication host-loop.
  - Type-safety is 1 because I tested it: `:=` from 8 bits into a 4-bit port silently truncates (`assign y = a[3:0]`), while UInt/SInt mismatches are errors.
- **SpinalHDL:** payload-generic 1, timing 2, flow-control 1 (`Stream`/`Flow`), declarations 2, metaprogramming 2, type-safety 2, implicit-clock 1, native-sim 1 (external simulators). Paradigms generator+rtl, replication host-loop.
  - Timing is 2 because the standard library's `spinal.lib.misc.pipeline` pipelines payloads between nodes automatically. The taxonomy counts the standard library, and the note says it's a library rather than syntax and the ring doesn't use it.
  - Type-safety is 2 because I tested it: width mismatches are WIDTH MISMATCH errors at elaboration.
- **Amaranth:** payload-generic 1, timing 0 (no pipeline helpers in the standard library), flow-control 1 (`lib.stream`), declarations 1, metaprogramming 2, type-safety 1, implicit-clock 1 (`sync` domain), native-sim 2 (Python simulator). Paradigms generator+rtl, replication host-loop.
  - Declarations is 1 because expressions infer their shapes, but every register is a `Signal(shape)` declared apart from its `m.d.sync` assignment.
  - Type-safety is 1 because `.eq()` truncates or extends silently, while `wiring.connect()` rejects width mismatches.
- **Hardcaml:** payload-generic 1, timing 1 (`Signal.pipeline`), flow-control 1 (`With_valid`), declarations 2, metaprogramming 2, type-safety 2, implicit-clock 0, native-sim 2 (Cyclesim). Paradigms generator+functional, replication host-loop.
  - Declarations is 2, with a caveat in the note: feedback `wire`s and constants need explicit widths.
  - Type-safety is 2 because operators require equal widths, but vectors carry no signedness.
  - Implicit-clock is 0 because every `reg` takes a `Reg_spec`.

**Where it all is**, under `/home/steve/repos/hdl-apples-to-apples/`:
- Variants: `designs/ring/chisel@generic/Ring.scala`, `designs/ring/spinalhdl@generic/Ring.scala`, `designs/ring/amaranth@generic/ring.py`, and `designs/ring/hardcaml@generic/` (`ring.ml`, `dune`, `dune-project`), each with its `adapter.sv`.
- Ratings: `toolchains/{chisel,spinalhdl,amaranth,hardcaml}/features.toml`. All four parse as TOML, and I checked the cited doc URLs resolve.
- Notes: a short `@generic` paragraph added to the Use section of each `toolchains/<hdl>/README.md`. They cover:
  - Chisel: `gen` must be a type, not hardware (`chiselTypeOf`).
  - SpinalHDL: the implicit `HardType` conversion.
  - Amaranth: any shape-castable works.
  - Hardcaml: a payload must be wrapped as an interface, and its field names become the ports.

**Requested shared changes:**
- In `designs/ring/COMPARISON.md`, the "Payload abstraction" paragraph could add that all four of these languages express a payload-generic ring with no change to the hardware and almost none to the code (core identical; totals +1 to +13% tokens).
- I didn't write a draft commit message. `.git/SQUASH_MSG` already exists in the repo, presumably yours, so you'll need to add these changes to it yourself.

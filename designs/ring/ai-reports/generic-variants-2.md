<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-28, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

All six variants pass `bin/compare ring <hdl>@<variant> --no-record` (Sim=PASS). Nothing was recorded or committed, and I didn't edit any shared files.

**@generic (metrics vs base)**
- **Clash**: there are no type signatures on `stop` or `ring`, and packets are `(dest, payload)` tuples. GHC infers the polymorphic type `ring :: (HiddenClockResetEnable dom, KnownNat n, NFDataX a) => Signal dom (Vec n (Maybe (Index n, a))) -> Signal dom (Vec n (Maybe a), Vec n Bool)` (confirmed with `-Wmissing-signatures`). That is generic in both the payload and N, and `stop` is generic even in the dest type (`Eq`). The netlist is identical to the base (371 cells, 3285.65 µm², 2.125 ns). Core is 8 lines/105 tokens vs 13/191, mostly because the signatures and the `Packet` type are gone.
- **Spade**: `struct Packet<T>`, `fn stop<T>` and `entity ring<T>`; signatures must declare `<T>`. A `#[no_mangle] entity ring16` calls `inst ring(...)` and T is inferred there. Identical netlist (312 cells, 3348.21 µm²). Core is 15/246 tokens vs 15/234.
- **Pyrope**: `mod ring<T>(..., in_data:[N]T)` with `reg ring_data:[N]T`; the file is `ring16.prp` with top `ring16`. Identical netlist (167 cells). Core is 17/159 vs 17/164.
  - T has to be bound at the call (`ring<Unsigned(bits=16)>`): LiveHD doesn't infer it from an `[N]T` port.
  - The untyped mod inputs the docs describe can't type the feedback register.
  - A tuple payload fails ("whole-tuple operation on `ring_data` cannot be scalarized"). That happens without generics too, so it is a LiveHD tuple-register limitation.
- **Bluespec**: `module mkRing(Ring#(n, t)) provisos (Bits#(t, tSz))`, and `mkRing4x16` instantiates `Ring#(4, Bit#(16))`. bsc requires the proviso ("provisos ... too general") and says which one is missing. Identical netlist; tokens are the same as the base (294 core, 510 total).

**@valid-bit** (sky130 cells / area / critical path; SystemVerilog is 167 / 2434.84 µm² / 1.47 ns)

| Variant | Cells | Area (µm²) | Crit. path (ns) | Base (cells / µm² / ns) |
|---|---|---|---|---|
| Clash `(Bool, Packet)`: valid in `register (repeat False)`, packet in reset-less `delay (repeat undefined)` | 168 | 2448.60 | 1.426 | 371 / 3285.65 / 2.125 |
| Spade `(bool, Packet)`: reset valid reg, reset-less packet reg | 167 | 2434.84 | 1.47 | 312 / 3348.21 / 2.157 |

- **Hypothesis confirmed:** the extra area comes from the option-type idiom, not the languages. Spade's netlist matches SystemVerilog's exactly.
- **Clash, isolated in a throwaway test:** registering the pairs with one `register (repeat (False, undefined))` gives 240 cells. So about 130 cells come from Maybe's `'x` payloads in the logic. The other ~70 come from resetting the payload to `'x`: Yosys gates the data with reset instead of treating it as don't-care.
- Core tokens: Clash 239 (base 191), Spade 261 (base 234).

**Feature levels** (payload-generic / timing / flow-control / declarations / metaprogramming / type-safety / implicit-clock / native-sim)
- **Clash** 2/1/1/2/2/2/1/2; kind standalone, paradigms functional, replication higher-order.
  - Payload-generic 2 because GHC infers it, with a note that idiomatic code adds a signature.
  - Timing 1: `DSignal`/`delayI` put cycle delays in the type, but there is no stage construct.
- **Spade** 1/2/1/2/1/2/0/1; standalone, rtl+functional, higher-order.
  - Flow-control 1: I was torn, because dynamic pipelines derive `stage.valid`/`stage.ready` but handshakes are still manual.
- **Pyrope** 1/2/0/2/1/2/1/2; standalone, sequential+timeline-typed (`@[N]` cycle checks), host-loop.
  - Payload-generic 1 although the docs promise inferred templates; LiveHD can't do it for the ring.
  - Flow-control 0 because fluid blocks are documented but not implemented in LiveHD.
- **Bluespec** 1/1/2/1/1/2/1/2; standalone, rules, host-loop+higher-order.
  - Declarations 1: `let` exists, but idiomatic code writes types.
  - Metaprogramming 1, despite elaboration-time file I/O.

**Requested shared changes**
- **COMPARISON.md "Hardware" paragraph:** replace "(untested)" with the result above. A separate valid bit with a reset-less packet register recovers the SystemVerilog netlist: Spade matches exactly, Clash is 168 cells, 2448.6 µm², 1.43 ns. In Clash, the `'x` reset value of `register (repeat Nothing)` accounts for about a third of the overhead. The "Payload abstraction" bullet could also say that Clash's @generic needs no type declarations at all, since GHC infers them.
- **features.toml `kind`:** Clash fits neither value. It compiles Haskell source rather than being a library that builds a netlist, but it has no syntax of its own. I chose "standalone" and explained it in a comment. Consider a third value such as "subset of a host language" (it would fit PipelineC and MyHDL too), or letting `host` apply.
- **METRICS.md "Interpreting synthesis differences":** optionally add that `'x` *reset* values cost area too (Clash), not only `'x` in logic.
- **Commit draft:** I didn't write a `SQUASH_MSG` draft. Other agents share this repo, so whoever coordinates the commit should write it.

Files are in /home/steve/repos/hdl-apples-to-apples:
- designs/ring/clash@generic/
- designs/ring/clash@valid-bit/
- designs/ring/spade@generic/
- designs/ring/spade@valid-bit/
- designs/ring/pyrope@generic/
- designs/ring/bluespec@generic/
- toolchains/{clash,spade,pyrope,bluespec}/features.toml (new)
- toolchains/{clash,spade,pyrope,bluespec}/README.md (variant notes added to Use)
